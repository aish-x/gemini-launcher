// SPDX-License-Identifier: MIT

import AppKit
import Darwin

struct ApprovalRecord: Codable {
    enum Outcome: String, Codable, CaseIterable {
        case clicked
        case clickFailed
        case responseObserved

        var title: String {
            switch self {
            case .clicked: return tr("Clicked Allow", "已点击允许")
            case .clickFailed: return tr("Click Failed", "点击失败")
            case .responseObserved: return tr("Response Observed", "观察到继续回答")
            }
        }
    }

    let attemptID: UUID
    let time: Date
    let instance: String
    let conversation: String
    let action: String
    let button: String
    let outcome: Outcome
    let axError: Int32?

    func responseObserved() -> ApprovalRecord {
        ApprovalRecord(attemptID: attemptID, time: Date(), instance: instance, conversation: conversation,
                       action: action, button: button, outcome: .responseObserved, axError: nil)
    }

    var dateLabel: String {
        Self.formatter.string(from: time)
    }

    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()
}

private enum ApprovalPeriod: String, CaseIterable {
    case all, today, yesterday, sevenDays, thirtyDays

    var title: String {
        switch self {
        case .all: return tr("All Time", "不限时间")
        case .today: return tr("Today", "今天")
        case .yesterday: return tr("Yesterday", "昨天")
        case .sevenDays: return tr("Last 7 Days", "最近 7 天")
        case .thirtyDays: return tr("Last 30 Days", "最近 30 天")
        }
    }

    func bounds(now: Date, calendar: Calendar) -> Range<Date>? {
        let offsets: (Int, Int)
        switch self {
        case .all: return nil
        case .today: offsets = (0, 1)
        case .yesterday: offsets = (-1, 0)
        case .sevenDays: offsets = (-6, 1)
        case .thirtyDays: offsets = (-29, 1)
        }
        let today = calendar.startOfDay(for: now)
        guard let start = calendar.date(byAdding: .day, value: offsets.0, to: today),
              let end = calendar.date(byAdding: .day, value: offsets.1, to: today) else { return nil }
        return start..<end
    }
}

private struct ApprovalFilter {
    let instance: String?
    let outcome: ApprovalRecord.Outcome?
    let period: ApprovalPeriod
    let query: String

    var isActive: Bool {
        instance != nil || outcome != nil || period != .all || query.contains { !$0.isWhitespace }
    }

    func apply(to records: [ApprovalRecord], now: Date = Date(), calendar: Calendar = .current) -> [ApprovalRecord] {
        guard isActive else { return records }
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        let bounds = period.bounds(now: now, calendar: calendar)
        return records.filter { record in
            if let instance, record.instance != instance { return false }
            if let outcome, record.outcome != outcome { return false }
            if let bounds, !bounds.contains(record.time) { return false }
            if terms.isEmpty { return true }
            let values = [record.instance, record.conversation, record.action, record.outcome.title, record.dateLabel]
            return terms.allSatisfy { term in values.contains { $0.localizedCaseInsensitiveContains(term) } }
        }
    }
}

final class ApprovalAudit {
    private let directory: URL
    private let limit: Int
    private let lock = NSLock()

    init(directory: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Gemini Instance Launcher", isDirectory: true),
         limit: Int = 2 * 1024 * 1024) {
        self.directory = directory
        self.limit = limit
    }

    private var instances: URL { directory.appendingPathComponent("Instances", isDirectory: true) }

    static func instanceStem(_ name: String) -> String? {
        if name == "Gemini" { return name }
        guard name.hasPrefix("Gemini-"), let number = Int(name.dropFirst(7)),
              number > 0, name == "Gemini-\(number)" else { return nil }
        return name
    }

    private static func read(_ url: URL) throws -> Data? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let type = try FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType
        guard type == .typeRegular else { throw CocoaError(.fileReadInvalidFileName) }
        return try Data(contentsOf: url)
    }

    private static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    private func prepareInstanceFiles() throws {
        let files = FileManager.default
        if files.fileExists(atPath: instances.path) {
            let type = try files.attributesOfItem(atPath: instances.path)[.type] as? FileAttributeType
            guard type == .typeDirectory else { throw CocoaError(.fileWriteInvalidFileName) }
            return
        }
        try files.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let staging = directory.appendingPathComponent(".instances-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: staging) }

        // The old files are never rewritten. Publish the complete split in one move.
        let decoder = Self.decoder()
        var byInstance: [String: Data] = [:]
        for name in ["approvals.previous.jsonl", "approvals.jsonl"] {
            guard let data = try Self.read(directory.appendingPathComponent(name)) else { continue }
            for line in data.split(separator: 10) {
                let record = try decoder.decode(ApprovalRecord.self, from: line)
                guard let stem = Self.instanceStem(record.instance) else { throw CocoaError(.fileReadCorruptFile) }
                byInstance[stem, default: Data()].append(line)
                byInstance[stem, default: Data()].append(10)
            }
        }
        for (stem, data) in byInstance {
            try Self.append(data, to: staging.appendingPathComponent("\(stem).jsonl"))
        }
        try files.moveItem(at: staging, to: instances)
    }

    func logFolder() throws -> URL {
        lock.lock()
        defer { lock.unlock() }
        try prepareInstanceFiles()
        return instances
    }

    private static func append(_ data: Data, to url: URL) throws {
        let fd = open(url.path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try handle.write(contentsOf: data)
        try handle.close()
    }

    func append(_ record: ApprovalRecord) throws {
        guard let stem = Self.instanceStem(record.instance) else { throw CocoaError(.fileWriteInvalidFileName) }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        var line = try encoder.encode(record)
        line.append(10)

        lock.lock()
        defer { lock.unlock() }
        try prepareInstanceFiles()
        let current = instances.appendingPathComponent("\(stem).jsonl")
        let previous = instances.appendingPathComponent("\(stem).previous.jsonl")
        let files = FileManager.default
        if let attributes = try? files.attributesOfItem(atPath: current.path),
           let size = attributes[.size] as? NSNumber, size.intValue + line.count > limit {
            guard attributes[.type] as? FileAttributeType == .typeRegular else {
                throw CocoaError(.fileWriteInvalidFileName)
            }
            if files.fileExists(atPath: previous.path) { try files.removeItem(at: previous) }
            try files.moveItem(at: current, to: previous)
        }
        try Self.append(line, to: current)
    }

    private static func isManagedInstanceLog(_ filename: String) -> Bool {
        if filename.hasSuffix(".previous.jsonl") {
            return instanceStem(String(filename.dropLast(".previous.jsonl".count))) != nil
        }
        if filename.hasSuffix(".jsonl") {
            return instanceStem(String(filename.dropLast(".jsonl".count))) != nil
        }
        return false
    }

    func records() throws -> [ApprovalRecord] {
        lock.lock()
        let chunks: [Data]
        do {
            defer { lock.unlock() }
            try prepareInstanceFiles()
            let urls = try FileManager.default.contentsOfDirectory(at: instances, includingPropertiesForKeys: nil)
            chunks = try urls.filter { Self.isManagedInstanceLog($0.lastPathComponent) }
                .sorted { $0.lastPathComponent > $1.lastPathComponent }
                .compactMap(Self.read)
        }
        let decoder = Self.decoder()
        return chunks.flatMap { data in
            data.split(separator: 10).compactMap { try? decoder.decode(ApprovalRecord.self, from: $0) }
        }.reversed().sorted { $0.time > $1.time }
    }

    func clearAll() throws {
        lock.lock()
        defer { lock.unlock() }
        try prepareInstanceFiles()
        let files = FileManager.default
        let urls = try files.contentsOfDirectory(at: instances, includingPropertiesForKeys: nil)
        for url in urls where Self.isManagedInstanceLog(url.lastPathComponent) {
            let type = try files.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType
            guard type == .typeRegular else { continue }
            try files.removeItem(at: url)
        }
        for legacy in ["approvals.jsonl", "approvals.previous.jsonl"] {
            let url = directory.appendingPathComponent(legacy)
            guard files.fileExists(atPath: url.path) else { continue }
            let type = try files.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType
            guard type == .typeRegular else { continue }
            try files.removeItem(at: url)
        }
    }
}

final class ApprovalAuditWindow: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    private let audit: ApprovalAudit
    private let loadQueue = DispatchQueue(label: "local.gemini-instance-launcher.audit-load", qos: .userInitiated)
    private var loadGeneration = 0
    private let search = NSSearchField()
    private let instances = NSPopUpButton(frame: .zero, pullsDown: false)
    private let outcomes = NSPopUpButton(frame: .zero, pullsDown: false)
    private let periods = NSPopUpButton(frame: .zero, pullsDown: false)
    private let clear = NSButton(title: tr("Clear Filters", "清除筛选"), target: nil, action: nil)
    private let clearAllButton = NSButton(title: tr("Clear Logs", "清空记录"), target: nil, action: nil)
    private let status = NSTextField(labelWithString: "")
    private let table = NSTableView()
    private var allRecords: [ApprovalRecord] = []
    private var filtered: [ApprovalRecord] = []
    var didClear: (() -> Void)?

    init(audit: ApprovalAudit) {
        self.audit = audit
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 455),
                              styleMask: [.titled, .closable, .resizable],
                              backing: .buffered, defer: false)
        super.init(window: window)
        window.title = tr("Approval Audit", "审批记录")
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 690, height: 300)
        window.center()
        window.setFrameAutosaveName("GeminiApprovalAudit")

        search.placeholderString = tr("Search instance, conversation, action, or time", "搜索实例、对话、操作或时间")
        search.sendsSearchStringImmediately = true
        search.target = self
        search.action = #selector(filter)
        let folder = NSButton(title: tr("Open Log Folder", "打开日志文件夹"), target: self, action: #selector(openFolder))
        folder.bezelStyle = .rounded
        folder.setContentHuggingPriority(.required, for: .horizontal)
        clearAllButton.bezelStyle = .rounded
        clearAllButton.target = self
        clearAllButton.action = #selector(confirmClearAll)
        clearAllButton.isEnabled = false
        clearAllButton.setAccessibilityLabel(tr("Clear all approval logs", "一键清空全部审批记录"))
        clearAllButton.setContentHuggingPriority(.required, for: .horizontal)
        let toolbar = NSStackView(views: [search, folder, clearAllButton])
        toolbar.orientation = .horizontal
        toolbar.alignment = .centerY
        toolbar.spacing = 10

        let filters = makeFilters()
        for (key, title, width, minWidth) in [
            ("time", tr("Time", "时间"), 155.0, 138.0),
            ("instance", tr("Instance", "实例"), 86.0, 72.0),
            ("conversation", tr("Conversation", "对话"), 235.0, 125.0),
            ("action", tr("Action", "操作"), 235.0, 135.0),
            ("outcome", tr("Outcome", "结果"), 125.0, 117.0)
        ] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(key))
            column.title = title
            column.width = width
            column.minWidth = minWidth
            table.addTableColumn(column)
        }
        table.usesAlternatingRowBackgroundColors = true
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.rowHeight = 22
        table.dataSource = self
        table.delegate = self
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        status.textColor = .secondaryLabelColor
        let root = NSStackView(views: [toolbar, filters, scroll, status])
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 10
        root.translatesAutoresizingMaskIntoConstraints = false
        let content = window.contentView!
        content.addSubview(root)
        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: content.topAnchor, constant: 14),
            root.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14),
            root.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            root.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 140),
        ])
        for view in root.arrangedSubviews {
            view.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
        }
        window.initialFirstResponder = search
    }

    required init?(coder: NSCoder) { fatalError("Not supported") }

    private func makeFilters() -> NSStackView {
        instances.addItem(withTitle: tr("All Instances", "全部实例"))
        outcomes.addItem(withTitle: tr("All Outcomes", "全部结果"))
        for outcome in ApprovalRecord.Outcome.allCases {
            outcomes.addItem(withTitle: outcome.title)
            outcomes.lastItem?.representedObject = outcome.rawValue
        }
        for period in ApprovalPeriod.allCases {
            periods.addItem(withTitle: period.title)
            periods.lastItem?.representedObject = period.rawValue
        }
        for (menu, label, width) in [
            (instances, tr("Filter by instance", "按实例筛选"), 138.0),
            (outcomes, tr("Filter by outcome", "按结果筛选"), 156.0),
            (periods, tr("Filter by time", "按时间筛选"), 132.0)
        ] {
            menu.target = self
            menu.action = #selector(filter)
            menu.setAccessibilityLabel(label)
            menu.widthAnchor.constraint(equalToConstant: width).isActive = true
        }
        clear.bezelStyle = .rounded
        clear.target = self
        clear.action = #selector(resetFilters)
        clear.isEnabled = false
        clear.setContentHuggingPriority(.required, for: .horizontal)
        let row = NSStackView(views: [instances, outcomes, periods, NSView(), clear])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        return row
    }

    private func updateInstances() {
        let selected = instances.selectedItem?.representedObject as? String
        var names = Set(allRecords.map(\.instance))
        if let selected { names.insert(selected) }
        let sorted = names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        guard sorted != Array(instances.itemTitles.dropFirst()) else { return }
        instances.removeAllItems()
        instances.addItem(withTitle: tr("All Instances", "全部实例"))
        for name in sorted {
            instances.addItem(withTitle: name)
            instances.lastItem?.representedObject = name
        }
        if let selected {
            instances.selectItem(withTitle: selected)
        }
    }

    func reload() {
        loadGeneration += 1
        let generation = loadGeneration
        status.stringValue = tr("Loading approval logs...", "正在加载审批记录...")
        loadQueue.async { [weak self] in
            guard let self else { return }
            do {
                let loaded = try self.audit.records()
                DispatchQueue.main.async {
                    guard self.loadGeneration == generation else { return }
                    self.allRecords = loaded
                    self.updateInstances()
                    self.filter()
                }
            } catch {
                DispatchQueue.main.async {
                    guard self.loadGeneration == generation else { return }
                    self.status.stringValue = tr("Failed to read approval logs: \(error.localizedDescription)", "未能读取审批记录：\(error.localizedDescription)")
                }
            }
        }
    }

    func appendRecord(_ record: ApprovalRecord) {
        allRecords.insert(record, at: 0)
        updateInstances()
        filter()
    }

    @objc private func filter() {
        let selection = ApprovalFilter(
            instance: instances.selectedItem?.representedObject as? String,
            outcome: (outcomes.selectedItem?.representedObject as? String).flatMap(ApprovalRecord.Outcome.init(rawValue:)),
            period: (periods.selectedItem?.representedObject as? String).flatMap(ApprovalPeriod.init(rawValue:)) ?? .all,
            query: search.stringValue
        )
        filtered = selection.apply(to: allRecords)
        clear.isEnabled = selection.isActive
        clearAllButton.isEnabled = !allRecords.isEmpty
        table.reloadData()
        if allRecords.isEmpty {
            status.stringValue = tr("No approval logs yet", "暂无审批记录")
        } else if filtered.isEmpty {
            status.stringValue = tr("No matching logs · \(allRecords.count) total", "没有符合条件的记录 · 共 \(allRecords.count) 条")
        } else {
            status.stringValue = tr("Showing \(filtered.count) of \(allRecords.count)", "显示 \(filtered.count) 条 · 共 \(allRecords.count) 条")
        }
    }

    @objc private func confirmClearAll() {
        guard let window, !allRecords.isEmpty else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = tr("Clear all \(allRecords.count) approval logs?", "确定要清空全部 \(allRecords.count) 条审批记录吗？")
        alert.informativeText = tr("This permanently removes all locally stored approval logs for all instances and cannot be undone.", "此操作将删除本地保存的所有实例审批日志，清空后无法恢复。")
        let cancelButton = alert.addButton(withTitle: tr("Cancel", "取消"))
        let confirmButton = alert.addButton(withTitle: tr("Clear All", "确认清空"))
        confirmButton.hasDestructiveAction = true
        cancelButton.keyEquivalent = "\r"
        confirmButton.keyEquivalent = ""
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertSecondButtonReturn else { return }
            self.performClearAll()
        }
    }

    private func performClearAll() {
        do {
            loadGeneration += 1
            try audit.clearAll()
            allRecords = []
            filtered = []
            search.stringValue = ""
            for menu in [instances, outcomes, periods] { menu.selectItem(at: 0) }
            updateInstances()
            clear.isEnabled = false
            clearAllButton.isEnabled = false
            table.reloadData()
            status.stringValue = tr("All approval logs cleared", "已清空全部审批记录")
            didClear?()
        } catch {
            status.stringValue = tr("Failed to clear approval logs: \(error.localizedDescription)", "未能清空审批记录：\(error.localizedDescription)")
        }
    }

    @objc private func resetFilters() {
        search.stringValue = ""
        for menu in [instances, outcomes, periods] { menu.selectItem(at: 0) }
        updateInstances()
        filter()
    }

    @objc private func openFolder() {
        do {
            NSWorkspace.shared.open(try audit.logFolder())
        } catch {
            status.stringValue = tr("Failed to open log folder: \(error.localizedDescription)", "未能打开日志文件夹：\(error.localizedDescription)")
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { filtered.count }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        guard let column else { return nil }
        let record = filtered[row]
        let content: String
        switch column.identifier.rawValue {
        case "time": content = record.dateLabel
        case "instance": content = record.instance
        case "conversation": content = record.conversation
        case "action": content = record.action
        default:
            content = record.axError.map { "\(record.outcome.title) (\($0))" } ?? record.outcome.title
        }
        let view = (tableView.makeView(withIdentifier: column.identifier, owner: self) as? NSTextField)
            ?? NSTextField(labelWithString: "")
        view.identifier = column.identifier
        view.stringValue = content
        view.toolTip = content
        view.lineBreakMode = .byTruncatingTail
        return view
    }
}

func testApprovalAudit() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    let store = ApprovalAudit(directory: url, limit: 300)
    let record = ApprovalRecord(attemptID: UUID(), time: Date(), instance: "Gemini-2", conversation: "Workspace",
                                action: "工具 · List Windows", button: "允许", outcome: .clicked, axError: nil)
    try store.append(record)
    try store.append(record.responseObserved())
    let other = ApprovalRecord(attemptID: UUID(), time: record.time.addingTimeInterval(60),
                               instance: "Gemini-3", conversation: "Test", action: "运行命令",
                               button: "允许一次", outcome: .clicked, axError: nil)
    try store.append(other)
    let read = try store.records()
    precondition(read.first?.attemptID == other.attemptID)
    let firstInstance = read.filter { $0.instance == record.instance }
    precondition(firstInstance.map(\.outcome) == [.responseObserved, .clicked])
    precondition(firstInstance.allSatisfy { $0.attemptID == record.attemptID && $0.button == record.button })
    let folder = try store.logFolder()
    let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    precondition(names == ["Gemini-2.jsonl", "Gemini-2.previous.jsonl", "Gemini-3.jsonl"])
    let attributes = try FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent("Gemini-2.jsonl").path)
    precondition((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)

    // Verify one-click clear removes all logs cleanly and does not break future writes
    try store.clearAll()
    let clearedRecords = try store.records()
    precondition(clearedRecords.isEmpty)
    let remainingFiles = try FileManager.default.contentsOfDirectory(atPath: folder.path)
    precondition(remainingFiles.isEmpty)
    try store.append(other)
    let afterAppend = try store.records()
    precondition(afterAppend.map(\.attemptID) == [other.attemptID])

    try testApprovalMigration(record, other: other)
    testApprovalFilters()
}

private func testApprovalMigration(_ record: ApprovalRecord, other: ApprovalRecord) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    func line(_ record: ApprovalRecord) throws -> Data {
        var data = try encoder.encode(record)
        data.append(10)
        return data
    }
    let previous = try line(record)
    let current = try line(record.responseObserved()) + line(other)
    let previousURL = root.appendingPathComponent("approvals.previous.jsonl")
    let currentURL = root.appendingPathComponent("approvals.jsonl")
    try previous.write(to: previousURL)
    try current.write(to: currentURL)
    let migrated = ApprovalAudit(directory: root)
    let read = try migrated.records()
    precondition(read.count == 3 && read.first?.attemptID == other.attemptID)
    let folder = try migrated.logFolder()
    let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    precondition(names == ["Gemini-2.jsonl", "Gemini-3.jsonl"])
    let originalPrevious = try Data(contentsOf: previousURL)
    let originalCurrent = try Data(contentsOf: currentURL)
    precondition(originalPrevious == previous && originalCurrent == current)
    let reopened = try ApprovalAudit(directory: root).records()
    precondition(reopened.map(\.attemptID) == read.map(\.attemptID))
    try migrated.clearAll()
    let migratedAfterClear = try migrated.records()
    precondition(migratedAfterClear.isEmpty)
    precondition(!FileManager.default.fileExists(atPath: currentURL.path))
    precondition(!FileManager.default.fileExists(atPath: previousURL.path))
    let reopenedAfterClear = try ApprovalAudit(directory: root).records()
    precondition(reopenedAfterClear.isEmpty)
    precondition(ApprovalAudit.instanceStem("Gemini-../../notes") == nil)
}

private func testApprovalFilters() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    let now = calendar.date(from: DateComponents(year: 2026, month: 1, day: 15, hour: 12))!
    let midnight = calendar.startOfDay(for: now)
    func record(_ time: Date, _ instance: String = "Gemini-2", _ outcome: ApprovalRecord.Outcome = .clickFailed,
                _ action: String = "工具 · List Windows") -> ApprovalRecord {
        ApprovalRecord(attemptID: UUID(), time: time, instance: instance, conversation: "Workspace", action: action,
                       button: "允许", outcome: outcome, axError: nil)
    }
    let today = record(midnight)
    let yesterday = record(midnight.addingTimeInterval(-1))
    let recent = record(calendar.date(byAdding: .day, value: -6, to: midnight)!)
    let outsideWeek = record(calendar.date(byAdding: .day, value: -7, to: midnight)!)
    let other = record(now, "Gemini-3")
    let clicked = record(now, "Gemini-2", .clicked)
    let anotherTool = record(now, "Gemini-2", .clickFailed, "运行命令")
    let sample = [today, yesterday, recent, outsideWeek, other, clicked, anotherTool]
    func filtered(_ period: ApprovalPeriod, query: String = "workspace list") -> [UUID] {
        ApprovalFilter(instance: "Gemini-2", outcome: .clickFailed, period: period, query: query)
            .apply(to: sample, now: now, calendar: calendar).map(\.attemptID)
    }
    precondition(filtered(.today) == [today.attemptID])
    precondition(filtered(.yesterday) == [yesterday.attemptID])
    precondition(filtered(.sevenDays) == [today.attemptID, yesterday.attemptID, recent.attemptID])
    precondition(filtered(.thirtyDays) == [today.attemptID, yesterday.attemptID, recent.attemptID, outsideWeek.attemptID])
    precondition(filtered(.all, query: "not a match").isEmpty)
    let clear = ApprovalFilter(instance: nil, outcome: nil, period: .all, query: "")
    precondition(!clear.isActive && clear.apply(to: sample).map(\.attemptID) == sample.map(\.attemptID))
}
