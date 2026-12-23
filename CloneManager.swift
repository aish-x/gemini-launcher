// SPDX-License-Identifier: MIT

import AppKit
import Darwin
import Foundation

let geminiID = "com.google.GeminiMacOS"

struct GeminiInstance: Equatable {
    let number: Int
    let id: String
    let url: URL
    let shortVersion: String?
    let buildVersion: String?
    let infoModifiedAt: Date?

    var isOriginal: Bool { number == 0 }
    var name: String { number == 0 ? "Gemini" : "Gemini-\(number)" }

    var displayVersion: String {
        switch (shortVersion, buildVersion) {
        case let (short?, build?) where !short.isEmpty && !build.isEmpty:
            return short == build ? short : "\(short) (\(build))"
        case let (short?, _) where !short.isEmpty:
            return short
        case let (_, build?) where !build.isEmpty:
            return build
        default:
            return tr("Unknown", "未知版本")
        }
    }

    func needsUpgrade(relativeTo original: GeminiInstance) -> Bool {
        guard !isOriginal, original.isOriginal else { return false }
        return shortVersion != original.shortVersion || buildVersion != original.buildVersion
    }

    static func number(for filename: String) -> Int? {
        if filename == "Gemini.app" { return 0 }
        guard filename.hasPrefix("Gemini"), filename.hasSuffix(".app") else { return nil }
        var digits = filename.dropFirst(6).dropLast(4)
        if digits.first == "-" { digits = digits.dropFirst() }
        guard let number = Int(digits), number > 0, String(number) == digits else { return nil }
        return number
    }

    static func inspect(at url: URL) -> GeminiInstance? {
        guard let number = number(for: url.lastPathComponent) else { return nil }
        let id = number == 0 ? geminiID : "\(geminiID).clone\(number)"
        let resolved = url.resolvingSymlinksInPath()
        let infoURL = resolved.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: infoURL),
              let info = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
              info["CFBundleIdentifier"] as? String == id,
              info["CFBundleExecutable"] as? String == "Gemini",
              FileManager.default.isExecutableFile(atPath: resolved.appendingPathComponent("Contents/MacOS/Gemini").path)
        else { return nil }
        let shortVersion = info["CFBundleShortVersionString"] as? String
        let buildVersion = info["CFBundleVersion"] as? String
        let modified = (try? FileManager.default.attributesOfItem(atPath: infoURL.path)[.modificationDate]) as? Date
        return GeminiInstance(
            number: number,
            id: id,
            url: resolved,
            shortVersion: shortVersion,
            buildVersion: buildVersion,
            infoModifiedAt: modified
        )
    }

    static func discover(in roots: [URL] = [
        URL(fileURLWithPath: "/Applications"),
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications"),
    ]) -> [GeminiInstance] {
        var found: [Int: GeminiInstance] = [:]
        for root in roots {
            let urls = (try? FileManager.default.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: nil,
                options: .skipsHiddenFiles
            )) ?? []
            for url in urls.sorted(by: { $0.path < $1.path }) {
                guard let number = number(for: url.lastPathComponent), found[number] == nil else { continue }
                guard let instance = inspect(at: url) else { continue }
                found[number] = instance
            }
        }
        return found.values.sorted { $0.number < $1.number }
    }

    func matches(_ app: NSRunningApplication) -> Bool {
        app.bundleIdentifier == id && app.bundleURL?.resolvingSymlinksInPath() == url && !app.isTerminated
    }

    func runningApplications() -> [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter { matches($0) }
    }

    /// Detects a running process that was launched before its app bundle on disk was replaced.
    func needsRestartForUpdatedBundle() -> Bool {
        guard let modified = infoModifiedAt else { return false }
        for app in runningApplications() {
            guard let startedAt = processStartDate(pid: app.processIdentifier) else { continue }
            if modified.timeIntervalSince(startedAt) > 2.0 {
                return true
            }
        }
        return false
    }
}

private func processStartDate(pid: pid_t) -> Date? {
    var info = proc_bsdinfo()
    let size = MemoryLayout<proc_bsdinfo>.stride
    let result = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(size))
    guard result == size else { return nil }
    let seconds = TimeInterval(info.pbi_start_tvsec) + TimeInterval(info.pbi_start_tvusec) / 1_000_000
    return Date(timeIntervalSince1970: seconds)
}

// MARK: - Clone Lifecycle Management

enum CloneManagerError: LocalizedError {
    case originalMissing
    case invalidCloneNumber(Int)
    case destinationOccupied(String)
    case cannotModifyOriginal
    case invalidTargetBundle(String)
    case instanceStillRunning(String)
    case directoryNotWritable(String)
    case plistWriteFailed
    case codesignFailed(String)

    var errorDescription: String? {
        switch self {
        case .originalMissing:
            return tr(
                "Original Gemini.app was not found. Please install or restore Gemini.app first.",
                "未找到原版 Gemini.app，请先安装或恢复原版 Gemini。"
            )
        case let .invalidCloneNumber(number):
            return tr(
                "Clone number \(number) is invalid. Enter an integer between 2 and 99.",
                "分身编号 \(number) 无效，请输入 2 到 99 之间的整数。"
            )
        case let .destinationOccupied(name):
            return tr(
                "\(name) already exists at the destination. Please choose another number.",
                "目标位置已存在 \(name)，请选择其他编号。"
            )
        case .cannotModifyOriginal:
            return tr(
                "To protect the original app, Gemini.app cannot be upgraded or deleted.",
                "为保护原版应用，不允许升级或删除原版 Gemini.app。"
            )
        case let .invalidTargetBundle(name):
            return tr(
                "Target app \(name) failed safety validation (not a valid clone or is a symlink).",
                "目标应用 \(name) 未通过安全校验（非有效分身或为符号链接）。"
            )
        case let .instanceStillRunning(name):
            return tr(
                "\(name) is still running. Please quit it and try again.",
                "\(name) 仍在运行中，请先退出该实例后再重试。"
            )
        case let .directoryNotWritable(path):
            return tr(
                "Destination directory is not writable: \(path)",
                "目标目录不可写：\(path)"
            )
        case .plistWriteFailed:
            return tr(
                "Failed to write the clone Info.plist configuration.",
                "无法写入分身 Info.plist 配置。"
            )
        case let .codesignFailed(detail):
            return detail.isEmpty
                ? tr("Clone code-signing or verification failed.", "分身重签名或校验失败。")
                : tr("Clone code-signing or verification failed: \(detail)", "分身重签名或校验失败：\(detail)")
        }
    }
}

enum CloneManager {
    private static let lsregisterPath = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

    static func nextAvailableCloneNumber(existing: [GeminiInstance], startingAt: Int = 2) -> Int {
        let used = Set(existing.map(\.number))
        var candidate = max(2, startingAt)
        while used.contains(candidate) && candidate < 99 {
            candidate += 1
        }
        return candidate
    }

    static func preferredInstallDirectory(for original: GeminiInstance) -> URL {
        let originalParent = original.url.deletingLastPathComponent()
        if FileManager.default.isWritableFile(atPath: originalParent.path) {
            return originalParent
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
    }

    static func cloneDataLocations(for bundleID: String, homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> [URL] {
        let library = homeDirectory.appendingPathComponent("Library", isDirectory: true)
        return [
            library.appendingPathComponent("Application Support/\(bundleID)", isDirectory: true),
            library.appendingPathComponent("Caches/\(bundleID)", isDirectory: true),
            library.appendingPathComponent("HTTPStorages/\(bundleID)", isDirectory: true),
            library.appendingPathComponent("WebKit/\(bundleID)", isDirectory: true),
            library.appendingPathComponent("Preferences/\(bundleID).plist", isDirectory: false),
            library.appendingPathComponent("Saved Application State/\(bundleID).savedState", isDirectory: true),
        ]
    }

    static func terminateRunning(_ instance: GeminiInstance, timeout: TimeInterval = 6.0) -> Bool {
        let running = instance.runningApplications()
        guard !running.isEmpty else { return true }
        for app in running {
            _ = app.terminate()
        }
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while ProcessInfo.processInfo.systemUptime < deadline {
            if running.allSatisfy(\.isTerminated) {
                return true
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return running.allSatisfy(\.isTerminated)
    }

    static func createClone(
        number: Int,
        from original: GeminiInstance,
        in directory: URL,
        codesign: Bool = true,
        registerWithSystem: Bool = true
    ) throws -> GeminiInstance {
        guard original.isOriginal else { throw CloneManagerError.originalMissing }
        guard (2...99).contains(number) else { throw CloneManagerError.invalidCloneNumber(number) }
        try ensureWritableDirectory(directory)

        let name = "Gemini-\(number)"
        let bundleID = "\(geminiID).clone\(number)"
        let targetURL = directory.appendingPathComponent("\(name).app", isDirectory: true)
        if FileManager.default.fileExists(atPath: targetURL.path) || isSymbolicLink(targetURL) {
            throw CloneManagerError.destinationOccupied("\(name).app")
        }

        let stage = try makeStageDirectory(in: directory)
        defer { try? FileManager.default.removeItem(at: stage) }

        let stagedApp = stage.appendingPathComponent("\(name).app", isDirectory: true)
        try prepareStagedClone(from: original.url, to: stagedApp, bundleID: bundleID, displayName: name, codesign: codesign)
        try FileManager.default.moveItem(at: stagedApp, to: targetURL)
        if registerWithSystem {
            registerWithLaunchServices(targetURL)
        }

        guard let created = GeminiInstance.inspect(at: targetURL) else {
            throw CloneManagerError.invalidTargetBundle("\(name).app")
        }
        return created
    }

    static func upgradeClone(
        _ clone: GeminiInstance,
        from original: GeminiInstance,
        codesign: Bool = true,
        registerWithSystem: Bool = true
    ) throws -> GeminiInstance {
        guard !clone.isOriginal, clone.number > 0, clone.id == "\(geminiID).clone\(clone.number)" else {
            throw CloneManagerError.cannotModifyOriginal
        }
        guard original.isOriginal else { throw CloneManagerError.originalMissing }
        guard !isSymbolicLink(clone.url),
              let verified = GeminiInstance.inspect(at: clone.url),
              verified.id == clone.id else {
            throw CloneManagerError.invalidTargetBundle(clone.name)
        }
        guard clone.runningApplications().isEmpty else {
            throw CloneManagerError.instanceStillRunning(clone.name)
        }

        let directory = clone.url.deletingLastPathComponent()
        try ensureWritableDirectory(directory)
        let stage = try makeStageDirectory(in: directory)
        defer { try? FileManager.default.removeItem(at: stage) }

        let stagedApp = stage.appendingPathComponent(clone.url.lastPathComponent, isDirectory: true)
        try prepareStagedClone(from: original.url, to: stagedApp, bundleID: clone.id, displayName: clone.name, codesign: codesign)

        let backupApp = stage.appendingPathComponent("previous.app", isDirectory: true)
        try FileManager.default.moveItem(at: clone.url, to: backupApp)
        do {
            try FileManager.default.moveItem(at: stagedApp, to: clone.url)
        } catch {
            try? FileManager.default.moveItem(at: backupApp, to: clone.url)
            throw error
        }

        if registerWithSystem {
            registerWithLaunchServices(clone.url)
        }
        guard let updated = GeminiInstance.inspect(at: clone.url) else {
            throw CloneManagerError.invalidTargetBundle(clone.name)
        }
        return updated
    }

    static func deleteClone(
        _ clone: GeminiInstance,
        removeLocalData: Bool,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        moveToTrash: Bool = true
    ) throws {
        guard !clone.isOriginal,
              clone.number > 0,
              clone.id == "\(geminiID).clone\(clone.number)" else {
            throw CloneManagerError.cannotModifyOriginal
        }
        guard !isSymbolicLink(clone.url),
              GeminiInstance.number(for: clone.url.lastPathComponent) == clone.number,
              let verified = GeminiInstance.inspect(at: clone.url),
              verified.id == clone.id else {
            throw CloneManagerError.invalidTargetBundle(clone.name)
        }
        guard clone.runningApplications().isEmpty else {
            throw CloneManagerError.instanceStillRunning(clone.name)
        }

        let files = FileManager.default
        if moveToTrash {
            var trashedURL: NSURL?
            try files.trashItem(at: clone.url, resultingItemURL: &trashedURL)
        } else {
            try files.removeItem(at: clone.url)
        }

        if removeLocalData {
            for item in cloneDataLocations(for: clone.id, homeDirectory: homeDirectory) {
                guard files.fileExists(atPath: item.path), !isSymbolicLink(item) else { continue }
                try? files.removeItem(at: item)
            }
        }
    }

    // MARK: - Helpers

    private static func isSymbolicLink(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) ?? false
    }

    private static func ensureWritableDirectory(_ directory: URL) throws {
        let files = FileManager.default
        if !files.fileExists(atPath: directory.path) {
            try files.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        guard files.isWritableFile(atPath: directory.path) else {
            throw CloneManagerError.directoryNotWritable(directory.path)
        }
    }

    private static func makeStageDirectory(in directory: URL) throws -> URL {
        let stage = directory.appendingPathComponent(".gemini-clone-stage.\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        return stage
    }

    private static func prepareStagedClone(
        from originalURL: URL,
        to stagedApp: URL,
        bundleID: String,
        displayName: String,
        codesign: Bool
    ) throws {
        guard !isSymbolicLink(originalURL) else { throw CloneManagerError.originalMissing }
        try FileManager.default.copyItem(at: originalURL, to: stagedApp)

        let infoURL = stagedApp.appendingPathComponent("Contents/Info.plist")
        let data = try Data(contentsOf: infoURL)
        var format: PropertyListSerialization.PropertyListFormat = .xml
        guard var plist = (try PropertyListSerialization.propertyList(from: data, options: [], format: &format)) as? [String: Any] else {
            throw CloneManagerError.plistWriteFailed
        }
        plist["CFBundleIdentifier"] = bundleID
        plist["CFBundleName"] = displayName
        plist["CFBundleDisplayName"] = displayName

        let updated = try PropertyListSerialization.data(fromPropertyList: plist, format: format, options: 0)
        try updated.write(to: infoURL, options: .atomic)

        // Best-effort clear quarantine attribute on copied bundle.
        _ = runTool("/usr/bin/xattr", arguments: ["-dr", "com.apple.quarantine", stagedApp.path])

        if codesign {
            let sign = runTool("/usr/bin/codesign", arguments: ["--force", "--deep", "--sign", "-", stagedApp.path])
            guard sign.status == 0 else {
                throw CloneManagerError.codesignFailed(sign.stderr)
            }
            let verify = runTool("/usr/bin/codesign", arguments: ["--verify", "--deep", "--strict", stagedApp.path])
            guard verify.status == 0 else {
                throw CloneManagerError.codesignFailed(verify.stderr)
            }
        }
    }

    private static func registerWithLaunchServices(_ bundleURL: URL) {
        guard FileManager.default.isExecutableFile(atPath: lsregisterPath) else { return }
        _ = runTool(lsregisterPath, arguments: ["-f", bundleURL.path])
    }

    private static func runTool(_ path: String, arguments: [String]) -> (status: Int32, stderr: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let errPipe = Pipe()
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errPipe
        do {
            try process.run()
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let errText = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return (process.terminationStatus, errText)
        } catch {
            return (-1, error.localizedDescription)
        }
    }
}

// MARK: - Self Tests

func testCloneManager() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("clone-test-\(UUID().uuidString)", isDirectory: true)
    let appsDir = root.appendingPathComponent("Applications", isDirectory: true)
    let fakeHome = root.appendingPathComponent("Home", isDirectory: true)
    try FileManager.default.createDirectory(at: appsDir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: fakeHome, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    func writeBundle(name: String, bundleID: String, shortVersion: String, buildVersion: String) throws -> URL {
        let appURL = appsDir.appendingPathComponent("\(name).app", isDirectory: true)
        let contents = appURL.appendingPathComponent("Contents", isDirectory: true)
        let macOS = contents.appendingPathComponent("MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        let info: [String: Any] = [
            "CFBundleIdentifier": bundleID,
            "CFBundleExecutable": "Gemini",
            "CFBundleName": name,
            "CFBundleDisplayName": name,
            "CFBundleShortVersionString": shortVersion,
            "CFBundleVersion": buildVersion,
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try data.write(to: contents.appendingPathComponent("Info.plist"))
        let execURL = macOS.appendingPathComponent("Gemini")
        try Data("#!/bin/sh\n".utf8).write(to: execURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: execURL.path)
        return appURL
    }

    _ = try writeBundle(name: "Gemini", bundleID: geminiID, shortVersion: "1.100.0", buildVersion: "100")
    let initial = GeminiInstance.discover(in: [appsDir])
    precondition(initial.count == 1)
    let originalV1 = initial[0]
    precondition(originalV1.isOriginal && originalV1.displayVersion == "1.100.0 (100)")
    precondition(CloneManager.nextAvailableCloneNumber(existing: initial) == 2)

    // Create clone 2
    let clone2 = try CloneManager.createClone(number: 2, from: originalV1, in: appsDir, codesign: false, registerWithSystem: false)
    precondition(clone2.number == 2 && clone2.id == "\(geminiID).clone2")
    precondition(!clone2.needsUpgrade(relativeTo: originalV1))
    precondition(CloneManager.nextAvailableCloneNumber(existing: [originalV1, clone2]) == 3)

    // Duplicate clone creation must fail
    var duplicateFailed = false
    do {
        _ = try CloneManager.createClone(number: 2, from: originalV1, in: appsDir, codesign: false, registerWithSystem: false)
    } catch {
        duplicateFailed = true
    }
    precondition(duplicateFailed)

    // Simulate manual upgrade of original Gemini.app to 1.200.0
    _ = try writeBundle(name: "Gemini", bundleID: geminiID, shortVersion: "1.200.0", buildVersion: "200")
    let originalV2 = GeminiInstance.discover(in: [appsDir]).first(where: \.isOriginal)!
    precondition(clone2.needsUpgrade(relativeTo: originalV2))

    // Upgrade clone 2 to match originalV2
    let upgraded = try CloneManager.upgradeClone(clone2, from: originalV2, codesign: false, registerWithSystem: false)
    precondition(upgraded.shortVersion == "1.200.0" && upgraded.buildVersion == "200")
    precondition(upgraded.id == "\(geminiID).clone2" && upgraded.name == "Gemini-2")
    precondition(!upgraded.needsUpgrade(relativeTo: originalV2))

    // Safety: cannot upgrade or delete original
    var blockedOriginalDelete = false
    do {
        try CloneManager.deleteClone(originalV2, removeLocalData: true, homeDirectory: fakeHome, moveToTrash: false)
    } catch {
        blockedOriginalDelete = true
    }
    precondition(blockedOriginalDelete)

    // Prepare fake local data for original & clone2; verify only clone2 data is removed on delete
    let origData = fakeHome.appendingPathComponent("Library/Application Support/\(geminiID)", isDirectory: true)
    let clone2Data = fakeHome.appendingPathComponent("Library/Application Support/\(geminiID).clone2", isDirectory: true)
    let clone2Prefs = fakeHome.appendingPathComponent("Library/Preferences/\(geminiID).clone2.plist")
    try FileManager.default.createDirectory(at: origData, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: clone2Data, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: clone2Prefs.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("stub".utf8).write(to: clone2Prefs)

    try CloneManager.deleteClone(upgraded, removeLocalData: true, homeDirectory: fakeHome, moveToTrash: false)
    precondition(!FileManager.default.fileExists(atPath: upgraded.url.path))
    precondition(!FileManager.default.fileExists(atPath: clone2Data.path))
    precondition(!FileManager.default.fileExists(atPath: clone2Prefs.path))
    precondition(FileManager.default.fileExists(atPath: origData.path))
    precondition(GeminiInstance.discover(in: [appsDir]).map(\.number) == [0])
}
