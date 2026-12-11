import AppKit
import Darwin
import Foundation

enum CleaningCandidateKind: String, CaseIterable, Sendable {
    case cache = "应用缓存"
    case log = "应用日志"
    case application = "应用本体"
}

struct CleaningCandidate: Identifiable, Sendable {
    let id = UUID()
    let url: URL
    let name: String
    let detail: String
    let bytes: Int64?
    let requiresReview: Bool
    let kind: CleaningCandidateKind
    fileprivate let scanID: UUID
    fileprivate let application: InstalledApplication
    fileprivate let snapshot: FileSnapshot
    fileprivate let applicationSnapshot: [String: FileStamp]?
}

struct CleaningScan: Sendable {
    let candidates: [CleaningCandidate]
    let messages: [String]
    let components: [URL]
    let preferenceLocations: [URL]

    var requiresVendorUninstall: Bool { !components.isEmpty }

    init(
        candidates: [CleaningCandidate],
        messages: [String],
        components: [URL] = [],
        preferenceLocations: [URL] = []
    ) {
        self.candidates = candidates
        self.messages = messages
        self.components = components
        self.preferenceLocations = preferenceLocations
    }
}

enum CleaningLocationStatus: Equatable, Sendable {
    case present
    case missing
    case unreadable
}

struct CleaningLocationCheck: Identifiable, Sendable {
    let url: URL
    let status: CleaningLocationStatus

    var id: URL { url }
}

struct InstalledApplication: Identifiable, Sendable {
    var id: URL { url }
    let url: URL
    let name: String
    let bundleIdentifier: String?
}

enum CleaningActionStatus: String, Codable, Sendable {
    case pending
    case trashed
    case skipped
    case failed
    case uncertain
}

struct CleaningActionResult: Identifiable, Codable, Sendable {
    let id: UUID
    let originalURL: URL
    let trashURL: URL?
    let date: Date
    let status: CleaningActionStatus
    let message: String

    fileprivate func resolved(
        _ status: CleaningActionStatus,
        _ message: String,
        trashURL: URL? = nil
    ) -> CleaningActionResult {
        CleaningActionResult(
            id: id, originalURL: originalURL, trashURL: trashURL,
            date: date, status: status, message: message
        )
    }
}

struct CleaningRecovery: Sendable {
    let originalOccupied: Bool
    let revealURL: URL?
    let message: String
}

/// Read-only discovery and serialized execution. The injected mover is for isolated tests.
final class CleaningService: @unchecked Sendable {
    private let homeDirectory: URL
    private let applicationDirectories: [URL]
    private let systemComponentDirectories: [URL]
    private let journalDirectory: URL
    private let maxScanItems: Int
    private let moveToTrash: @Sendable (URL) throws -> URL?
    private let runningApplication: @Sendable (String) -> Bool
    private let scopeID = UUID()
    private let actionLock = NSLock()
    private var trashIdentities: [UUID: FileIdentity] = [:]
    private let journalLimit = 1_500
    private let journalEntryLimit = 16_384
    private let applicationTreeLimit = 16_000
    private let fileTypes: Set<String> = ["cache", "tmp", "log", "trace"]

    convenience init() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        self.init(
            homeDirectory: home,
            applicationDirectories: [
                URL(fileURLWithPath: "/Applications", isDirectory: true),
                home.appendingPathComponent("Applications", isDirectory: true)
            ],
            journalDirectory: home.appendingPathComponent(
                "Library/Application Support/MacCleaner/Journal", isDirectory: true
            ),
            systemComponentDirectories: [
                URL(fileURLWithPath: "/Library/LaunchAgents", isDirectory: true),
                URL(fileURLWithPath: "/Library/LaunchDaemons", isDirectory: true),
                URL(fileURLWithPath: "/Library/PrivilegedHelperTools", isDirectory: true)
            ],
            moveToTrash: { url in
                var destination: NSURL?
                try FileManager.default.trashItem(at: url, resultingItemURL: &destination)
                return destination as URL?
            }
        )
    }

    init(
        homeDirectory: URL,
        applicationDirectories: [URL],
        journalDirectory: URL,
        systemComponentDirectories: [URL] = [],
        maxScanItems: Int = 10_000,
        runningApplication: @escaping @Sendable (String) -> Bool = { identifier in
            NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
                .contains { !$0.isTerminated }
        },
        moveToTrash: @escaping @Sendable (URL) throws -> URL?
    ) {
        self.homeDirectory = homeDirectory
        self.applicationDirectories = applicationDirectories
        self.systemComponentDirectories = systemComponentDirectories
        self.journalDirectory = journalDirectory
        self.maxScanItems = max(1, maxScanItems)
        self.runningApplication = runningApplication
        self.moveToTrash = moveToTrash
    }

    func applications() -> [InstalledApplication] {
        applicationInventory().applications
    }

    private func applicationInventory() -> (applications: [InstalledApplication], partial: Bool) {
        var entries: [InstalledApplication] = []
        var visited = 0
        var partial = false
        for directory in applicationDirectories {
            var scanFailure = false
            do {
                guard try checkedPath(directory).target.isDirectory else {
                    partial = true
                    continue
                }
            } catch {
                if !isMissing(error) { partial = true }
                continue
            }
            guard let enumerator = FileManager.default.enumerator(
                at: directory, includingPropertiesForKeys: nil,
                options: [.skipsSubdirectoryDescendants],
                errorHandler: { _, _ in scanFailure = true; return false }
            ) else {
                partial = true
                continue
            }
            while let url = enumerator.nextObject() as? URL {
                if Task.isCancelled || visited >= 1_000 {
                    return (sortedApps(entries), true)
                }
                visited += 1
                guard url.pathExtension.lowercased() == "app" else { continue }
                // An alias is not a second physical installation. Do not follow it outside the inventory roots.
                if (try? fileStamp(url).isSymbolicLink) == true { continue }
                guard let app = autoreleasepool(invoking: { try? installedApplication(at: url) }) else {
                    partial = true
                    continue
                }
                entries.append(app)
            }
            partial = partial || scanFailure
        }
        return (sortedApps(entries), partial)
    }

    private func sortedApps(_ applications: [InstalledApplication]) -> [InstalledApplication] {
        applications.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func scan() -> CleaningScan {
        let inventory = applicationInventory()
        let applicationsByBundle = Dictionary(grouping: inventory.applications) { $0.bundleIdentifier?.lowercased() }
        var state = ScanState(remaining: maxScanItems)
        guard !inventory.partial else {
            state.messages.append("应用清单只完成部分检查，无法确认关联文件的归属。")
            return scanResult(state)
        }
        let services = componentInventory()
        guard services.complete else {
            state.messages.append("常驻组件清单只完成部分检查，无法确认关联文件是否仍在使用。")
            return scanResult(state)
        }
        for application in inventory.applications {
            guard !Task.isCancelled, state.remaining > 0, state.candidates.count < 500 else { break }
            guard let identifier = usableBundleIdentifier(application),
                  applicationsByBundle[identifier.lowercased()]?.count == 1,
                  let helperIdentifiers = try? embeddedLoginIdentifiers(application),
                  let embeddedComponents = try? embeddedComponentPaths(application),
                  embeddedComponents.isEmpty, !applicationIsRunning(identifier, helpers: helperIdentifiers),
                  services.matches(application: application, identifier: identifier, helpers: helperIdentifiers).isEmpty
            else { continue }
            collectAssociatedFiles(for: application, identifier: identifier, into: &state)
        }
        return scanResult(state)
    }

    func scan(application url: URL) -> CleaningScan {
        var state = ScanState(remaining: maxScanItems)
        guard !Task.isCancelled else { return scanResult(state) }
        guard let app = try? installedApplication(at: url),
              let identifier = usableBundleIdentifier(app) else {
            state.messages.append("这个 App 不在可核验的第三方应用范围内。")
            return scanResult(state)
        }

        let inventory = applicationInventory()
        let ownsAssociatedFiles = isUniqueApp(
            app, identifier: identifier, applications: inventory.applications, partial: inventory.partial
        )
        if ownsAssociatedFiles {
            let preference = userLibraryFolder("Preferences").appendingPathComponent(identifier + ".plist")
            if (try? checkedPath(preference).target.isRegular) == true {
                state.preferenceLocations = [preference]
            }
        } else {
            state.messages.append("无法确认只有一个 App 使用该标识，未列入关联数据。")
        }

        let services = componentInventory()
        let loginIdentifiers = try? embeddedLoginIdentifiers(app)
        let embeddedComponents = try? embeddedComponentPaths(app)
        let matchingServices = services.matches(application: app, identifier: identifier, helpers: loginIdentifiers ?? [])
        state.components = Set(matchingServices + (embeddedComponents ?? [])).sorted { $0.path < $1.path }
        guard services.complete, let loginIdentifiers, embeddedComponents != nil else {
            state.messages.append("无法完整检查关联的常驻组件，已暂缓生成可清理项目。")
            return scanResult(state)
        }
        var appIsInactive = true
        if app.url.path == Bundle.main.bundleURL.path {
            state.messages.append("清理器本身请在退出后通过访达卸载。")
            appIsInactive = false
        } else if applicationIsRunning(identifier, helpers: loginIdentifiers) {
            state.messages.append("检测到该 App 正在运行。退出后重新扫描才能移动文件。")
            appIsInactive = false
        }
        if appIsInactive, state.components.isEmpty {
            do {
                let snapshot = try checkedPath(app.url)
                let appFiles = try treeSnapshot(app.url)
                state.candidates.append(CleaningCandidate(
                    url: app.url, name: app.name,
                    detail: "第三方 App 本体。标识为 \(identifier)。",
                    bytes: appFiles.bytes, requiresReview: true, kind: .application,
                    scanID: scopeID, application: app, snapshot: snapshot,
                    applicationSnapshot: appFiles.entries
                ))
            } catch {
                state.messages.append("App 本体未列入清理。\(error.localizedDescription)")
            }
        }
        if ownsAssociatedFiles, appIsInactive, state.components.isEmpty {
            collectAssociatedFiles(for: app, identifier: identifier, into: &state)
        }
        state.messages.append(
            "本次检查涵盖 App 本体、可确认的用户缓存和日志、常见偏好及可识别的常驻组件。共享容器、安装回执及其他可能的组件需另行核对。"
        )
        return scanResult(state)
    }

    func recheckKnownLocations(_ urls: [URL]) -> [CleaningLocationCheck] {
        urls.map { url in
            let status: CleaningLocationStatus
            do {
                _ = try checkedPath(url)
                status = .present
            } catch {
                status = isMissing(error) ? .missing : .unreadable
            }
            return CleaningLocationCheck(url: url, status: status)
        }
    }

    func trash(_ candidates: [CleaningCandidate]) -> [CleaningActionResult] {
        actionLock.lock()
        defer { actionLock.unlock() }
        guard !candidates.isEmpty, !Task.isCancelled else { return [] }
        var results: [CleaningActionResult] = []
        var seen: Set<String> = []
        var journalLock: Int32?
        var journalCount = 0
        defer {
            if let journalLock { close(journalLock) }
        }
        // Move the bundle after associated files so that their ownership can still be rechecked.
        let ordered = candidates.filter { $0.kind != .application } + candidates.filter { $0.kind == .application }
        for candidate in ordered {
            let record = CleaningActionResult(
                id: UUID(), originalURL: candidate.url, trashURL: nil, date: .now,
                status: .pending, message: "已登记操作，等待系统回收结果。"
            )
            guard !Task.isCancelled else {
                results.append(record.resolved(.skipped, "已取消，未移动该项目。"))
                continue
            }
            guard seen.insert(candidate.url.path).inserted else { continue }
            do {
                try revalidate(candidate, checkApplicationContents: false)
            } catch {
                results.append(record.resolved(.skipped, error.localizedDescription))
                continue
            }
            do {
                if journalLock == nil {
                    try prepareJournal()
                    journalLock = try lockJournal()
                    journalCount = try journalPaths().count
                }
                guard journalCount < journalLimit else {
                    throw CleaningFailure("操作记录已达到安全上限，请先检查历史记录。")
                }
                try writeRecord(record)
                journalCount += 1
            } catch {
                results.append(record.resolved(.failed, "无法保存操作记录，已停止本批次。\(error.localizedDescription)"))
                break
            }

            let result: CleaningActionResult
            do {
                try revalidate(candidate)
            } catch {
                result = record.resolved(.skipped, error.localizedDescription)
                guard persistOutcome(result, into: &results) else { break }
                continue
            }
            if Task.isCancelled {
                result = record.resolved(.skipped, "已取消，未移动该项目。")
                guard persistOutcome(result, into: &results) else { break }
                continue
            }
            do {
                let destination = try moveToTrash(candidate.url)
                if let destination, let stamp = try? fileStamp(destination),
                   stamp.identity == candidate.snapshot.target.identity {
                    trashIdentities[record.id] = stamp.identity
                }
                result = record.resolved(.trashed, "已移入废纸篓。", trashURL: destination)
            } catch {
                let originalStillPresent = (try? fileStamp(candidate.url)) == candidate.snapshot.target
                if originalStillPresent {
                    result = record.resolved(.failed, "系统回收失败。\(error.localizedDescription)")
                } else {
                    result = record.resolved(.uncertain, "系统回收返回错误，原位置已变化。请在访达中核对。")
                }
            }
            guard persistOutcome(result, into: &results), result.status != .uncertain else { break }
        }
        return results
    }

    func history() -> [CleaningActionResult] {
        actionLock.lock()
        defer { actionLock.unlock() }
        guard (try? fileStamp(journalDirectory)) != nil else { return [] }
        do {
            try validateJournal()
            return try journalPaths().map { path in
                let stamp = try fileStamp(path)
                guard stamp.isRegular, stamp.size <= journalEntryLimit else {
                    throw CleaningFailure("记录文件格式不安全。")
                }
                let data = try readSmallFile(at: path, matching: stamp, limit: journalEntryLimit)
                let record = try JSONDecoder().decode(CleaningActionResult.self, from: data)
                guard path.deletingPathExtension().lastPathComponent == record.id.uuidString else {
                    throw CleaningFailure("记录与文件名不一致。")
                }
                if record.status == .pending {
                    return record.resolved(.uncertain, "上次操作中断，结果待确认。请在访达中核对原位置和废纸篓。")
                }
                return record
            }.sorted { $0.date > $1.date }
        } catch {
            return [CleaningActionResult(
                id: UUID(), originalURL: journalDirectory, trashURL: nil, date: .now, status: .failed,
                message: "无法读取历史记录。\(error.localizedDescription)"
            )]
        }
    }

    func recovery(for result: CleaningActionResult) -> CleaningRecovery {
        actionLock.lock()
        defer { actionLock.unlock() }
        let originalOccupied = (try? fileStamp(result.originalURL)) != nil
        guard let expectedIdentity = trashIdentities[result.id], let destination = result.trashURL,
              let snapshot = try? checkedPath(destination),
              snapshot.target.identity == expectedIdentity else {
            return CleaningRecovery(
                originalOccupied: originalOccupied, revealURL: nil,
                message: originalOccupied
                    ? "原位置已有项目。请在废纸篓中核对后选其他位置恢复。"
                    : "请在访达废纸篓中核对项目。清倒后无法用此记录恢复。"
            )
        }
        return CleaningRecovery(
            originalOccupied: originalOccupied, revealURL: destination,
            message: originalOccupied
                ? "原位置已有项目。请从访达恢复到其他位置，保留现有文件。"
                : "请在访达中对该项目选择“放回原处”，或拖到指定目录。"
        )
    }

    private func scanResult(_ state: ScanState) -> CleaningScan {
        var messages = state.messages
        if state.remaining == 0 || state.candidates.count >= 500 {
            messages.append("已达到扫描预算，结果仅包含本次已检查的项目。")
        }
        if Task.isCancelled { messages.append("扫描已取消，显示已检查的部分。") }
        return CleaningScan(
            candidates: state.candidates, messages: messages,
            components: state.components, preferenceLocations: state.preferenceLocations
        )
    }

    private func collectAssociatedFiles(
        for app: InstalledApplication, identifier: String, into state: inout ScanState
    ) {
        let cache = userLibraryFolder("Caches").appendingPathComponent(identifier, isDirectory: true)
        let log = userLibraryFolder("Logs").appendingPathComponent(identifier, isDirectory: true)
        collectFiles(in: cache, kind: .cache, for: app, into: &state)
        collectFiles(in: log, kind: .log, for: app, into: &state)
    }

    private func collectFiles(
        in root: URL, kind: CleaningCandidateKind, for app: InstalledApplication, into state: inout ScanState
    ) {
        guard !Task.isCancelled, state.remaining > 0, state.candidates.count < 500,
              let rootSnapshot = try? checkedPath(root), rootSnapshot.target.isDirectory else { return }
        var accessFailed = false
        guard let enumerator = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants],
            errorHandler: { _, _ in accessFailed = true; return true }
        ) else { return }
        while state.remaining > 0, state.candidates.count < 500, !Task.isCancelled,
              let path = enumerator.nextObject() as? URL {
            state.remaining -= 1
            autoreleasepool {
                let stamp = try? fileStamp(path)
                if stamp?.isDirectory == true, stamp?.identity.device != rootSnapshot.target.identity.device {
                    enumerator.skipDescendants()
                    return
                }
                guard let stamp, stamp.isRegular, stamp.links == 1,
                      stamp.size > 0, fileTypes.contains(path.pathExtension.lowercased()),
                      let snapshot = try? checkedPath(path) else { return }
                state.candidates.append(fileCandidate(path, kind: kind, application: app, snapshot: snapshot))
            }
        }
        if accessFailed { state.messages.append("部分目录无法检查。\(root.path)") }
    }

    private func fileCandidate(
        _ url: URL, kind: CleaningCandidateKind, application: InstalledApplication, snapshot: FileSnapshot
    ) -> CleaningCandidate {
        let identifier = application.bundleIdentifier ?? ""
        let detail = "\(application.name) 的专属目录匹配 Bundle ID \(identifier)。"
        return CleaningCandidate(
            url: url, name: url.lastPathComponent, detail: detail,
            bytes: snapshot.target.bytesOnDisk, requiresReview: false,
            kind: kind, scanID: scopeID, application: application,
            snapshot: snapshot, applicationSnapshot: nil
        )
    }

    private func userLibraryFolder(_ name: String) -> URL {
        homeDirectory.appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent(name, isDirectory: true)
    }

    private func installedApplication(at url: URL) throws -> InstalledApplication {
        let parent = url.deletingLastPathComponent().path
        guard url.pathExtension.lowercased() == "app",
              applicationDirectories.contains(where: { parent == $0.path }),
              try checkedPath(url).target.isDirectory else {
            throw CleaningFailure("应用路径不在受支持的位置。")
        }
        return try readAppInfo(at: url)
    }

    private func readAppInfo(at url: URL) throws -> InstalledApplication {
        let infoURL = url.appendingPathComponent("Contents/Info.plist")
        let stamp = try checkedPath(infoURL).target
        guard stamp.isRegular, stamp.size > 0, stamp.size <= 2_097_152 else {
            throw CleaningFailure("应用清单不是受支持的常规小文件。")
        }
        let data = try readSmallFile(at: infoURL, matching: stamp, limit: 2_097_152)
        guard let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              (info["CFBundlePackageType"] as? String) == "APPL" else {
            throw CleaningFailure("无法验证应用包清单。")
        }
        let name = info["CFBundleDisplayName"] as? String ?? info["CFBundleName"] as? String ??
            url.deletingPathExtension().lastPathComponent
        return InstalledApplication(url: url, name: name, bundleIdentifier: info["CFBundleIdentifier"] as? String)
    }

    private func embeddedLoginIdentifiers(_ app: InstalledApplication) throws -> [String] {
        let directory = app.url.appendingPathComponent("Contents/Library/LoginItems", isDirectory: true)
        var identifiers: [String] = []
        for url in try boundedChildren(of: directory, limit: 100) where url.pathExtension.lowercased() == "app" {
            let item = try readAppInfo(at: url)
            guard let identifier = item.bundleIdentifier, !identifier.isEmpty else {
                throw CleaningFailure("无法确认内置登录项的应用标识。")
            }
            identifiers.append(identifier)
        }
        return identifiers
    }

    private func embeddedComponentPaths(_ app: InstalledApplication) throws -> [URL] {
        var matches: [URL] = []
        for (folder, fileExtension) in [("LaunchAgents", "plist"), ("LaunchDaemons", "plist"),
                                        ("SystemExtensions", "systemextension")] {
            let directory = app.url.appendingPathComponent("Contents/Library/" + folder, isDirectory: true)
            matches += try boundedChildren(of: directory, limit: 100)
                .filter { $0.pathExtension.lowercased() == fileExtension }
        }
        return matches
    }

    private func componentInventory() -> ComponentInventory {
        let roots = systemComponentDirectories + [userLibraryFolder("LaunchAgents")]
        var inventory = ComponentInventory()
        do {
            for root in roots {
                let children = try boundedChildren(of: root, limit: 1_000)
                for url in children {
                    if Task.isCancelled { throw CancellationError() }
                    try autoreleasepool {
                        let isManifest = url.pathExtension.lowercased() == "plist"
                        let filename = isManifest ? url.deletingPathExtension().lastPathComponent : url.lastPathComponent
                        var identifiers = [filename.lowercased()]
                        var commands: [String] = []
                        if isManifest {
                            let stamp = try checkedPath(url).target
                            let data = try readSmallFile(at: url, matching: stamp, limit: 131_072)
                            if let plist = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] {
                                let named = [plist["Label"] as? String]
                                    + ((plist["AssociatedBundleIdentifiers"] as? [String]) ?? []).map(Optional.some)
                                identifiers += named.compactMap { $0?.lowercased() }
                                commands = [plist["Program"] as? String, plist["BundleProgram"] as? String,
                                            (plist["ProgramArguments"] as? [String])?.first].compactMap { $0 }
                            }
                        }
                        inventory.records.append(ComponentRecord(url: url, identifiers: identifiers, commands: commands))
                    }
                }
            }
        } catch {
            inventory.complete = false
        }
        return inventory
    }

    private func boundedChildren(of directory: URL, limit: Int) throws -> [URL] {
        do {
            guard try checkedPath(directory).target.isDirectory else {
                throw CleaningFailure("关联组件目录无法核验。")
            }
        } catch {
            if isMissing(error) { return [] }
            throw error
        }
        var failed = false
        guard let enumerator = FileManager.default.enumerator(
            at: directory, includingPropertiesForKeys: nil,
            options: [.skipsSubdirectoryDescendants],
            errorHandler: { _, _ in failed = true; return false }
        ) else { throw CleaningFailure("关联组件目录无法读取。") }
        var children: [URL] = []
        while let url = enumerator.nextObject() as? URL {
            guard !Task.isCancelled else { throw CancellationError() }
            guard children.count < limit else { throw CleaningFailure("关联组件目录超过检查上限。") }
            children.append(url)
        }
        guard !failed else { throw CleaningFailure("关联组件目录无法完整读取。") }
        return children
    }

    private func isUniqueApp(
        _ app: InstalledApplication, identifier: String, applications: [InstalledApplication], partial: Bool
    ) -> Bool {
        guard !partial else { return false }
        let matching = applications.filter { $0.bundleIdentifier?.lowercased() == identifier.lowercased() }
        return matching.count == 1 && matching.first?.url.path == app.url.path
    }

    private func usableBundleIdentifier(_ app: InstalledApplication) -> String? {
        guard let identifier = app.bundleIdentifier, identifier.utf8.count <= 255,
              !identifier.lowercased().hasPrefix("com.apple."),
              Bundle.main.bundleIdentifier != identifier else { return nil }
        let segments = identifier.split(separator: ".", omittingEmptySubsequences: false)
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")
        guard segments.count >= 2, segments.allSatisfy({ !$0.isEmpty && $0.unicodeScalars.allSatisfy(allowed.contains) }) else {
            return nil
        }
        return identifier
    }

    private func applicationIsRunning(_ identifier: String, helpers: [String]) -> Bool {
        runningApplication(identifier) || helpers.contains(where: runningApplication)
    }

    private func revalidate(_ candidate: CleaningCandidate, checkApplicationContents: Bool = true) throws {
        guard candidate.scanID == scopeID else {
            throw CleaningFailure("清单与当前会话不一致。请重新扫描。")
        }
        let app = try installedApplication(at: candidate.application.url)
        guard app.bundleIdentifier == candidate.application.bundleIdentifier,
              let identifier = usableBundleIdentifier(app) else {
            throw CleaningFailure("应用标识已变化。请重新扫描。")
        }
        guard !runningApplication(identifier) else {
            throw CleaningFailure("应用仍在运行。请退出应用并重新扫描。")
        }
        let snapshot = try checkedPath(candidate.url)
        guard snapshot == candidate.snapshot else {
            throw CleaningFailure("文件或父目录自扫描后已变化。请重新扫描。")
        }
        let device = try fileStamp(homeDirectory).identity.device
        guard snapshot.target.identity.device == device else {
            throw CleaningFailure("项目位于不同的卷。")
        }
        if candidate.kind == .application {
            guard candidate.url.path == app.url.path,
                  app.url.path != Bundle.main.bundleURL.path else {
                throw CleaningFailure("当前应用或路径不允许从这里移动。")
            }
            if checkApplicationContents {
                guard try treeSnapshot(candidate.url).entries == candidate.applicationSnapshot else {
                    throw CleaningFailure("App 内的内容已变化。请重新扫描。")
                }
            }
        } else {
            try revalidateAssociatedFile(candidate, identifier: identifier, snapshot: snapshot)
            if checkApplicationContents {
                let inventory = applicationInventory()
                guard isUniqueApp(app, identifier: identifier, applications: inventory.applications, partial: inventory.partial) else {
                    throw CleaningFailure("无法确认使用该标识的 App 只有一个。请重新扫描。")
                }
            }
        }
        if checkApplicationContents {
            let loginIdentifiers = try embeddedLoginIdentifiers(app)
            let embeddedComponents = try embeddedComponentPaths(app)
            let services = componentInventory()
            guard services.complete else {
                throw CleaningFailure("常驻组件清单无法完整核验。")
            }
            guard embeddedComponents.isEmpty,
                  services.matches(application: app, identifier: identifier, helpers: loginIdentifiers).isEmpty else {
                throw CleaningFailure("发现疑似关联的常驻组件，请先使用官方卸载器。")
            }
            guard !applicationIsRunning(identifier, helpers: loginIdentifiers) else {
                throw CleaningFailure("应用或关联登录项仍在运行。请退出后重新扫描。")
            }
            guard try checkedPath(candidate.url) == candidate.snapshot else {
                throw CleaningFailure("项目在执行前发生变化。请重新扫描。")
            }
        }
    }

    private func revalidateAssociatedFile(
        _ candidate: CleaningCandidate, identifier: String, snapshot: FileSnapshot
    ) throws {
        guard snapshot.target.isRegular, snapshot.target.links == 1,
              snapshot.target.owner == getuid() else {
            throw CleaningFailure("仅处理属于当前账户的常规文件。")
        }
        let folder = userLibraryFolder(candidate.kind == .cache ? "Caches" : "Logs")
            .appendingPathComponent(identifier, isDirectory: true)
        let components = candidate.url.pathComponents
        let root = folder.pathComponents
        guard components.count > root.count, Array(components.prefix(root.count)) == root,
              fileTypes.contains(candidate.url.pathExtension.lowercased()) else {
            throw CleaningFailure("缓存或日志不在已验证的专属目录。")
        }
    }

    private func treeSnapshot(_ root: URL) throws -> (entries: [String: FileStamp], bytes: Int64) {
        let rootStamp = try fileStamp(root)
        var failed = false
        guard let enumerator = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: nil, options: [],
            errorHandler: { _, _ in failed = true; return false }
        ) else { throw CleaningFailure("无法枚举 App 目录。") }
        var entries: [String: FileStamp] = [:]
        var bytes: Int64 = 0
        while let path = enumerator.nextObject() as? URL {
            guard !Task.isCancelled else { throw CleaningFailure("扫描已取消。") }
            guard entries.count < applicationTreeLimit else {
                throw CleaningFailure("App 内容超过本版的安全检查上限。")
            }
            try autoreleasepool {
                let stamp = try fileStamp(path)
                if stamp.isSymbolicLink { enumerator.skipDescendants() }
                guard stamp.identity.device == rootStamp.identity.device,
                      stamp.isRegular || stamp.isDirectory || stamp.isSymbolicLink else {
                    throw CleaningFailure("App 内容跨卷或含有不支持的文件类型。")
                }
                let relativePath = String(path.path.dropFirst(root.path.count + 1))
                entries[relativePath] = stamp
                if stamp.isRegular { bytes += stamp.bytesOnDisk }
            }
        }
        guard !failed, try fileStamp(root) == rootStamp else {
            throw CleaningFailure("无法核对 App 的全部文件。")
        }
        return (entries, bytes)
    }

    private func validateJournal() throws {
        let stamp = try checkedPath(journalDirectory).target
        guard stamp.isDirectory, stamp.owner == getuid(), stamp.mode & 0o077 == 0 else {
            throw CleaningFailure("历史记录目录需要是当前账户的私有目录。")
        }
    }

    private func prepareJournal() throws {
        let parent = journalDirectory.deletingLastPathComponent()
        let permissions: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        if (try? fileStamp(parent)) == nil {
            let grandparent = try checkedPath(parent.deletingLastPathComponent()).target
            guard grandparent.isDirectory, grandparent.owner == getuid(), grandparent.mode & 0o022 == 0 else {
                throw CleaningFailure("历史记录的上级目录无法验证。")
            }
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false, attributes: permissions)
        }
        let parentStamp = try checkedPath(parent).target
        guard parentStamp.isDirectory, parentStamp.owner == getuid(), parentStamp.mode & 0o022 == 0 else {
            throw CleaningFailure("历史记录的上级目录无法验证。")
        }
        if (try? fileStamp(journalDirectory)) == nil {
            try FileManager.default.createDirectory(
                at: journalDirectory, withIntermediateDirectories: false, attributes: permissions
            )
        }
        try validateJournal()
    }

    private func lockJournal() throws -> Int32 {
        let lock = journalDirectory.appendingPathComponent(".lock")
        let descriptor = lock.withUnsafeFileSystemRepresentation { path in
            path.map { open($0, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600) } ?? -1
        }
        guard descriptor >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        var status = stat()
        guard fstat(descriptor, &status) == 0, status.st_mode & UInt16(S_IFMT) == UInt16(S_IFREG),
              status.st_uid == getuid(), status.st_nlink == 1, flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            close(descriptor)
            throw CleaningFailure("另一个清理操作正在执行，或历史记录锁不可用。")
        }
        return descriptor
    }

    private func journalPaths() throws -> [URL] {
        var failed = false
        guard let enumerator = FileManager.default.enumerator(
            at: journalDirectory, includingPropertiesForKeys: nil,
            options: [.skipsSubdirectoryDescendants, .skipsHiddenFiles],
            errorHandler: { _, _ in failed = true; return false }
        ) else { throw CleaningFailure("无法列出操作记录。") }
        var paths: [URL] = []
        while let path = enumerator.nextObject() as? URL {
            guard paths.count < journalLimit else { throw CleaningFailure("操作记录超出数量上限。") }
            guard path.pathExtension == "json", UUID(uuidString: path.deletingPathExtension().lastPathComponent) != nil else {
                throw CleaningFailure("操作记录目录含未知条目。")
            }
            paths.append(path)
        }
        guard !failed else { throw CleaningFailure("无法完整读取操作记录目录。") }
        return paths
    }

    private func persistOutcome(_ record: CleaningActionResult, into results: inout [CleaningActionResult]) -> Bool {
        do {
            try writeRecord(record)
            results.append(record)
            return true
        } catch {
            results.append(record.resolved(
                .uncertain, "系统操作可能已执行，但无法保存结果。已停止本批次。", trashURL: record.trashURL
            ))
            return false
        }
    }

    private func writeRecord(_ record: CleaningActionResult) throws {
        try validateJournal()
        let data = try JSONEncoder().encode(record)
        guard data.count <= journalEntryLimit else { throw CleaningFailure("单条记录超出大小上限。") }
        let path = journalDirectory.appendingPathComponent(record.id.uuidString).appendingPathExtension("json")
        try data.write(to: path, options: .atomic)
        try synchronize(path)
        try synchronize(journalDirectory)
    }

    private func synchronize(_ url: URL) throws {
        let file = url.withUnsafeFileSystemRepresentation { path in
            path.map { open($0, O_RDONLY | O_NOFOLLOW | O_CLOEXEC) } ?? -1
        }
        guard file >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        defer { close(file) }
        guard fsync(file) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    }
}

private struct ScanState {
    var remaining: Int
    var candidates: [CleaningCandidate] = []
    var messages: [String] = []
    var components: [URL] = []
    var preferenceLocations: [URL] = []
}

private struct ComponentRecord {
    let url: URL
    let identifiers: [String]
    let commands: [String]
}

private struct ComponentInventory {
    var records: [ComponentRecord] = []
    var complete = true

    func matches(application: InstalledApplication, identifier: String, helpers: [String]) -> [URL] {
        let target = identifier.lowercased()
        let helperNames = Set(helpers.map { $0.lowercased() })
        let bundleComponents = application.url.pathComponents.map { $0.lowercased() }
        return records.filter { record in
            record.identifiers.contains { $0 == target || $0.hasPrefix(target + ".") || helperNames.contains($0) }
                || record.commands.contains { command in
                    guard command.hasPrefix("/") else { return false }
                    let commandComponents = URL(fileURLWithPath: command).pathComponents.map { $0.lowercased() }
                    return !commandComponents.contains("..") && commandComponents.starts(with: bundleComponents)
                }
        }.map(\.url)
    }
}

fileprivate struct FileIdentity: Equatable, Sendable {
    let device: Int32
    let inode: UInt64
    let birthSeconds: Int
    let birthNanoseconds: Int
}

fileprivate struct FileStamp: Equatable, Sendable {
    let identity: FileIdentity
    let mode: UInt16
    let owner: UInt32
    let links: UInt16
    let size: Int64
    let bytesOnDisk: Int64
    let modifiedSeconds: Int
    let modifiedNanoseconds: Int
    let changedSeconds: Int
    let changedNanoseconds: Int

    var type: UInt16 { mode & UInt16(S_IFMT) }
    var isRegular: Bool { type == UInt16(S_IFREG) }
    var isDirectory: Bool { type == UInt16(S_IFDIR) }
    var isSymbolicLink: Bool { type == UInt16(S_IFLNK) }
}

fileprivate struct FileSnapshot: Equatable, Sendable {
    let ancestors: [FileIdentity]
    let target: FileStamp
}

private struct CleaningFailure: LocalizedError {
    let reason: String
    init(_ reason: String) { self.reason = reason }
    var errorDescription: String? { reason }
}

private func isMissing(_ error: Error) -> Bool {
    let error = error as NSError
    return error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT)
}

private func fileStamp(_ url: URL) throws -> FileStamp {
    var metadata = stat()
    let result = url.withUnsafeFileSystemRepresentation { path in
        path.map { lstat($0, &metadata) } ?? -1
    }
    guard result == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    return fileStamp(metadata)
}

private func fileStamp(_ metadata: stat) -> FileStamp {
    FileStamp(
        identity: FileIdentity(
            device: metadata.st_dev, inode: metadata.st_ino,
            birthSeconds: metadata.st_birthtimespec.tv_sec, birthNanoseconds: metadata.st_birthtimespec.tv_nsec
        ),
        mode: metadata.st_mode, owner: metadata.st_uid, links: metadata.st_nlink,
        size: metadata.st_size, bytesOnDisk: metadata.st_blocks * 512,
        modifiedSeconds: metadata.st_mtimespec.tv_sec, modifiedNanoseconds: metadata.st_mtimespec.tv_nsec,
        changedSeconds: metadata.st_ctimespec.tv_sec, changedNanoseconds: metadata.st_ctimespec.tv_nsec
    )
}

private func readSmallFile(at url: URL, matching expected: FileStamp, limit: Int) throws -> Data {
    let descriptor = url.withUnsafeFileSystemRepresentation { path in
        path.map { open($0, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK) } ?? -1
    }
    guard descriptor >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    defer { try? handle.close() }
    var metadata = stat()
    guard expected.isRegular, expected.size <= limit, fstat(descriptor, &metadata) == 0,
          fileStamp(metadata) == expected else {
        throw CleaningFailure("文件在读取前已变化。")
    }
    let contents = try handle.read(upToCount: limit + 1) ?? Data()
    guard contents.count == expected.size, fstat(descriptor, &metadata) == 0, fileStamp(metadata) == expected else {
        throw CleaningFailure("文件在读取时已变化。")
    }
    return contents
}

private func checkedPath(_ url: URL) throws -> FileSnapshot {
    let components = url.pathComponents
    guard url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost",
          components.first == "/", components.count > 1,
          !components.contains("."), !components.contains("..") else {
        throw CleaningFailure("路径不是受支持的本地绝对路径。")
    }
    var path = URL(fileURLWithPath: "/", isDirectory: true)
    var ancestors: [FileIdentity] = []
    for component in components.dropFirst().dropLast() {
        path.appendPathComponent(component, isDirectory: true)
        let stamp = try fileStamp(path)
        guard stamp.isDirectory else { throw CleaningFailure("父路径含符号链接或普通文件。") }
        ancestors.append(stamp.identity)
    }
    let target = try fileStamp(url)
    guard !target.isSymbolicLink else { throw CleaningFailure("所选项目是符号链接。") }
    return FileSnapshot(ancestors: ancestors, target: target)
}
