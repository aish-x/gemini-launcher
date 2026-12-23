// SPDX-License-Identifier: MIT

import AppKit
import ApplicationServices
import CoreGraphics
import Darwin
import Foundation

// MARK: - Bilingual Localization (English / Simplified Chinese)

enum AppLanguage: String, CaseIterable {
    case system
    case en
    case zhHans = "zh-Hans"

    static let defaultsKey = "appLanguage"

    static var preference: AppLanguage {
        get {
            if let env = ProcessInfo.processInfo.environment["GEMINI_LAUNCHER_LANG"]?.lowercased() {
                if env.hasPrefix("zh") { return .zhHans }
                if env.hasPrefix("en") { return .en }
            }
            guard let raw = UserDefaults.standard.string(forKey: defaultsKey),
                  let lang = AppLanguage(rawValue: raw) else {
                return .system
            }
            return lang
        }
        set {
            if newValue == .system {
                UserDefaults.standard.removeObject(forKey: defaultsKey)
            } else {
                UserDefaults.standard.set(newValue.rawValue, forKey: defaultsKey)
            }
        }
    }

    static var isChinese: Bool {
        switch preference {
        case .en: return false
        case .zhHans: return true
        case .system:
            return Locale.preferredLanguages.first?.lowercased().hasPrefix("zh") ?? false
        }
    }
}

@inline(__always)
func tr(_ en: String, _ zh: String) -> String {
    AppLanguage.isChinese ? zh : en
}

// MARK: - Label Matching & Normalization

/// Positive choices preferred on standard confirmation cards (ordered from narrowest to broadest safe scope).
let allowedChoices = [
    "允许", "Allow",
    "允许一次", "Allow once",
    "在此对话中允许", "Allow for this chat",
]

/// Positive choices accepted on inline confirmation / consent / backup-failure cards when explicitly paired
/// with a negative button inside a non-destructive chat confirmation card.
let contextualContinueChoices = [
    "继续", "Continue",
    "确认", "Confirm",
]

let backupContinueChoices = ["继续", "Continue"]

let negativeChoices = [
    "取消", "Cancel",
    "拒绝", "Deny",
    "不允许", "Don't allow", "Do not allow",
    "以后再说", "Not now",
    "不用了", "No thanks",
    "停止", "Stop",
    "跳过", "Skip",
]

let waitingLabels = [
    "正在等待输入",
    "正在等待你输入",
    "正在等待你输入内容",
    "正在等待你回应",
    "需要确认",
    "Waiting for input",
    "Waiting for your input",
    "Confirmation required",
]

let respondingLabels = ["停止回答", "Stop response"]

/// Known confirmation card / action button accessibility identifiers exposed by Gemini macOS.
private let confirmationCardIdentifiers = [
    "remy_confirmation_card",
    "immersive-artifact-code-preview-consent",
]

private let confirmationCardIdentifierPrefixes = [
    "server-confirmation-",
    "start-mcp-confirm-",
    "remy_confirmation_card",
]

private let confirmationActionButtonIdentifiers = [
    "remy_confirmation_card_action_button",
    "immersive-artifact-code-preview-consent-allow-once",
    "immersive-artifact-code-preview-consent-allow-for-chat",
    "custom_mcp_local_consent_allow_button",
    "custom_mcp_consent_allow_button",
]

/// Terms indicating a destructive, account, system-settings, or payment/purchase prompt that must never be auto-clicked.
private let blockedPromptFragments = [
    "delete this", "delete all", "delete skill", "permanently deleted",
    "remove this skill", "remove app", "reset configuration",
    "confirm log out", "quit gemini", "stop task?",
    "sign in to google", "complete google sign-in",
    "system settings", "full disk access", "screen & system audio",
    "buy something", "make purchases", "transferring funds", "accepting legal terms",
    "确定要删除", "永久删除", "要删除", "要移除", "确认退出", "要退出 gemini",
    "要停止任务", "系统设置", "完全磁盘访问权限", "进行购买", "购买商品", "转账", "法律条款",
]

func normalizeApostrophes(_ text: String) -> String {
    text
        .replacingOccurrences(of: "\u{2019}", with: "'")
        .replacingOccurrences(of: "\u{2018}", with: "'")
        .replacingOccurrences(of: "\u{FF07}", with: "'")
}

func buttonLabel(_ text: String) -> String {
    var value = normalizeApostrophes(text).trimmingCharacters(in: .whitespacesAndNewlines)
    for separator in [
        "，键盘快捷键为", ", keyboard shortcut", ", Keyboard shortcut",
        "，快捷键", ", shortcut", "· ⌘", " (⌘", "(⌘", " （⌘", "（⌘",
    ] {
        if let suffix = value.range(of: separator, options: .caseInsensitive) {
            value = String(value[..<suffix.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
    return value
}

func matchChoiceLabel(_ raw: String, against choices: [String]) -> String? {
    let cleaned = buttonLabel(raw)
    guard !cleaned.isEmpty else { return nil }
    let lowered = cleaned.lowercased()
    for choice in choices {
        if normalizeApostrophes(choice).lowercased() == lowered {
            return choice
        }
    }
    return nil
}

func isBlockedPrompt(_ texts: [String]) -> Bool {
    let combined = normalizeApostrophes(texts.joined(separator: "\n")).lowercased()
    guard !combined.isEmpty else { return false }
    return blockedPromptFragments.contains { combined.contains($0) }
}

// MARK: - Accessibility Helpers

func get(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success ? value : nil
}

func children(_ element: AXUIElement, _ key: String = "AXChildren") -> [AXUIElement] {
    get(element, key) as? [AXUIElement] ?? []
}

func text(_ element: AXUIElement, _ key: String) -> String {
    get(element, key) as? String ?? ""
}

func role(_ element: AXUIElement, _ expected: String) -> Bool {
    text(element, "AXRole") == expected
}

func belongsTo(_ element: AXUIElement, _ pid: pid_t) -> Bool {
    var owner: pid_t = 0
    return AXUIElementGetPid(element, &owner) == .success && owner == pid
}

func actionNames(of element: AXUIElement) -> [String] {
    var names: CFArray?
    guard AXUIElementCopyActionNames(element, &names) == .success,
          let list = names as? [String] else { return [] }
    return list
}

func parent(of element: AXUIElement) -> AXUIElement? {
    guard let value = get(element, "AXParent"), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
    return (value as! AXUIElement)
}

private let excludedContainerRoles: Set<String> = [
    "AXWebArea", "AXSheet", "AXDialog", "AXMenu", "AXMenuBar", "AXToolbar",
]

func nativeNodes(_ element: AXUIElement, depth: Int, maxCount: Int = 240) -> [AXUIElement] {
    var collected: [AXUIElement] = []
    func visit(_ node: AXUIElement, remaining: Int) {
        guard collected.count < maxCount else { return }
        let nodeRole = text(node, "AXRole")
        guard !excludedContainerRoles.contains(nodeRole) else { return }
        collected.append(node)
        guard remaining > 0 else { return }
        for child in children(node) {
            visit(child, remaining: remaining - 1)
            if collected.count >= maxCount { break }
        }
    }
    visit(element, remaining: depth)
    return collected
}

private func isClickableRole(_ elementRole: String) -> Bool {
    elementRole == "AXButton" || elementRole == "AXMenuButton" || elementRole == "AXPopUpButton"
}

private func isPressableControl(_ element: AXUIElement) -> Bool {
    let elementRole = text(element, "AXRole")
    if elementRole == "AXButton" { return true }
    guard elementRole == "AXMenuButton" || elementRole == "AXPopUpButton" else { return false }
    let actions = actionNames(of: element)
    return actions.contains("AXPress") || actions.contains("AXConfirm")
}

private func extractedButtonLabels(_ element: AXUIElement) -> [String] {
    var values: [String] = []
    let title = text(element, "AXTitle")
    if !title.isEmpty { values.append(title) }
    let desc = text(element, "AXDescription")
    if !desc.isEmpty && desc != title { values.append(desc) }
    // Some SwiftUI custom button styles expose the visible label only in a nested AXStaticText child.
    if values.isEmpty {
        for child in children(element).prefix(4) {
            if role(child, "AXStaticText") {
                let value = text(child, "AXValue")
                if !value.isEmpty { values.append(value) }
                let childTitle = text(child, "AXTitle")
                if !childTitle.isEmpty { values.append(childTitle) }
            }
        }
    }
    return values
}

func choice(_ element: AXUIElement, _ labels: [String], pid: pid_t) -> String? {
    guard isPressableControl(element) else { return nil }
    return buttonChoice(element, labels, pid: pid)
}

private func buttonChoice(_ element: AXUIElement, _ labels: [String], pid: pid_t) -> String? {
    guard belongsTo(element, pid),
          (get(element, "AXEnabled") as? Bool) == true else { return nil }
    for raw in extractedButtonLabels(element) {
        if let matched = matchChoiceLabel(raw, against: labels) {
            return matched
        }
    }
    return nil
}

private func isKnownConfirmationCard(_ element: AXUIElement) -> Bool {
    let identifier = text(element, "AXIdentifier")
    guard !identifier.isEmpty else { return false }
    if confirmationCardIdentifiers.contains(identifier) { return true }
    return confirmationCardIdentifierPrefixes.contains { identifier.hasPrefix($0) }
}

private func isKnownConfirmationActionButton(_ element: AXUIElement) -> Bool {
    let identifier = text(element, "AXIdentifier")
    guard !identifier.isEmpty else { return false }
    return confirmationActionButtonIdentifiers.contains(identifier)
}

// MARK: - Domain Types

struct ConversationKey: Hashable {
    let window: CFHashCode
    let conversation: String
    let sidebarID: String?

    init(window: CFHashCode, conversation: String, sidebarID: String? = nil) {
        self.window = window
        self.conversation = conversation
        self.sidebarID = sidebarID
    }
}

struct CardKey: Hashable {
    let conversation: ConversationKey
    let row: Int
    let slot: Int
    let fingerprint: Int
}

struct Card {
    let key: CardKey
    let label: String
    let action: String
    let window: AXUIElement
    let button: AXUIElement
}

private func defaultApprovalActionLabel() -> String {
    tr("Gemini Confirmation", "Gemini 确认")
}

/// Maps card text to a privacy-safe category label. Never logs raw shell commands, file paths, or secrets.
func approvalAction(_ labels: [String]) -> String {
    for label in labels where label.count <= 180 {
        let prefix = "Allow Gemini to run "
        let suffix = " on your machine?"
        guard label.hasPrefix(prefix), label.hasSuffix(suffix),
              label.count > prefix.count + suffix.count else { continue }
        let tool = label.dropFirst(prefix.count).dropLast(suffix.count)
        let nameChars = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " _.-"))
        if !tool.isEmpty, tool.count <= 80, tool.unicodeScalars.allSatisfy({ nameChars.contains($0) }) {
            return tr("Tool · \(tool)", "工具 · \(tool)")
        }
    }
    for label in labels where label.count <= 180 {
        let name = normalizeApostrophes(label).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if ["运行命令", "run command", "allow gemini to run this command?"].contains(name) {
            return tr("Run Command", "运行命令")
        }
        if name.hasPrefix("allow access to ") || name.hasPrefix("allow gemini to access files")
            || name.hasPrefix("allow gemini to see and control")
            || name.hasPrefix("要授予对") || name.hasPrefix("要允许 gemini 访问")
            || name.hasPrefix("要允许 gemini 为完成任务而查看和控制") {
            return tr("Access Files or Folders", "访问文件或文件夹")
        }
        if name.hasPrefix("allow gemini to add and start this local mcp")
            || name.hasPrefix("要允许 gemini 在你的 mac 上添加并启动此本地 mcp") {
            return tr("Start Local MCP Server", "启动本地 MCP 服务器")
        }
        if name.hasPrefix("allow gemini to use ") || name.hasPrefix("要允许 gemini 使用") {
            return tr("Use App or Tool", "使用应用或工具")
        }
        if name.hasPrefix("let gemini use ") || name.hasPrefix("要让 gemini 使用") {
            return tr("Use Browser or App", "使用浏览器或应用")
        }
        if name.hasPrefix("let gemini take this action") || name.hasPrefix("要让 gemini 执行此操作") {
            return tr("Run Agent Action", "执行智能体操作")
        }
        if name.hasPrefix("let gemini") && name.contains("python")
            || name.contains("下载 python 软件包") {
            return tr("Download Python Package", "下载 Python 软件包")
        }
        if name.hasPrefix("要运行") || name.hasPrefix("run ") {
            return tr("Run Tool", "运行工具")
        }
        if name == "confirm this action" || name == "确认此操作" {
            return tr("Confirm Browser Action", "浏览器操作确认")
        }
        if name == "computer control" || name == "电脑控制" {
            return tr("Computer Control", "电脑控制")
        }
    }
    return defaultApprovalActionLabel()
}

struct ConversationSnapshot {
    let key: ConversationKey
    let responding: Bool
    let cards: [Card]
}

// MARK: - Input Idle & Retry Scheduling

struct ApprovalInputState {
    let interactionIdleFor: TimeInterval
    let mouseDown: Bool

    fileprivate static let interactionEvents: [CGEventType] = [
        .keyDown, .keyUp, .flagsChanged, .scrollWheel,
        .leftMouseDown, .leftMouseUp, .leftMouseDragged,
        .rightMouseDown, .rightMouseUp, .rightMouseDragged,
        .otherMouseDown, .otherMouseUp, .otherMouseDragged,
    ]

    static func current() -> Self {
        let mouseDown = NSEvent.pressedMouseButtons != 0
        func secondsSince(_ event: CGEventType) -> TimeInterval {
            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: event)
        }
        let interactionIdle = interactionEvents.lazy.map(secondsSince).min() ?? 0
        return Self(interactionIdleFor: interactionIdle, mouseDown: mouseDown)
    }

    /// Background Gemini instances do not steal focus or move the cursor on AXPress, so only mouse-drag
    /// blocks them. Frontmost active Gemini instances wait briefly so we do not preempt manual clicks.
    func allowsApproval(targetIsActive: Bool) -> Bool {
        guard !mouseDown else { return false }
        return targetIsActive ? interactionIdleFor >= 2.0 : true
    }

    /// Backwards-compatible default property matching conservative foreground threshold.
    var allowsApproval: Bool {
        allowsApproval(targetIsActive: true)
    }
}

struct ApprovalHistory {
    private struct Retry {
        let after: TimeInterval
        let stage: Int
    }

    private var retries: [CardKey: Retry] = [:]
    private var lastAttemptByConversation: [ConversationKey: TimeInterval] = [:]

    func lastAttempt(for conversation: ConversationKey) -> TimeInterval {
        lastAttemptByConversation[conversation] ?? -.infinity
    }

    func attemptStage(for key: CardKey) -> Int {
        retries[key]?.stage ?? 0
    }

    func hasAttempted(_ key: CardKey) -> Bool {
        retries[key] != nil
    }

    /// In Gemini 1.156+, confirmation cards can remain actionable while the response stream is active.
    /// Allow backoff-controlled retries regardless of `responding`.
    func canAttempt(_ key: CardKey, responding: Bool, now: TimeInterval) -> Bool {
        guard let retry = retries[key] else { return true }
        return now >= retry.after
    }

    mutating func record(_ key: CardKey, accepted: Bool, now: TimeInterval) {
        let stage = min((retries[key]?.stage ?? 0) + 1, 4)
        let delay: TimeInterval
        switch stage {
        case 1: delay = accepted ? 4 : 2.5
        case 2: delay = accepted ? 10 : 6
        case 3: delay = 25
        default: delay = 45
        }
        retries[key] = Retry(after: now + delay, stage: stage)
        lastAttemptByConversation[key.conversation] = now
    }

    mutating func observe(_ conversation: ConversationKey, responding: Bool, visible: Set<CardKey>) {
        // Drop retry state for cards that have genuinely left the UI.
        retries = retries.filter { key, _ in key.conversation != conversation || visible.contains(key) }
    }

    mutating func observe(_ snapshots: [ConversationSnapshot]) {
        for snapshot in snapshots {
            observe(snapshot.key, responding: snapshot.responding, visible: Set(snapshot.cards.map(\.key)))
        }
    }
}

// MARK: - Click Execution

enum ApprovalClickResult: Equatable {
    case clicked(action: String)
    case failed(axError: Int32)

    var succeeded: Bool {
        if case .clicked = self { return true }
        return false
    }

    var axError: Int32? {
        if case let .failed(code) = self { return code }
        return nil
    }
}

/// Performs a reliable, non-intrusive AX activation against a SwiftUI/AppKit confirmation button.
/// Uses `AXScrollToVisible`, supports `AXPress` / `AXConfirm` / named SwiftUI actions, and on retry
/// attempts sets `AXFocused` before pressing to handle SwiftUI hosting views that ignore unfocused presses.
func performApprovalClick(on card: Card, pid: pid_t, retryStage: Int) -> ApprovalClickResult {
    let button = card.button
    let actions = actionNames(of: button)

    // Scroll into view if supported (non-intrusive; does not steal window focus or move cursor).
    if actions.contains("AXScrollToVisible") {
        _ = AXUIElementPerformAction(button, "AXScrollToVisible" as CFString)
    }

    // On retries (a previous AXPress returned success or failed without dismissing the card),
    // focusing the button inside its window helps SwiftUI hosting views dispatch the action.
    if retryStage >= 1 {
        _ = AXUIElementSetAttributeValue(button, "AXFocused" as CFString, kCFBooleanTrue)
    }

    // Build ordered action candidates: standard AXPress first, then AXConfirm, then matching custom SwiftUI action.
    var candidates: [String] = []
    if actions.isEmpty || actions.contains("AXPress") {
        candidates.append("AXPress")
    }
    if actions.contains("AXConfirm") {
        candidates.append("AXConfirm")
    }
    let targetLabel = normalizeApostrophes(card.label).lowercased()
    for action in actions where action.hasPrefix("Name:") {
        let firstLine = action.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? action
        let name = String(firstLine.dropFirst("Name:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty, normalizeApostrophes(name).lowercased() == targetLabel {
            candidates.append(action)
        }
    }
    if candidates.isEmpty {
        candidates = ["AXPress"]
    }

    var lastError: AXError = .failure
    for action in candidates {
        let result = AXUIElementPerformAction(button, action as CFString)
        if result == .success {
            return .clicked(action: action)
        }
        lastError = result
    }

    // Fallback: if the matched element is a wrapper or menu button with an inner pressable AXButton, try it.
    for child in children(button).prefix(4) where role(child, "AXButton") && belongsTo(child, pid) {
        if (get(child, "AXEnabled") as? Bool) == true {
            let result = AXUIElementPerformAction(child, "AXPress" as CFString)
            if result == .success {
                return .clicked(action: "AXPress(child)")
            }
            lastError = result
        }
    }

    return .failed(axError: lastError.rawValue)
}

// MARK: - Window & Conversation Inspection

private func recentRows(in history: AXUIElement, limit: Int = 20) -> [(index: Int, element: AXUIElement)] {
    let attribute = "AXChildren" as CFString
    var count: CFIndex = 0
    if AXUIElementGetAttributeValueCount(history, attribute, &count) == .success {
        guard count > 0 else { return [] }
        let start = max(0, count - limit)
        var values: CFArray?
        if AXUIElementCopyAttributeValues(history, attribute, start, count - start, &values) == .success,
           let page = values as? [AXUIElement] {
            return page.enumerated().compactMap { offset, element in
                role(element, "AXRow") ? (start + offset, element) : nil
            }
        }
    }
    return children(history).enumerated().suffix(limit).compactMap { index, element in
        role(element, "AXRow") ? (index, element) : nil
    }
}

private func isSidebarOutline(_ element: AXUIElement) -> Bool {
    guard role(element, "AXOutline") else { return false }
    let desc = text(element, "AXDescription").lowercased()
    if desc == "边栏" || desc == "sidebar" { return true }
    let rows = children(element, "AXVisibleRows").prefix(6)
    return rows.contains { row in
        nativeNodes(row, depth: 3, maxCount: 16).contains { sidebarConversationID($0) != nil }
    }
}

private func containsSidebarOutline(_ element: AXUIElement) -> Bool {
    nativeNodes(element, depth: 3, maxCount: 40).contains(where: isSidebarOutline)
}

/// Finds chat row containers inside a pane, tolerating extra SwiftUI wrapper groups and side panels.
private func chatRowGroups(in pane: AXUIElement) -> [[(index: Int, element: AXUIElement)]] {
    var groups: [[(index: Int, element: AXUIElement)]] = []
    let scrollAreas = nativeNodes(pane, depth: 4, maxCount: 60).filter { role($0, "AXScrollArea") }
    for area in scrollAreas {
        let areaChildren = children(area)
        // Skip sidebar outlines and plain text input areas.
        if areaChildren.contains(where: { role($0, "AXOutline") || role($0, "AXTextArea") }) { continue }
        for child in areaChildren where role(child, "AXGroup") || role(child, "AXList") || role(child, "AXTable") {
            let recent = recentRows(in: child)
            if !recent.isEmpty {
                groups.append(recent)
            }
        }
    }
    return groups
}

private func isWaitingIndicator(_ element: AXUIElement) -> Bool {
    for attr in ["AXValue", "AXTitle", "AXDescription"] {
        let value = normalizeApostrophes(text(element, attr)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { continue }
        let lowered = value.lowercased()
        if waitingLabels.contains(where: { lowered == $0.lowercased() || lowered.hasPrefix($0.lowercased()) }) {
            return true
        }
    }
    return false
}

private func collectCardTexts(in container: AXUIElement, maxDepth: Int = 5) -> [String] {
    var result: [String] = []
    var seen: Set<String> = []
    for node in nativeNodes(container, depth: maxDepth, maxCount: 90) {
        let nodeRole = text(node, "AXRole")
        let candidates: [String]
        switch nodeRole {
        case "AXStaticText":
            candidates = [text(node, "AXValue"), text(node, "AXTitle")]
        case "AXHeading":
            candidates = [text(node, "AXTitle"), text(node, "AXDescription"), text(node, "AXValue")]
        case "AXTextArea":
            let value = text(node, "AXValue")
            candidates = value.count <= 240 ? [value] : []
        default:
            continue
        }
        for raw in candidates {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.count <= 240, seen.insert(trimmed).inserted else { continue }
            result.append(trimmed)
        }
    }
    return result
}

/// Normalizes dynamic counters/timers out of fingerprint strings so live SwiftUI timers do not churn CardKey.
func stableFingerprint(for texts: [String], buttonLabel: String) -> Int {
    var hasher = Hasher()
    hasher.combine(normalizeApostrophes(buttonLabel).lowercased())
    for item in texts.prefix(12) {
        let normalized = item.replacingOccurrences(of: #"\b\d+\s*(s|ms|sec|秒)\b"#, with: "<t>", options: .regularExpression)
        hasher.combine(normalized)
    }
    return hasher.finalize()
}

private func isBackupFailure(headings: [String], body: [String], links: [String]) -> Bool {
    let allText = headings + body
    let matchedHeading = allText.contains { text in
        let normalized = normalizeApostrophes(text).lowercased()
        return normalized.contains("backup can't be completed")
            || normalized.contains("backup failed")
            || normalized.contains("无法完成备份")
            || normalized.contains("备份无法完成")
            || normalized.contains("备份失败")
    }
    let matchedDetail = body.contains { text in
        let normalized = normalizeApostrophes(text).lowercased()
        return normalized.contains("continue without a backup")
            || normalized.contains("无备份")
            || normalized.contains("不备份继续")
            || normalized.contains("继续执行")
    } || links.contains { $0.contains("cu_backup_fail") }
    return matchedHeading && matchedDetail
}

private func backupFailureDetails(in container: AXUIElement, pid: pid_t) -> [String]? {
    let nodes = nativeNodes(container, depth: 5, maxCount: 80)
    guard nodes.contains(where: { choice($0, ["停止", "Stop", "取消", "Cancel"], pid: pid) != nil }) else {
        return nil
    }
    let headings = nodes.filter { role($0, "AXHeading") }.flatMap { heading in
        ["AXTitle", "AXDescription", "AXValue"].map { text(heading, $0) }
    }
    let body = nodes.filter { role($0, "AXStaticText") || role($0, "AXTextArea") }.map { text($0, "AXValue") }
    let links = nodes.filter { role($0, "AXLink") }.map {
        (get($0, "AXURL") as? URL)?.absoluteString ?? text($0, "AXURL")
    }
    if isBackupFailure(headings: headings, body: body, links: links) {
        return (headings + body).filter { !$0.isEmpty }
    }
    return nil
}

/// Walks up from a matched candidate button to find the enclosing confirmation card container.
/// Stops before crossing row, scroll-area, split-group, or window boundaries.
private func locateCardContainer(
    for button: AXUIElement,
    pid: pid_t,
    boundary: AXUIElement
) -> (container: AXUIElement, buttons: [AXUIElement], waiting: Bool, knownCard: Bool)? {
    var current = parent(of: button)
    var bestFallback: (AXUIElement, [AXUIElement], Bool, Bool)?

    for _ in 0..<5 {
        guard let container = current, belongsTo(container, pid) else { break }
        let containerRole = text(container, "AXRole")
        if excludedContainerRoles.contains(containerRole)
            || containerRole == "AXWindow"
            || containerRole == "AXSplitGroup"
            || containerRole == "AXScrollArea"
            || containerRole == "AXOutline" {
            break
        }

        let nodes = nativeNodes(container, depth: 6, maxCount: 90)
        let clickable = nodes.filter { isPressableControl($0) && belongsTo($0, pid) }
        let hasNegative = clickable.contains { buttonChoice($0, negativeChoices, pid: pid) != nil }
        let hasWaiting = nodes.contains(where: isWaitingIndicator)
        let knownCard = isKnownConfirmationCard(container)
            || nodes.contains(where: isKnownConfirmationCard)
            || isKnownConfirmationActionButton(button)

        if hasNegative || hasWaiting || knownCard {
            // If this container only holds the button bar (no static text/heading yet), peek up to two
            // ancestor groups (without crossing the region boundary) to capture the card's title/prompt.
            var resolvedContainer = container
            var resolvedButtons = clickable
            var resolvedWaiting = hasWaiting
            var resolvedTexts = collectCardTexts(in: resolvedContainer, maxDepth: 4)
            var peekSteps = 0
            while resolvedTexts.isEmpty,
                  peekSteps < 2,
                  !CFEqual(resolvedContainer, boundary),
                  let outer = parent(of: resolvedContainer),
                  !CFEqual(outer, boundary),
                  belongsTo(outer, pid),
                  role(outer, "AXGroup") || role(outer, "AXCell") {
                let outerNodes = nativeNodes(outer, depth: 6, maxCount: 110)
                let outerClickable = outerNodes.filter { isPressableControl($0) && belongsTo($0, pid) }
                guard outerClickable.count <= 10 else { break }
                resolvedContainer = outer
                resolvedButtons = outerClickable
                resolvedWaiting = resolvedWaiting || outerNodes.contains(where: isWaitingIndicator)
                resolvedTexts = collectCardTexts(in: outer, maxDepth: 5)
                peekSteps += 1
            }
            return (resolvedContainer, resolvedButtons, resolvedWaiting, knownCard)
        }

        if bestFallback == nil {
            bestFallback = (container, clickable, hasWaiting, knownCard)
        }
        if CFEqual(container, boundary) || containerRole == "AXRow" || containerRole == "AXCell" {
            break
        }
        current = parent(of: container)
    }

    return bestFallback
}

/// Scans a bounded container (either a chat `AXRow` or a non-scroll-area region of the chat pane such as
/// the bottom-pinned confirmation area in `OmnichatView`) for actionable approval cards.
private func extractCards(
    in container: AXUIElement,
    rowIndex: Int,
    conversation: ConversationKey,
    window: AXUIElement,
    pid: pid_t,
    skipScrollAreas: Bool,
    maxDepth: Int
) -> [Card] {
    var candidateButtons: [AXUIElement] = []
    var regionWaiting = false
    let allPositive = allowedChoices + contextualContinueChoices

    func visit(_ element: AXUIElement, depth: Int) {
        let elementRole = text(element, "AXRole")
        if excludedContainerRoles.contains(elementRole) { return }
        if skipScrollAreas && elementRole == "AXScrollArea" { return }
        if elementRole == "AXOutline" { return }

        if isPressableControl(element) {
            if buttonChoice(element, allPositive, pid: pid) != nil {
                candidateButtons.append(element)
            }
        } else if elementRole == "AXStaticText" || elementRole == "AXHeading" {
            if isWaitingIndicator(element) {
                regionWaiting = true
            }
        }

        guard depth > 0 else { return }
        for child in children(element) {
            visit(child, depth: depth - 1)
        }
    }

    visit(container, depth: maxDepth)
    guard !candidateButtons.isEmpty else { return [] }

    var seenContainers: [AXUIElement] = []
    var result: [Card] = []

    for node in candidateButtons {
        guard let located = locateCardContainer(for: node, pid: pid, boundary: container) else { continue }
        guard !seenContainers.contains(where: { CFEqual($0, located.container) }) else { continue }

        let cardTexts = collectCardTexts(in: located.container, maxDepth: 5)
        if isBlockedPrompt(cardTexts) {
            seenContainers.append(located.container)
            continue
        }

        let hasNegative = located.buttons.contains { buttonChoice($0, negativeChoices, pid: pid) != nil }
        let isWaiting = located.waiting || regionWaiting

        var selected: (button: AXUIElement, label: String, action: String, texts: [String])?

        // 1. Standard allow buttons ("允许" / "Allow" / "允许一次" / "Allow once" / "在此对话中允许" / "Allow for this chat")
        if hasNegative || isWaiting || located.knownCard {
            let allowCandidates = located.buttons.compactMap { btn in
                buttonChoice(btn, allowedChoices, pid: pid).map { (btn, $0) }
            }
            if let (button, label) = allowedChoices.lazy.compactMap({ preferred in
                allowCandidates.first { $0.1 == preferred }
            }).first {
                selected = (button, label, approvalAction(cardTexts), cardTexts)
            }
        }

        // 2. Backup failure prompt ("继续" / "Continue" with backup failure heading/detail)
        if selected == nil,
           let label = buttonChoice(node, backupContinueChoices, pid: pid),
           let details = backupFailureDetails(in: located.container, pid: pid) {
            selected = (node, label, tr("Backup Failed · Continue Without Backup", "备份失败 · 无备份继续"), details)
        }

        // 3. Inline confirmation / consent cards using "继续"/"Continue" or "确认"/"Confirm"
        //    Requires explicit negative button (Cancel/Deny/Don't allow/No thanks) + non-blocked card context.
        if selected == nil, hasNegative, (isWaiting || located.knownCard || !cardTexts.isEmpty) {
            let contextualCandidates = located.buttons.compactMap { btn in
                buttonChoice(btn, contextualContinueChoices, pid: pid).map { (btn, $0) }
            }
            if let (button, label) = contextualContinueChoices.lazy.compactMap({ preferred in
                contextualCandidates.first { $0.1 == preferred }
            }).first {
                // Only auto-confirm contextual Continue/Confirm cards when they are genuinely tool/consent/action prompts
                // (or explicitly tagged as a confirmation card / waiting for input).
                let action = approvalAction(cardTexts)
                if located.knownCard || isWaiting || action != defaultApprovalActionLabel() {
                    selected = (button, label, action, cardTexts)
                }
            }
        }

        guard let chosen = selected else { continue }
        seenContainers.append(located.container)
        let fp = stableFingerprint(for: chosen.texts, buttonLabel: chosen.label)
        let key = CardKey(
            conversation: conversation,
            row: rowIndex,
            slot: seenContainers.count - 1,
            fingerprint: fp
        )
        result.append(Card(key: key, label: chosen.label, action: chosen.action, window: window, button: chosen.button))
    }

    return result
}

private func sidebarOutlines(in panes: [AXUIElement]) -> [AXUIElement] {
    panes.flatMap { nativeNodes($0, depth: 3, maxCount: 40).filter { role($0, "AXOutline") } }
}

private func sidebarConversationID(_ element: AXUIElement) -> String? {
    let id = text(element, "AXIdentifier")
    return id.hasPrefix("sidebar.conversation.") ? id : nil
}

private func selectedConversationID(in panes: [AXUIElement]) -> String? {
    let ids = sidebarOutlines(in: panes)
        .flatMap { children($0, "AXSelectedRows") }
        .flatMap { nativeNodes($0, depth: 5, maxCount: 25) }
        .compactMap(sidebarConversationID)
    return ids.count == 1 ? ids[0] : nil
}

func inspectConversation(in window: AXUIElement, pid: pid_t) -> ConversationSnapshot? {
    guard role(window, "AXWindow"), belongsTo(window, pid),
          children(window, "AXSheets").isEmpty else { return nil }

    let split = nativeNodes(window, depth: 5, maxCount: 40).first { role($0, "AXSplitGroup") }
    let allPanes: [AXUIElement]
    if let split {
        allPanes = children(split).filter { role($0, "AXGroup") }
    } else {
        // Support single-pane / detached / floating Gemini windows without an AXSplitGroup.
        allPanes = children(window).filter { role($0, "AXGroup") }
    }

    let sidebarPanes = allPanes.filter(containsSidebarOutline)
    let contentPanes = allPanes.filter { !containsSidebarOutline($0) }
    guard !contentPanes.isEmpty else { return nil }

    let conversation = ConversationKey(
        window: CFHash(window),
        conversation: text(window, "AXTitle"),
        sidebarID: selectedConversationID(in: sidebarPanes)
    )

    let responding = contentPanes.contains { pane in
        nativeNodes(pane, depth: 4, maxCount: 60).contains { choice($0, respondingLabels, pid: pid) != nil }
    }

    var pending: [Card] = []

    for (paneIndex, pane) in contentPanes.enumerated() {
        // 1. Bottom-pinned / floating confirmation cards directly in the chat pane (outside the history AXScrollArea).
        //    Gemini 1.156+ renders OmnichatView bottom-pinned confirmation cards here!
        let pinnedCards = extractCards(
            in: pane,
            rowIndex: -(paneIndex + 1),
            conversation: conversation,
            window: window,
            pid: pid,
            skipScrollAreas: true,
            maxDepth: 12
        )
        pending.append(contentsOf: pinnedCards)

        // 2. Inline confirmation cards inside recent chat history rows (supports multiple scroll areas / panes).
        for rowGroup in chatRowGroups(in: pane) {
            for (index, row) in rowGroup.suffix(12) {
                let rowCards = extractCards(
                    in: row,
                    rowIndex: index,
                    conversation: conversation,
                    window: window,
                    pid: pid,
                    skipScrollAreas: false,
                    maxDepth: 14
                )
                pending.append(contentsOf: rowCards)
            }
        }
    }

    return ConversationSnapshot(key: conversation, responding: responding, cards: pending)
}

func inspectConversations(in app: AXUIElement, pid: pid_t) -> [ConversationSnapshot] {
    children(app, "AXWindows").compactMap { inspectConversation(in: $0, pid: pid) }
}

func readyCard(in snapshots: [ConversationSnapshot], history: ApprovalHistory, now: TimeInterval) -> Card? {
    var next: (card: Card, priority: (retry: Int, lastAttempt: TimeInterval))?
    for snapshot in snapshots {
        let ready = snapshot.cards.lazy.filter {
            history.canAttempt($0.key, responding: snapshot.responding, now: now)
        }
        guard let card = ready.first(where: { !history.hasAttempted($0.key) }) ?? ready.first else { continue }
        let priority = (history.hasAttempted(card.key) ? 1 : 0, history.lastAttempt(for: snapshot.key))
        if let next, next.priority <= priority { continue }
        next = (card, priority)
    }
    return next?.card
}

/// Fast, SwiftUI-resilient verification right before clicking.
/// Avoids failing when SwiftUI reallocates proxy AXUIElement handles or updates dynamic timers.
func recheck(_ candidate: Card, pid: pid_t, history: ApprovalHistory) -> Card? {
    guard belongsTo(candidate.window, pid),
          children(candidate.window, "AXSheets").isEmpty,
          belongsTo(candidate.button, pid),
          (get(candidate.button, "AXEnabled") as? Bool) == true,
          buttonChoice(candidate.button, allowedChoices + contextualContinueChoices, pid: pid) == candidate.label,
          history.canAttempt(candidate.key, responding: false, now: ProcessInfo.processInfo.systemUptime)
    else { return nil }
    return candidate
}

func say(_ message: String) {
    print(message)
    fflush(stdout)
}

func acquireApprovalLock() -> Int32? {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("gemini-instance-launcher.auto-allow.lock").path
    let descriptor = open(path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, S_IRUSR | S_IWUSR)
    guard descriptor >= 0 else { return nil }
    guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
        close(descriptor)
        return nil
    }
    return descriptor
}

// MARK: - Self Tests

func testApprovalHistory() {
    let activeBusy = ApprovalInputState(interactionIdleFor: 1.5, mouseDown: false)
    let activeQuiet = ApprovalInputState(interactionIdleFor: 2.0, mouseDown: false)
    let holding = ApprovalInputState(interactionIdleFor: 60, mouseDown: true)
    precondition(!ApprovalInputState.interactionEvents.contains(.mouseMoved))
    precondition(!activeBusy.allowsApproval(targetIsActive: true))
    precondition(activeBusy.allowsApproval(targetIsActive: false))
    precondition(activeQuiet.allowsApproval(targetIsActive: true))
    precondition(!holding.allowsApproval(targetIsActive: false))
    precondition(!holding.allowsApproval(targetIsActive: true))

    // Label normalization & shortcut stripping
    precondition(buttonLabel("允许，键盘快捷键为 Command Return") == "允许")
    precondition(buttonLabel("Allow, keyboard shortcut Command Return") == "Allow")
    precondition(buttonLabel("允许 (⌘↩)") == "允许")
    precondition(buttonLabel("Allow (⌘Return)") == "Allow")
    precondition(buttonLabel(" 允许一次 ") == "允许一次")
    precondition(matchChoiceLabel("Don’t Allow", against: negativeChoices) == "Don't allow")
    precondition(matchChoiceLabel("DON'T ALLOW", against: negativeChoices) == "Don't allow")
    precondition(matchChoiceLabel("在此对话中允许", against: allowedChoices) == "在此对话中允许")
    precondition(matchChoiceLabel("始终允许", against: allowedChoices) == nil)
    precondition(matchChoiceLabel("Always allow", against: allowedChoices) == nil)

    // Blocked prompt safety
    precondition(isBlockedPrompt(["Delete this schedule?", "This action cannot be undone."]))
    precondition(isBlockedPrompt(["要删除此定时任务吗？"]))
    precondition(isBlockedPrompt(["Sign in to Google to continue"]))
    precondition(isBlockedPrompt(["Gemini wants to click \"Pay\" on shop.example. This may submit a form or buy something."]))
    precondition(!isBlockedPrompt(["Allow Gemini to run List Windows on your machine?", "Run Command"]))

    // Backup failure detection
    precondition(isBackupFailure(headings: ["Backup can’t be completed"], body: ["You can continue without a backup."], links: []))
    precondition(isBackupFailure(headings: ["无法完成备份"], body: [], links: ["https://support.google.com/gemini?p=cu_backup_fail"]))
    precondition(!isBackupFailure(headings: ["Download complete"], body: ["Continue"], links: []))
    precondition(!isBackupFailure(headings: ["Backup can’t be completed"], body: [], links: []))

    // Privacy-safe action classification (respects current UI language)
    precondition(approvalAction(["Allow Gemini to run List Windows on your machine?", "Details",
                                 #"{"token":"redacted"}"#]) == tr("Tool · List Windows", "工具 · List Windows"))
    precondition(approvalAction(["Run Command", "curl -H TOKEN=redacted"]) == tr("Run Command", "运行命令"))
    precondition(approvalAction(["Allow access to /path/to/workspace?"]) == tr("Access Files or Folders", "访问文件或文件夹"))
    precondition(approvalAction(["Allow Gemini to add and start this local MCP server on your Mac?"]) == tr("Start Local MCP Server", "启动本地 MCP 服务器"))
    precondition(approvalAction(["unrecognized text with private data"]) == tr("Gemini Confirmation", "Gemini 确认"))

    // Fingerprint stability with dynamic timer text
    let fp1 = stableFingerprint(for: ["Run Command", "Running 4s"], buttonLabel: "Allow")
    let fp2 = stableFingerprint(for: ["Run Command", "Running 18s"], buttonLabel: "Allow")
    precondition(fp1 == fp2)

    // Retry scheduling (including actionable cards while streaming)
    let chat = ConversationKey(window: 1, conversation: "Workspace")
    let other = ConversationKey(window: 1, conversation: "Other task")
    let card = CardKey(conversation: chat, row: 156, slot: 0, fingerprint: 4)
    let unrelated = CardKey(conversation: other, row: 156, slot: 0, fingerprint: 4)
    var history = ApprovalHistory()
    precondition(history.canAttempt(card, responding: false, now: 0))
    precondition(history.canAttempt(card, responding: true, now: 0))
    history.record(card, accepted: true, now: 0)
    history.record(unrelated, accepted: true, now: 0)
    precondition(!history.canAttempt(card, responding: false, now: 3))
    precondition(history.canAttempt(card, responding: false, now: 4))
    // Retries still fire after backoff even if the conversation is streaming.
    precondition(history.canAttempt(card, responding: true, now: 4))
    // Observing the card disappear clears its retry state immediately.
    history.observe(chat, responding: false, visible: [])
    precondition(!history.hasAttempted(card) && history.hasAttempted(unrelated))
    precondition(history.canAttempt(card, responding: false, now: 1))

    // Failed click backoff is shorter on stage 1
    history.record(card, accepted: false, now: 10)
    precondition(!history.canAttempt(card, responding: false, now: 12))
    precondition(history.canAttempt(card, responding: false, now: 12.5))

    testConversationOrder()
}

private func testConversationOrder() {
    let chats = [
        ConversationKey(window: 1, conversation: "Same title", sidebarID: "sidebar.conversation.first"),
        ConversationKey(window: 1, conversation: "Same title", sidebarID: "sidebar.conversation.second"),
        ConversationKey(window: 2, conversation: "Same title", sidebarID: "sidebar.conversation.first"),
    ]
    precondition(Set(chats).count == 3)
    let placeholder = AXUIElementCreateApplication(getpid())
    let snapshots = chats.map { chat in
        let key = CardKey(conversation: chat, row: 23, slot: 0, fingerprint: 10)
        return ConversationSnapshot(key: chat, responding: false,
            cards: [Card(key: key, label: "Allow", action: "test", window: placeholder, button: placeholder)])
    }
    var history = ApprovalHistory()
    for (index, chat) in chats.enumerated() {
        let now = TimeInterval(index * 10)
        let candidate = readyCard(in: snapshots, history: history, now: now)
        precondition(candidate?.key.conversation == chat)
        history.record(candidate!.key, accepted: true, now: now)
    }
    precondition(readyCard(in: snapshots, history: history, now: 30)?.key.conversation == chats[0])

    let stale = snapshots[2].cards[0]
    let newKey = CardKey(conversation: stale.key.conversation, row: 24, slot: 0, fingerprint: 11)
    let fresh = Card(key: newKey, label: "Allow", action: "test", window: placeholder, button: placeholder)
    let sameChat = ConversationSnapshot(key: chats[2], responding: false, cards: [stale, fresh])
    precondition(readyCard(in: Array(snapshots.dropLast()) + [sameChat], history: history, now: 30)?.key == newKey)
}

#if GEMINI_LAUNCHER
runLauncher()
#else
let cliArgs = Array(CommandLine.arguments.dropFirst())
if cliArgs == ["--self-test"] {
    testApprovalHistory()
    say("AutoAllowEngine tests passed.")
    exit(0)
}
say("Build this file with -D GEMINI_LAUNCHER alongside Launcher.swift, CloneManager.swift, and ApprovalAudit.swift.")
exit(2)
#endif
