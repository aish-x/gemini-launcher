// SPDX-License-Identifier: MIT

import AppKit
import ApplicationServices
import Darwin
import ServiceManagement

private let launcherID = "local.gemini-instance-launcher"
private let enabledKey = "AutoAllowInstances"
private let pausedKey = "AutoAllowPaused"

// MARK: - Approval Monitor

private final class ApprovalMonitor {
    private let queue = DispatchQueue(label: "\(launcherID).approval", qos: .utility)
    private let configuration = NSLock()
    private let audit: ApprovalAudit
    private var targets: [GeminiInstance] = []
    private var timer: DispatchSourceTimer?
    private var handle: Int32?
    private var history: [pid_t: ApprovalHistory] = [:]
    private var followups: [pid_t: [CardKey: (record: ApprovalRecord, expires: TimeInterval)]] = [:]
    private var conflict = false
    var didRecord: ((ApprovalRecord, Error?) -> Void)?
    var didChangeConflict: ((Bool) -> Void)?

    init(audit: ApprovalAudit) { self.audit = audit }

    func setTargets(_ instances: [GeminiInstance]) {
        configuration.lock()
        targets = instances
        configuration.unlock()
    }

    private func currentTargets() -> [GeminiInstance] {
        configuration.lock()
        defer { configuration.unlock() }
        return targets
    }

    func start() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .seconds(1), leeway: .milliseconds(200))
        timer.setEventHandler { [weak self] in self?.poll() }
        self.timer = timer
        timer.resume()
    }

    private func reportConflict(_ value: Bool) {
        guard value != conflict else { return }
        conflict = value
        DispatchQueue.main.async { [weak self] in self?.didChangeConflict?(value) }
    }

    private func record(_ event: ApprovalRecord) {
        let failure: Error?
        do { try audit.append(event); failure = nil }
        catch { failure = error }
        DispatchQueue.main.async { [weak self] in self?.didRecord?(event, failure) }
    }

    private func checkFollowups(pid: pid_t, snapshots: [ConversationSnapshot]) {
        let now = ProcessInfo.processInfo.systemUptime
        for (key, event) in followups[pid] ?? [:] {
            if now > event.expires {
                followups[pid]?.removeValue(forKey: key)
            } else if snapshots.contains(where: { snapshot in
                snapshot.key == key.conversation && snapshot.responding && !snapshot.cards.contains { $0.key == key }
            }) {
                followups[pid]?.removeValue(forKey: key)
                record(event.record.responseObserved())
            }
        }
    }

    private func poll() {
        let selected = currentTargets()
        guard !selected.isEmpty, AXIsProcessTrusted() else {
            if let handle { close(handle); self.handle = nil }
            reportConflict(false)
            return
        }
        if handle == nil { handle = acquireApprovalLock() }
        reportConflict(handle == nil)
        guard handle != nil else { return }

        let running = NSWorkspace.shared.runningApplications.filter { !$0.isTerminated }
        let livePIDs = Set(running.map(\.processIdentifier))
        let frontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        history = history.filter { livePIDs.contains($0.key) }
        followups = followups.filter { livePIDs.contains($0.key) }

        for instance in selected {
            let matches = running.filter { instance.matches($0) }
            guard matches.count == 1, let app = matches.first else { continue }
            let pid = app.processIdentifier
            let isActive = app.isActive || frontmostPID == pid
            guard ApprovalInputState.current().allowsApproval(targetIsActive: isActive) else { continue }

            let axApp = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(axApp, 2.0)
            let snapshots = inspectConversations(in: axApp, pid: pid)
            checkFollowups(pid: pid, snapshots: snapshots)

            var tracker = history[pid] ?? ApprovalHistory()
            tracker.observe(snapshots)
            history[pid] = tracker

            guard let card = readyCard(in: snapshots, history: tracker, now: ProcessInfo.processInfo.systemUptime),
                  ApprovalInputState.current().allowsApproval(targetIsActive: isActive),
                  let match = recheck(card, pid: pid, history: tracker) else { continue }

            let retryStage = tracker.attemptStage(for: match.key)
            var event: ApprovalRecord?
            configuration.lock()
            let currentActive = app.isActive || NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
            if targets.contains(instance), instance.matches(app), AXIsProcessTrusted(),
               ApprovalInputState.current().allowsApproval(targetIsActive: currentActive) {
                let clickResult = performApprovalClick(on: match, pid: pid, retryStage: retryStage)
                let now = ProcessInfo.processInfo.systemUptime
                tracker.record(match.key, accepted: clickResult.succeeded, now: now)
                history[pid] = tracker
                let entry = ApprovalRecord(
                    attemptID: UUID(),
                    time: Date(),
                    instance: instance.name,
                    conversation: String(match.key.conversation.conversation.prefix(180)),
                    action: match.action,
                    button: match.label,
                    outcome: clickResult.succeeded ? .clicked : .clickFailed,
                    axError: clickResult.axError
                )
                event = entry
                if clickResult.succeeded {
                    followups[pid, default: [:]][match.key] = (entry, now + 90)
                }
            }
            configuration.unlock()
            if let event { record(event) }
        }
    }
}

// MARK: - Controls

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

private final class InstanceSwitch: NSSwitch {
    let instance: GeminiInstance

    init(instance: GeminiInstance, enabled: Bool) {
        self.instance = instance
        super.init(frame: .zero)
        state = enabled ? .on : .off
        setAccessibilityLabel(tr("\(instance.name) Auto-Allow", "\(instance.name) 自动允许"))
    }

    required init?(coder: NSCoder) { fatalError("Not supported") }
}

private final class InstanceActionButton: NSButton {
    let instance: GeminiInstance

    init(instance: GeminiInstance, title: String, accessibilityLabel: String, toolTip: String) {
        self.instance = instance
        super.init(frame: .zero)
        self.title = title
        bezelStyle = .rounded
        setAccessibilityLabel(accessibilityLabel)
        self.toolTip = toolTip
    }

    init(instance: GeminiInstance, symbolName: String, accessibilityLabel: String, toolTip: String) {
        self.instance = instance
        super.init(frame: .zero)
        if let symbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: accessibilityLabel) {
            image = symbol
            imagePosition = .imageOnly
        } else {
            title = accessibilityLabel
        }
        bezelStyle = .rounded
        setAccessibilityLabel(accessibilityLabel)
        self.toolTip = toolTip
    }

    required init?(coder: NSCoder) { fatalError("Not supported") }
}

// MARK: - Launcher App Delegate

private final class Launcher: NSObject, NSApplicationDelegate {
    private var instances: [GeminiInstance] = []
    private var restartStates: [Int: Bool] = [:]
    private var enabled = Set(UserDefaults.standard.stringArray(forKey: enabledKey) ?? [])
    private var paused = UserDefaults.standard.bool(forKey: pausedKey)
    private let audit = ApprovalAudit()
    private lazy var monitor = ApprovalMonitor(audit: audit)
    private lazy var auditWindow = ApprovalAuditWindow(audit: audit)
    private let cloneQueue = DispatchQueue(label: "\(launcherID).clones", qos: .userInitiated)
    private var auditIsOpen = false
    private var busyMessage: String?
    private var conflict = false
    private var discoveredAt: TimeInterval = 0
    private var window: NSWindow!
    private var timer: Timer?
    private var axObserver: NSObjectProtocol?

    private let rows = NSStackView()
    private let status = NSTextField(labelWithString: "")
    private let spinner = NSProgressIndicator()
    private let latest = NSTextField(labelWithString: "")
    private let createButton = NSButton(title: tr("New Clone", "新建分身"), target: nil, action: nil)
    private let upgradeAllButton = NSButton(title: tr("Upgrade Clones", "升级分身"), target: nil, action: nil)
    private let pause = NSButton(checkboxWithTitle: tr("Pause Auto-Allow", "暂停自动允许"), target: nil, action: nil)
    private let login = NSButton(checkboxWithTitle: tr("Open at Login", "登录时打开"), target: nil, action: nil)
    private let accessibility = NSButton(title: tr("Grant Accessibility", "授权辅助功能"), target: nil, action: nil)

    private var originalInstance: GeminiInstance? {
        instances.first(where: \.isOriginal)
    }

    private var outdatedClones: [GeminiInstance] {
        guard let original = originalInstance else { return [] }
        return instances.filter { $0.needsUpgrade(relativeTo: original) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMenus()
        makeWindow()
        auditWindow.didClear = { [weak self] in
            self?.latest.stringValue = tr("Approval logs cleared", "审批记录已清空")
            self?.latest.toolTip = nil
        }
        monitor.didRecord = { [weak self] event, error in
            guard let self else { return }
            let time = DateFormatter.localizedString(from: event.time, dateStyle: .none, timeStyle: .medium)
            self.latest.stringValue = error == nil
                ? "\(event.instance) \(event.outcome.title) · \(time)"
                : tr("Approval log write failed", "审批记录未写入")
            self.latest.toolTip = error?.localizedDescription
            if self.auditIsOpen, self.auditWindow.window?.isVisible == true {
                self.auditWindow.appendRecord(event)
            }
        }
        monitor.didChangeConflict = { [weak self] conflict in
            self?.conflict = conflict
            self?.updateStatus()
        }
        refresh()
        monitor.start()
        axObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.accessibility.api"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                self?.updateStatus()
            }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            guard let self else { return }
            if ProcessInfo.processInfo.systemUptime - self.discoveredAt >= 4 {
                self.refresh()
            } else {
                self.updateStatus()
            }
        }
        showWindow()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showWindow()
        return true
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        if window != nil { refresh() }
    }

    private func installMenus() {
        let main = NSMenu()
        let app = NSMenuItem()
        let commands = NSMenu()

        let settings = NSMenuItem(title: tr("Gemini Instances", "Gemini 实例"), action: #selector(showWindow), keyEquivalent: ",")
        settings.target = self
        commands.addItem(settings)

        let createItem = NSMenuItem(title: tr("New Clone...", "新建分身..."), action: #selector(promptCreateClone), keyEquivalent: "n")
        createItem.target = self
        commands.addItem(createItem)

        let upgradeAllItem = NSMenuItem(title: tr("Upgrade Outdated Clones...", "升级全部过期分身..."), action: #selector(promptUpgradeAllClones), keyEquivalent: "u")
        upgradeAllItem.target = self
        commands.addItem(upgradeAllItem)

        let refreshItem = NSMenuItem(title: tr("Refresh Instances", "刷新实例"), action: #selector(refresh), keyEquivalent: "r")
        refreshItem.target = self
        commands.addItem(refreshItem)

        let records = NSMenuItem(title: tr("Approval Audit", "审批记录"), action: #selector(showAudit), keyEquivalent: "l")
        records.target = self
        commands.addItem(records)

        commands.addItem(.separator())
        let langRoot = NSMenuItem(title: tr("Language", "语言 / Language"), action: nil, keyEquivalent: "")
        let langMenu = NSMenu()
        let currentPref = AppLanguage.preference
        for (lang, label) in [
            (AppLanguage.system, tr("Follow System", "跟随系统")),
            (AppLanguage.en, "English"),
            (AppLanguage.zhHans, "简体中文"),
        ] {
            let item = NSMenuItem(title: label, action: #selector(selectLanguage(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = lang.rawValue
            item.state = (lang == currentPref) ? .on : .off
            langMenu.addItem(item)
        }
        langRoot.submenu = langMenu
        commands.addItem(langRoot)

        commands.addItem(.separator())
        let relaunchItem = NSMenuItem(title: tr("Relaunch Gemini Multi-Instance", "重新启动 Gemini 多开助手"), action: #selector(relaunchSelf), keyEquivalent: "")
        relaunchItem.target = self
        commands.addItem(relaunchItem)
        commands.addItem(withTitle: tr("Quit Gemini Multi-Instance", "退出 Gemini 多开助手"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        app.submenu = commands
        main.addItem(app)
        NSApp.mainMenu = main
    }

    @objc private func selectLanguage(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let selected = AppLanguage(rawValue: raw),
              selected != AppLanguage.preference else { return }
        AppLanguage.preference = selected
        relaunchSelf()
    }

    private func stack(_ views: [NSView], spacing: CGFloat = 8) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = spacing
        stack.detachesHiddenViews = true
        return stack
    }

    private func makeWindow() {
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 680, height: 450),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = tr("Gemini Multi-Instance", "Gemini 多开助手")
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 620, height: 340)
        window.center()
        window.setFrameAutosaveName("GeminiLauncher")

        let title = NSTextField(labelWithString: tr("Gemini Instances", "Gemini 实例"))
        title.font = .systemFont(ofSize: 22, weight: .semibold)

        createButton.bezelStyle = .rounded
        createButton.target = self
        createButton.action = #selector(promptCreateClone)
        if let plus = NSImage(systemSymbolName: "plus", accessibilityDescription: tr("New Clone", "新建分身")) {
            createButton.image = plus
            createButton.imagePosition = .imageLeading
        }
        createButton.toolTip = tr("Create a new isolated clone from the original Gemini.app", "基于原版 Gemini.app 创建新的独立分身")

        upgradeAllButton.bezelStyle = .rounded
        upgradeAllButton.bezelColor = .controlAccentColor
        upgradeAllButton.target = self
        upgradeAllButton.action = #selector(promptUpgradeAllClones)
        upgradeAllButton.isHidden = true
        upgradeAllButton.toolTip = tr("Sync and upgrade all outdated clones to match the original app", "将所有落后于原版的分身同步升级至原版版本")

        let auditButton = NSButton(title: tr("Approval Audit", "审批记录"), target: self, action: #selector(showAudit))
        auditButton.bezelStyle = .rounded

        let refreshIcon = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: tr("Refresh Instances", "刷新实例"))!
        let refreshButton = NSButton(image: refreshIcon, target: self, action: #selector(refresh))
        refreshButton.bezelStyle = .rounded
        refreshButton.toolTip = tr("Refresh instances and version checks", "刷新实例与版本检测")

        let heading = stack([title, NSView(), upgradeAllButton, createButton, auditButton, refreshButton])

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        let statusRow = stack([spinner, status], spacing: 6)

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        let document = FlippedView()
        document.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = document
        rows.translatesAutoresizingMaskIntoConstraints = false
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 2
        document.addSubview(rows)
        NSLayoutConstraint.activate([
            document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            document.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            rows.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            rows.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            rows.topAnchor.constraint(equalTo: document.topAnchor),
            rows.bottomAnchor.constraint(equalTo: document.bottomAnchor),
        ])

        pause.target = self
        pause.action = #selector(changePause)
        accessibility.target = self
        accessibility.action = #selector(requestAccessibility)
        let controls = stack([pause, NSView(), accessibility])

        login.target = self
        login.action = #selector(changeLogin)
        latest.textColor = .secondaryLabelColor
        latest.lineBreakMode = .byTruncatingTail
        let footer = stack([login, NSView(), latest])

        let separator = NSBox()
        separator.boxType = .separator
        let root = NSStackView(views: [heading, statusRow, scroll, separator, controls, footer])
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 10
        root.translatesAutoresizingMaskIntoConstraints = false
        let content = window.contentView!
        content.addSubview(root)
        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: content.topAnchor, constant: 18),
            root.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -18),
            root.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            root.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 120),
        ])
        for view in root.arrangedSubviews {
            view.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
        }
    }

    @objc private func showWindow() {
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func showAudit() {
        auditIsOpen = true
        auditWindow.reload()
        auditWindow.showWindow(self)
        auditWindow.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func refresh() {
        discoveredAt = ProcessInfo.processInfo.systemUptime
        let found = GeminiInstance.discover()
        var currentRestarts: [Int: Bool] = [:]
        for instance in found {
            currentRestarts[instance.number] = instance.needsRestartForUpdatedBundle()
        }
        if instances != found || restartStates != currentRestarts || rows.arrangedSubviews.isEmpty {
            instances = found
            restartStates = currentRestarts
            rebuildRows()
        }
        applySettings()
    }

    private func rebuildRows() {
        for row in rows.arrangedSubviews { row.removeFromSuperview() }
        let original = originalInstance
        let isBusy = busyMessage != nil

        for instance in instances {
            let icon = NSImageView(image: NSWorkspace.shared.icon(forFile: instance.url.path))
            icon.imageScaling = .scaleProportionallyUpOrDown
            icon.widthAnchor.constraint(equalToConstant: 32).isActive = true
            icon.heightAnchor.constraint(equalToConstant: 32).isActive = true

            let nameLabel = NSTextField(labelWithString: instance.name)
            nameLabel.font = .systemFont(ofSize: 13, weight: .semibold)

            let subtitleText: String
            let subtitleColor: NSColor
            if instance.isOriginal {
                subtitleText = tr("v\(instance.displayVersion) · Original (manual updates)", "v\(instance.displayVersion) · 原版（手动升级）")
                subtitleColor = .secondaryLabelColor
            } else if let original, instance.needsUpgrade(relativeTo: original) {
                subtitleText = tr("v\(instance.displayVersion) → Update to v\(original.displayVersion)", "v\(instance.displayVersion) → 可升级至 v\(original.displayVersion)")
                subtitleColor = .systemOrange
            } else if restartStates[instance.number] == true {
                subtitleText = tr("v\(instance.displayVersion) · Updated, restart to apply", "v\(instance.displayVersion) · 已更新，需重启该实例生效")
                subtitleColor = .systemOrange
            } else if original != nil {
                subtitleText = tr("v\(instance.displayVersion) · In sync with original", "v\(instance.displayVersion) · 与原版一致")
                subtitleColor = .secondaryLabelColor
            } else {
                subtitleText = "v\(instance.displayVersion)"
                subtitleColor = .secondaryLabelColor
            }

            let versionLabel = NSTextField(labelWithString: subtitleText)
            versionLabel.font = .systemFont(ofSize: 11)
            versionLabel.textColor = subtitleColor
            versionLabel.lineBreakMode = .byTruncatingTail

            let infoColumn = NSStackView(views: [nameLabel, versionLabel])
            infoColumn.orientation = .vertical
            infoColumn.alignment = .leading
            infoColumn.spacing = 2
            infoColumn.toolTip = "\(instance.url.path)\nBundle ID: \(instance.id)"

            let autoAllowLabel = NSTextField(labelWithString: tr("Auto-Allow", "自动允许"))
            autoAllowLabel.font = .systemFont(ofSize: 12)
            autoAllowLabel.textColor = .secondaryLabelColor

            let toggle = InstanceSwitch(instance: instance, enabled: enabled.contains(instance.id))
            toggle.target = self
            toggle.action = #selector(changeInstance(_:))

            var rowViews: [NSView] = [icon, infoColumn, NSView(), autoAllowLabel, toggle]

            if !instance.isOriginal {
                let outdated = original.map { instance.needsUpgrade(relativeTo: $0) } ?? false
                if outdated, let original {
                    let upgrade = InstanceActionButton(
                        instance: instance,
                        title: tr("Upgrade", "升级"),
                        accessibilityLabel: tr("Upgrade \(instance.name) to original \(original.displayVersion)", "升级 \(instance.name) 至原版 \(original.displayVersion)"),
                        toolTip: tr("Sync and upgrade \(instance.name) to original v\(original.displayVersion)", "同步升级 \(instance.name) 至原版 v\(original.displayVersion)")
                    )
                    upgrade.bezelColor = .controlAccentColor
                    upgrade.target = self
                    upgrade.action = #selector(promptUpgradeClone(_:))
                    upgrade.isEnabled = !isBusy
                    rowViews.append(upgrade)
                } else if let original {
                    let resync = InstanceActionButton(
                        instance: instance,
                        symbolName: "arrow.triangle.2.circlepath",
                        accessibilityLabel: tr("Re-sync \(instance.name)", "重新同步 \(instance.name)"),
                        toolTip: tr("Re-sync \(instance.name) with original v\(original.displayVersion)", "重新将 \(instance.name) 与原版 v\(original.displayVersion) 同步")
                    )
                    resync.target = self
                    resync.action = #selector(promptUpgradeClone(_:))
                    resync.isEnabled = !isBusy
                    rowViews.append(resync)
                }

                let delete = InstanceActionButton(
                    instance: instance,
                    symbolName: "trash",
                    accessibilityLabel: tr("Delete \(instance.name)", "删除 \(instance.name)"),
                    toolTip: tr("Delete clone \(instance.name) (requires confirmation)", "删除分身 \(instance.name)（需弹窗确认）")
                )
                delete.contentTintColor = .systemRed
                delete.target = self
                delete.action = #selector(promptDeleteClone(_:))
                delete.isEnabled = !isBusy
                rowViews.append(delete)
            }

            let launch = InstanceActionButton(
                instance: instance,
                title: tr("Open", "打开"),
                accessibilityLabel: tr("Open \(instance.name)", "打开 \(instance.name)"),
                toolTip: instance.url.path
            )
            launch.target = self
            launch.action = #selector(openInstance(_:))
            launch.widthAnchor.constraint(equalToConstant: 58).isActive = true
            rowViews.append(launch)

            let row = stack(rowViews, spacing: 10)
            row.heightAnchor.constraint(equalToConstant: 52).isActive = true
            rows.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true
        }
    }

    private func setBusy(_ message: String?) {
        busyMessage = message
        if message != nil {
            spinner.startAnimation(nil)
        } else {
            spinner.stopAnimation(nil)
        }
        rebuildRows()
        updateStatus()
    }

    private func applySettings() {
        monitor.setTargets(paused ? [] : instances.filter { enabled.contains($0.id) })
        updateStatus()
    }

    private func updateStatus() {
        guard window != nil else { return }
        let count = instances.filter { enabled.contains($0.id) }.count
        let trusted = AXIsProcessTrusted()
        let outdated = outdatedClones
        let isBusy = busyMessage != nil

        accessibility.isHidden = trusted
        createButton.isEnabled = !isBusy && originalInstance != nil
        upgradeAllButton.isHidden = outdated.isEmpty
        upgradeAllButton.isEnabled = !isBusy
        if !outdated.isEmpty {
            upgradeAllButton.title = tr("Upgrade Clones (\(outdated.count))", "升级分身 (\(outdated.count))")
        }

        pause.state = paused ? .on : .off
        switch SMAppService.mainApp.status {
        case .enabled: login.state = .on
        case .requiresApproval: login.state = .mixed
        default: login.state = .off
        }

        if let busyMessage {
            status.stringValue = busyMessage
            return
        }

        var parts: [String] = []
        if instances.isEmpty {
            parts.append(tr("No Gemini instances found", "未发现 Gemini 实例"))
        } else {
            parts.append(tr(instances.count == 1 ? "1 instance" : "\(instances.count) instances", "\(instances.count) 个实例"))
            if paused {
                parts.append(tr("Auto-Allow paused", "自动允许已暂停"))
            } else if count > 0 && !trusted {
                parts.append(tr("\(count) enabled · waiting for Accessibility", "\(count) 个已勾选 · 等待辅助功能授权"))
            } else if count > 0 && conflict {
                parts.append(tr("Another auto-allow helper is running", "另一个自动允许助手正在运行"))
            } else {
                parts.append(tr("\(count) auto-allow active", "\(count) 个开启自动允许"))
            }
            if let original = originalInstance, !outdated.isEmpty {
                parts.append(tr(
                    outdated.count == 1 ? "1 clone can update to v\(original.displayVersion)" : "\(outdated.count) clones can update to v\(original.displayVersion)",
                    "\(outdated.count) 个分身可升级至 v\(original.displayVersion)"
                ))
            } else if originalInstance == nil {
                parts.append(tr("Original Gemini.app not found", "未找到原版 Gemini.app"))
            }
            let staleCount = restartStates.values.filter { $0 }.count
            if staleCount > 0 {
                parts.append(tr(
                    staleCount == 1 ? "1 instance needs restart" : "\(staleCount) instances need restart",
                    "\(staleCount) 个实例需重启生效"
                ))
            }
        }
        status.stringValue = parts.joined(separator: " · ")
    }

    // MARK: - Instance & Settings Actions

    @objc private func changeInstance(_ sender: InstanceSwitch) {
        if sender.state == .on {
            enabled.insert(sender.instance.id)
        } else {
            enabled.remove(sender.instance.id)
        }
        UserDefaults.standard.set(enabled.sorted(), forKey: enabledKey)
        applySettings()
    }

    @objc private func changePause() {
        paused = pause.state == .on
        UserDefaults.standard.set(paused, forKey: pausedKey)
        applySettings()
    }

    @objc private func openInstance(_ sender: InstanceActionButton) {
        openApp(at: sender.instance.url, name: sender.instance.name)
    }

    private func openApp(at url: URL, name: String) {
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { [weak self] _, error in
            if let error {
                DispatchQueue.main.async { self?.showError(tr("Failed to open \(name)", "未能打开 \(name)"), error) }
            }
        }
    }

    @objc private func requestAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        if AXIsProcessTrustedWithOptions(options) {
            updateStatus()
            return
        }

        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = tr("Accessibility Permission Required", "需要授予「辅助功能」权限")
        alert.informativeText = tr(
            """
            Enable "Gemini Multi-Instance" in System Settings → Privacy & Security → Accessibility.

            If the toggle is already on but the app still reports untrusted (common after a local rebuild or rename because ad-hoc signing changes the CDHash), click "Reset Stale Authorization" below, or remove the old entry with "-" in System Settings and re-enable it.
            """,
            """
            请在「系统设置 → 隐私与安全性 → 辅助功能」中开启「Gemini 多开助手」。

            如果列表中已显示开启但本应用仍提示未授权（常见于本地重新编译或更名后签名变更导致系统保留了旧授权记录），请点击下方「重置旧授权记录」，或在系统设置中先选中旧条目点「-」移除后再重新勾选。
            """
        )
        alert.addButton(withTitle: tr("Open System Settings", "打开系统设置"))
        alert.addButton(withTitle: tr("Reset Stale Authorization", "重置旧授权记录"))
        alert.addButton(withTitle: tr("Close", "关闭"))

        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            switch response {
            case .alertFirstButtonReturn:
                self.openAccessibilitySettings()
            case .alertSecondButtonReturn:
                self.resetAccessibilityPermission()
            default:
                break
            }
            self.updateStatus()
        }
    }

    private func openAccessibilitySettings() {
        if let settings = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility") {
            NSWorkspace.shared.open(settings)
        }
    }

    private func resetAccessibilityPermission() {
        setBusy(tr("Resetting stale Accessibility authorization...", "正在重置旧的辅助功能授权记录..."))
        cloneQueue.async { [weak self] in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
            process.arguments = ["reset", "Accessibility", launcherID]
            let errPipe = Pipe()
            process.standardOutput = FileHandle.nullDevice
            process.standardError = errPipe
            var resetError: String?
            do {
                try process.run()
                let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                if process.terminationStatus != 0 {
                    resetError = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            } catch {
                resetError = error.localizedDescription
            }

            DispatchQueue.main.async {
                guard let self else { return }
                self.setBusy(nil)
                if let resetError, !resetError.isEmpty {
                    let alert = NSAlert()
                    alert.alertStyle = .warning
                    alert.messageText = tr("Failed to Reset Authorization", "重置授权记录未完成")
                    alert.informativeText = tr(
                        "\(resetError)\n\nYou can also select the old entry in System Settings, click \"-\" to remove it, and add Gemini Multi-Instance again.",
                        "\(resetError)\n\n你也可以在系统设置中选中旧条目点击左下角「-」移除后重新添加「Gemini 多开助手」。"
                    )
                    alert.beginSheetModal(for: self.window)
                    self.openAccessibilitySettings()
                    return
                }
                self.latest.stringValue = tr(
                    "Cleared stale authorization. Re-enable Gemini Multi-Instance in System Settings.",
                    "已清除旧授权记录，请在系统设置中重新勾选「Gemini 多开助手」"
                )
                let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
                _ = AXIsProcessTrustedWithOptions(options)
                self.openAccessibilitySettings()
                self.updateStatus()
            }
        }
    }

    @objc private func relaunchSelf() {
        let appURL = Bundle.main.bundleURL
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: appURL, configuration: configuration) { _, _ in
            DispatchQueue.main.async {
                NSApp.terminate(nil)
            }
        }
    }

    @objc private func changeLogin() {
        let service = SMAppService.mainApp
        do {
            if login.state == .on { try service.register() } else { try service.unregister() }
        } catch {
            showError(tr("Failed to update login item", "未能更新登录项"), error)
        }
        updateStatus()
    }

    // MARK: - Clone Create / Upgrade / Delete

    @objc private func promptCreateClone() {
        guard busyMessage == nil else { return }
        guard let original = originalInstance else {
            showError(tr("Cannot Create Clone", "无法新建分身"), CloneManagerError.originalMissing)
            return
        }

        let suggested = CloneManager.nextAvailableCloneNumber(existing: instances)
        let installDir = CloneManager.preferredInstallDirectory(for: original)

        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = tr("New Gemini Clone", "新建 Gemini 分身")
        alert.informativeText = tr(
            "Creates an isolated clone from Gemini (v\(original.displayVersion)) in \(installDir.path) with its own Bundle ID and local ad-hoc signature.",
            "将基于原版 Gemini (v\(original.displayVersion)) 在 \(installDir.path) 创建独立分身，并自动分配独立 Bundle ID 与本地自签名。"
        )

        let field = NSTextField(string: "\(suggested)")
        field.placeholderString = "2 - 99"
        field.widthAnchor.constraint(equalToConstant: 88).isActive = true

        let form = NSStackView(views: [
            NSTextField(labelWithString: tr("Clone number (Gemini-<N>):", "分身编号（Gemini-<N>）：")),
            field,
        ])
        form.orientation = .horizontal
        form.alignment = .centerY
        form.spacing = 8
        form.translatesAutoresizingMaskIntoConstraints = false
        let accessory = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 28))
        accessory.addSubview(form)
        NSLayoutConstraint.activate([
            form.leadingAnchor.constraint(equalTo: accessory.leadingAnchor),
            form.trailingAnchor.constraint(lessThanOrEqualTo: accessory.trailingAnchor),
            form.centerYAnchor.constraint(equalTo: accessory.centerYAnchor),
        ])
        alert.accessoryView = accessory

        alert.addButton(withTitle: tr("Create", "创建"))
        alert.addButton(withTitle: tr("Cancel", "取消"))
        alert.window.initialFirstResponder = field

        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { return }
            let raw = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let number = Int(raw), (2...99).contains(number) else {
                self.showError(tr("Invalid Clone Number", "编号无效"), CloneManagerError.invalidCloneNumber(Int(raw) ?? 0))
                return
            }
            self.runCreateClone(number: number, original: original, directory: installDir)
        }
    }

    private func runCreateClone(number: Int, original: GeminiInstance, directory: URL) {
        setBusy(tr("Creating Gemini-\(number) (copying and signing)...", "正在创建 Gemini-\(number)（复制并签名中，请稍候）..."))
        cloneQueue.async { [weak self] in
            do {
                let created = try CloneManager.createClone(number: number, from: original, in: directory)
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.setBusy(nil)
                    self.latest.stringValue = tr("Created \(created.name) (v\(created.displayVersion))", "已创建 \(created.name) (v\(created.displayVersion))")
                    self.refresh()
                }
            } catch {
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.setBusy(nil)
                    self.showError(tr("Failed to create Gemini-\(number)", "创建 Gemini-\(number) 失败"), error)
                    self.refresh()
                }
            }
        }
    }

    @objc private func promptUpgradeClone(_ sender: InstanceActionButton) {
        guard busyMessage == nil else { return }
        guard let original = originalInstance else {
            showError(tr("Cannot Upgrade Clone", "无法升级分身"), CloneManagerError.originalMissing)
            return
        }
        let clone = sender.instance
        let isRunning = !clone.runningApplications().isEmpty
        let isOutdated = clone.needsUpgrade(relativeTo: original)

        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = isOutdated
            ? tr("Upgrade \(clone.name) to original version?", "升级 \(clone.name) 至原版版本？")
            : tr("Re-sync \(clone.name)?", "重新同步 \(clone.name)？")
        var detail = tr(
            "Current clone version: v\(clone.displayVersion)\nOriginal Gemini version: v\(original.displayVersion)\n\nLogin session, settings, and chat history for this clone will be preserved.",
            "当前分身版本：v\(clone.displayVersion)\n原版 Gemini 版本：v\(original.displayVersion)\n\n分身的独立登录态、设置与聊天记录将完整保留。"
        )
        if isRunning {
            detail += tr(
                "\n\n\(clone.name) is currently running. It will quit before upgrading and relaunch automatically afterward.",
                "\n\n\(clone.name) 当前正在运行，升级前会先退出该实例，升级完成后自动重新打开。"
            )
        }
        alert.informativeText = detail
        alert.addButton(withTitle: isRunning ? tr("Quit & Upgrade", "退出并升级") : tr("Upgrade", "开始升级"))
        alert.addButton(withTitle: tr("Cancel", "取消"))

        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { return }
            self.runUpgradeClones([clone], original: original)
        }
    }

    @objc private func promptUpgradeAllClones() {
        guard busyMessage == nil else { return }
        guard let original = originalInstance else {
            showError(tr("Cannot Upgrade Clones", "无法升级分身"), CloneManagerError.originalMissing)
            return
        }
        let targets = outdatedClones
        guard !targets.isEmpty else {
            let alert = NSAlert()
            alert.alertStyle = .informational
            alert.messageText = tr("All Clones Are Up to Date", "所有分身均已与原版一致")
            alert.informativeText = tr(
                "Original Gemini is at v\(original.displayVersion). No upgrades needed.",
                "当前原版 Gemini 版本为 v\(original.displayVersion)，无需升级。"
            )
            alert.beginSheetModal(for: window)
            return
        }

        let sep = tr(", ", "、")
        let runningNames = targets.filter { !$0.runningApplications().isEmpty }.map(\.name)
        let targetNames = targets.map { "\($0.name) (v\($0.displayVersion))" }.joined(separator: sep)
        var detail = tr(
            "Target original version: v\(original.displayVersion)\nClones to upgrade: \(targetNames)\n\nLogin sessions and chat history will be preserved.",
            "目标原版版本：v\(original.displayVersion)\n待升级分身：\(targetNames)\n\n分身的登录态与聊天记录会完整保留。"
        )
        if !runningNames.isEmpty {
            detail += tr(
                "\n\nThese running clones will quit before upgrading and relaunch automatically afterward:\n\(runningNames.joined(separator: sep))",
                "\n\n以下正在运行的分身会在升级前自动退出，并在升级完成后重新打开：\n\(runningNames.joined(separator: sep))"
            )
        }

        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = tr(
            targets.count == 1 ? "Upgrade 1 clone to original version?" : "Upgrade \(targets.count) clones to original version?",
            "将 \(targets.count) 个分身升级至原版版本？"
        )
        alert.informativeText = detail
        alert.addButton(withTitle: runningNames.isEmpty ? tr("Upgrade All", "全部升级") : tr("Quit & Upgrade All", "退出并全部升级"))
        alert.addButton(withTitle: tr("Cancel", "取消"))

        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { return }
            self.runUpgradeClones(targets, original: original)
        }
    }

    private func runUpgradeClones(_ targets: [GeminiInstance], original: GeminiInstance) {
        let total = targets.count
        setBusy(tr("Preparing to upgrade clones...", "正在准备升级分身..."))
        cloneQueue.async { [weak self] in
            var succeeded: [GeminiInstance] = []
            var failures: [(String, Error)] = []

            for (index, clone) in targets.enumerated() {
                DispatchQueue.main.async {
                    self?.setBusy(tr("Upgrading \(clone.name) (\(index + 1)/\(total))...", "正在升级 \(clone.name) (\(index + 1)/\(total))..."))
                }
                let wasRunning = !clone.runningApplications().isEmpty
                if wasRunning, !CloneManager.terminateRunning(clone, timeout: 6.0) {
                    failures.append((clone.name, CloneManagerError.instanceStillRunning(clone.name)))
                    continue
                }
                do {
                    let updated = try CloneManager.upgradeClone(clone, from: original)
                    succeeded.append(updated)
                    if wasRunning {
                        DispatchQueue.main.async {
                            self?.openApp(at: updated.url, name: updated.name)
                        }
                    }
                } catch {
                    failures.append((clone.name, error))
                }
            }

            DispatchQueue.main.async {
                guard let self else { return }
                self.setBusy(nil)
                if !succeeded.isEmpty {
                    let names = succeeded.map(\.name).joined(separator: tr(", ", "、"))
                    self.latest.stringValue = tr("Upgraded \(names) → v\(original.displayVersion)", "已升级 \(names) → v\(original.displayVersion)")
                }
                self.refresh()
                if !failures.isEmpty {
                    let colon = tr(": ", "：")
                    let message = failures.map { "\($0.0)\(colon)\($0.1.localizedDescription)" }.joined(separator: "\n")
                    let alert = NSAlert()
                    alert.alertStyle = .warning
                    alert.messageText = succeeded.isEmpty
                        ? tr("Clone Upgrade Failed", "分身升级失败")
                        : tr("Some Clones Failed to Upgrade", "部分分身升级失败")
                    alert.informativeText = message
                    alert.beginSheetModal(for: self.window)
                }
            }
        }
    }

    @objc private func promptDeleteClone(_ sender: InstanceActionButton) {
        guard busyMessage == nil else { return }
        let clone = sender.instance
        guard !clone.isOriginal else {
            showError(tr("Cannot Delete Original App", "无法删除原版应用"), CloneManagerError.cannotModifyOriginal)
            return
        }

        let isRunning = !clone.runningApplications().isEmpty
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = tr("Delete clone \"\(clone.name)\"?", "确定要删除分身「\(clone.name)」吗？")

        var detail = tr(
            "App path: \(clone.url.path)\nBundle ID: \(clone.id)\n\nBy default only the .app bundle is moved to Trash, keeping this clone's login session and chat data. Check the option below to permanently remove local data as well.",
            "应用路径：\(clone.url.path)\nBundle ID：\(clone.id)\n\n默认仅将应用包移至废纸篓，保留该分身的本地登录态与聊天数据；如需彻底清理，请勾选下方选项。"
        )
        if isRunning {
            detail += tr(
                "\n\nNote: \(clone.name) is currently running and will be quit before deletion.",
                "\n\n注意：\(clone.name) 当前正在运行，删除前会先退出该应用。"
            )
        }
        alert.informativeText = detail

        let cleanupCheck = NSButton(checkboxWithTitle: tr("Also permanently delete this clone's local login session and data (cannot be undone)", "同时永久删除该分身的本地登录态与数据（不可恢复）"), target: nil, action: nil)
        cleanupCheck.state = .off
        cleanupCheck.sizeToFit()
        alert.accessoryView = cleanupCheck

        // Put Cancel as the default Return-key button to prevent accidental deletion.
        let cancelButton = alert.addButton(withTitle: tr("Cancel", "取消"))
        let deleteButton = alert.addButton(withTitle: tr("Delete", "确认删除"))
        deleteButton.hasDestructiveAction = true
        cancelButton.keyEquivalent = "\r"
        deleteButton.keyEquivalent = ""

        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertSecondButtonReturn else { return }
            let removeData = cleanupCheck.state == .on
            self.runDeleteClone(clone, removeLocalData: removeData)
        }
    }

    private func runDeleteClone(_ clone: GeminiInstance, removeLocalData: Bool) {
        setBusy(tr("Deleting \(clone.name)...", "正在删除 \(clone.name)..."))
        cloneQueue.async { [weak self] in
            if !clone.runningApplications().isEmpty, !CloneManager.terminateRunning(clone, timeout: 6.0) {
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.setBusy(nil)
                    self.showError(tr("Failed to delete \(clone.name)", "未能删除 \(clone.name)"), CloneManagerError.instanceStillRunning(clone.name))
                    self.refresh()
                }
                return
            }
            do {
                try CloneManager.deleteClone(clone, removeLocalData: removeLocalData)
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.enabled.remove(clone.id)
                    UserDefaults.standard.set(self.enabled.sorted(), forKey: enabledKey)
                    self.setBusy(nil)
                    self.latest.stringValue = removeLocalData
                        ? tr("Deleted \(clone.name) and local data", "已删除 \(clone.name) 及本地数据")
                        : tr("Moved \(clone.name) to Trash", "已将 \(clone.name) 移至废纸篓")
                    self.refresh()
                }
            } catch {
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.setBusy(nil)
                    self.showError(tr("Failed to delete \(clone.name)", "删除 \(clone.name) 失败"), error)
                    self.refresh()
                }
            }
        }
    }

    private func showError(_ title: String, _ error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = error.localizedDescription
        alert.beginSheetModal(for: window)
    }
}

// MARK: - Self Tests & CLI Entry

private func testNewCloneDiscovery() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let contents = root.appendingPathComponent("Gemini-6.app/Contents")
    try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    precondition(GeminiInstance.discover(in: [root]).isEmpty)
    let info = ["CFBundleIdentifier": "\(geminiID).clone6", "CFBundleExecutable": "Gemini"]
    let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
    try data.write(to: contents.appendingPathComponent("Info.plist"))
    precondition(GeminiInstance.discover(in: [root]).isEmpty)
    let macOS = contents.appendingPathComponent("MacOS")
    try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: false)
    let executable = macOS.appendingPathComponent("Gemini")
    try Data().write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    precondition(GeminiInstance.discover(in: [root]).map(\.number) == [6])
}

private func runDiagnose() {
    let trusted = AXIsProcessTrusted()
    say("Accessibility trusted: \(trusted)")
    let instances = GeminiInstance.discover()
    let original = instances.first(where: \.isOriginal)
    for instance in instances {
        let syncState: String
        if instance.isOriginal {
            syncState = "original"
        } else if let original {
            syncState = instance.needsUpgrade(relativeTo: original) ? "outdated" : "synced"
        } else {
            syncState = "no-original"
        }
        let running = instance.runningApplications()
        if running.isEmpty {
            say("\(instance.name)\tv\(instance.displayVersion)\t\(syncState)\tstopped")
            continue
        }
        for app in running {
            let pid = app.processIdentifier
            let stale = instance.needsRestartForUpdatedBundle() ? "needs-restart" : "current"
            guard trusted else {
                say("\(instance.name)\tv\(instance.displayVersion)\t\(syncState)\tpid=\(pid)\t\(stale)\tax=untrusted")
                continue
            }
            let axApp = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(axApp, 2.0)
            var winsVal: CFTypeRef?
            let err = AXUIElementCopyAttributeValue(axApp, "AXWindows" as CFString, &winsVal)
            let snapshots = err == .success ? inspectConversations(in: axApp, pid: pid) : []
            let cards = snapshots.flatMap(\.cards)
            let cardSummary = cards.map { "\($0.action)[\($0.label)]" }.joined(separator: ",")
            say("\(instance.name)\tv\(instance.displayVersion)\t\(syncState)\tpid=\(pid)\t\(stale)\taxErr=\(err.rawValue)\twindows=\(snapshots.count)\tcards=\(cards.count)\t\(cardSummary)")
        }
    }
}

func runLauncher() {
    if CommandLine.arguments.contains("--self-test") {
        testApprovalHistory()
        precondition(GeminiInstance.number(for: "Gemini.app") == 0)
        precondition(GeminiInstance.number(for: "Gemini1.app") == 1)
        precondition(GeminiInstance.number(for: "Gemini-27.app") == 27)
        precondition(GeminiInstance.number(for: "Gemini-0.app") == nil)
        precondition(GeminiInstance.number(for: "Gemini-Tools.app") == nil)
        precondition(buttonLabel("允许，键盘快捷键为 Command Return") == "允许")
        do {
            try testNewCloneDiscovery()
            try testCloneManager()
            try testApprovalAudit()
        } catch {
            say("Launcher test failed: \(error)")
            exit(1)
        }
        say("Launcher tests passed.")
        return
    }
    if CommandLine.arguments.contains("--list") {
        let enabled = Set(UserDefaults.standard.stringArray(forKey: enabledKey) ?? [])
        let discovered = GeminiInstance.discover()
        let original = discovered.first(where: \.isOriginal)
        for instance in discovered {
            let sync: String
            if instance.isOriginal {
                sync = "original"
            } else if let original {
                sync = instance.needsUpgrade(relativeTo: original) ? "outdated" : "synced"
            } else {
                sync = "no-original"
            }
            say("\(instance.name)\tv\(instance.displayVersion)\t\(sync)\t\(enabled.contains(instance.id) ? "on" : "off")\t\(instance.url.path)")
        }
        return
    }
    if CommandLine.arguments.contains("--diagnose") {
        runDiagnose()
        return
    }
    let app = NSApplication.shared
    let delegate = Launcher()
    app.delegate = delegate
    app.setActivationPolicy(.regular)
    withExtendedLifetime(delegate) { app.run() }
}
