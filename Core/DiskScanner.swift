import Foundation

enum DiskScanItemKind: Sendable {
    case largeFile
    case cache
    case log

    var title: String {
        switch self {
        case .largeFile: "大文件"
        case .cache: "缓存目录"
        case .log: "日志目录"
        }
    }
}

struct DiskScanOptions: Sendable {
    var minimumLargeFileBytes: UInt64 = 100_000_000
    var maximumItems = 50
    var maximumEntries = 200_000
    var maximumDepth = 48
    var maximumDuration: Duration = .seconds(55)
    var homeDirectory = FileManager.default.homeDirectoryForCurrentUser
}

struct DiskScanItem: Identifiable, Sendable {
    let url: URL
    let logicalBytes: UInt64
    let allocatedBytes: UInt64?
    let kind: DiskScanItemKind
    var isPartial = false

    var id: URL { url }
    var name: String { url.lastPathComponent }
}

struct DiskScanDirectory: Identifiable, Sendable {
    let url: URL
    let estimatedAllocatedBytes: UInt64
    let files: Int
    let isPartial: Bool

    var id: URL { url }
    var name: String { url.lastPathComponent }
}

struct DiskScanSkip: Identifiable, Sendable {
    let id = UUID()
    let url: URL
    let reason: String
}

struct DiskScanProgress: Sendable {
    let visitedEntries: Int
    let files: Int
    let estimatedAllocatedBytes: UInt64
    let currentRoot: URL?
}

struct DiskScanResult: Sendable {
    let directories: [DiskScanDirectory]
    let largeFiles: [DiskScanItem]
    let cleanupFolders: [DiskScanItem]
    let estimatedAllocatedBytes: UInt64
    let files: Int
    let skips: [DiskScanSkip]
    let skippedEntries: Int
    let isPartial: Bool
}

enum DiskScanner {
    private static let rootKeys: Set<URLResourceKey> = [
        .isDirectoryKey, .isSymbolicLinkKey, .isUbiquitousItemKey,
        .volumeIdentifierKey, .volumeIsInternalKey, .volumeIsLocalKey,
    ]

    private static let entryKeys: Set<URLResourceKey> = [
        .isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .isUbiquitousItemKey,
        .volumeIdentifierKey, .fileSizeKey, .totalFileAllocatedSizeKey,
        .fileAllocatedSizeKey, .linkCountKey,
    ]

    static func standardRoots(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [URL] {
        [
            home.appending(path: "Library/Caches", directoryHint: .isDirectory),
            home.appending(path: "Library/Logs", directoryHint: .isDirectory),
        ]
    }

    // Run on a cancellable worker task. The scanner never opens ordinary file contents.
    static func scan(
        roots: [URL],
        options: DiskScanOptions = .init(),
        onProgress: @Sendable (DiskScanProgress) -> Void = { _ in }
    ) throws -> DiskScanResult {
        try Task.checkCancellation()
        let home = localDirectoryURL(options.homeDirectory) ?? FileManager.default.homeDirectoryForCurrentUser
        let excludedRoots = excludedLocations(home: home)
        let homePath = home.path.lowercased()
        let caches = home.appending(path: "Library/Caches").path
        let logs = home.appending(path: "Library/Logs").path
        let clock = ContinuousClock()
        let deadline = clock.now + min(options.maximumDuration, .seconds(300))
        let itemLimit = max(1, min(100, options.maximumItems))
        let entryLimit = max(1, min(1_000_000, options.maximumEntries))
        let depthLimit = max(1, min(64, options.maximumDepth))
        var state = ScanState(itemLimit: itemLimit)

        let rootLimit = 32
        if roots.count > rootLimit {
            state.skip(roots[rootLimit], "超过本次扫描的目录数上限", count: roots.count - rootLimit)
        }
        var candidates: [URL] = []
        for original in roots.prefix(rootLimit) {
            if let root = localDirectoryURL(original) {
                candidates.append(root)
            } else {
                state.skip(original, "只支持可核验的本地绝对路径")
            }
        }
        candidates.sort { $0.path.count < $1.path.count }
        var covered: [String] = []
        var lastProgress = clock.now

        for root in candidates {
            try Task.checkCancellation()
            if covered.contains(where: { contains(root.path, in: $0) }) { continue }
            if state.visited >= entryLimit || clock.now >= deadline {
                state.skip(root, "达到本次扫描预算")
                continue
            }
            let rootPath = root.path
            if let reason = excludedReason(rootPath, excludedRoots: excludedRoots, home: homePath) {
                state.skip(root, reason)
                continue
            }

            let volume: NSObject
            do {
                guard try isTraversableRoot(root) else {
                    state.skip(root, "路径包含符号链接、云端项目或不可访问目录")
                    continue
                }
                let values = try root.resourceValues(forKeys: rootKeys)
                guard values.volumeIsInternal == true, values.volumeIsLocal == true,
                      let rootVolume = values.volumeIdentifier as? NSObject else {
                    state.skip(root, "只扫描可验证的本机内置卷")
                    continue
                }
                volume = rootVolume
            } catch {
                state.skip(root, "无法读取目录或目录未获授权")
                continue
            }

            let rootKind: DiskScanItemKind?
            switch rootPath {
            case caches: rootKind = .cache
            case logs: rootKind = .log
            default: rootKind = nil
            }

            let skippedBefore = state.skippedEntries
            let bytesBefore = state.allocated
            let filesBefore = state.files
            var errorCount = 0
            var errors: [DiskScanSkip] = []
            guard let enumerator = FileManager.default.enumerator(
                at: root,
                includingPropertiesForKeys: Array(entryKeys),
                options: [],
                errorHandler: { url, _ in
                    errorCount += 1
                    if errors.count < itemLimit {
                        errors.append(DiskScanSkip(url: url, reason: "无法枚举此目录"))
                    }
                    return true
                }
            ) else {
                state.skip(root, "无法枚举此目录")
                continue
            }

            var location: CleanupLocation?
            while true {
                try Task.checkCancellation()
                if state.visited >= entryLimit || clock.now >= deadline {
                    state.skip(root, "达到本次扫描的条目数或时间上限")
                    break
                }
                let hasEntry = autoreleasepool {
                    guard let url = enumerator.nextObject() as? URL else { return false }
                    let level = enumerator.level
                    state.visited += 1
                    if level == 1 {
                        if let location { state.addLocation(location) }
                        location = nil
                    }

                    do {
                        let values = try url.resourceValues(forKeys: entryKeys)
                        let path = url.path
                        guard contains(path, in: rootPath),
                              let entryVolume = values.volumeIdentifier as? NSObject,
                              volume.isEqual(entryVolume) else {
                            enumerator.skipDescendants()
                            state.skip(url, "超出扫描路径或卷边界")
                            location?.isPartial = true
                            return true
                        }
                        if values.isSymbolicLink == true || values.isUbiquitousItem == true
                            || level > depthLimit {
                            enumerator.skipDescendants()
                            state.skip(url, "跳过符号链接、云端项目或过深目录")
                            location?.isPartial = true
                            return true
                        }
                        if let reason = excludedReason(path, excludedRoots: excludedRoots, home: homePath) {
                            enumerator.skipDescendants()
                            state.skip(url, reason)
                            location?.isPartial = true
                            return true
                        }
                        if level == 1, values.isDirectory == true, let rootKind {
                            location = CleanupLocation(url: url, kind: rootKind)
                        }
                        if values.isRegularFile == true {
                            state.addFile(url, values: values, largeThreshold: options.minimumLargeFileBytes,
                                          location: &location)
                        }
                    } catch {
                        enumerator.skipDescendants()
                        state.skip(url, "无法读取文件元数据")
                        location?.isPartial = true
                    }
                    return true
                }
                if !hasEntry { break }
                if state.visited.isMultiple(of: 64) {
                    if clock.now - lastProgress >= .milliseconds(125) {
                        lastProgress = clock.now
                        onProgress(state.progress(root: root))
                    }
                    // A short pause between batches lets other processes use the disk.
                    try Task.checkCancellation()
                    if !Thread.isMainThread {
                        Thread.sleep(forTimeInterval: 0.003)
                    }
                }
            }

            if let location { state.addLocation(location) }
            // Enumeration errors can arrive while advancing to a sibling. The root
            // summary records incomplete coverage even if a folder's skip came earlier.
            state.skippedEntries += errorCount
            state.skips.append(contentsOf: errors.prefix(max(0, itemLimit - state.skips.count)))
            let partial = state.skippedEntries > skippedBefore
            if partial {
                for index in state.cleanupFolders.indices {
                    if contains(state.cleanupFolders[index].url.path, in: rootPath) {
                        state.cleanupFolders[index].isPartial = true
                    }
                }
            }
            state.directories.append(.init(
                url: root, estimatedAllocatedBytes: state.allocated - bytesBefore,
                files: state.files - filesBefore, isPartial: partial
            ))
            covered.append(rootPath)
        }

        try Task.checkCancellation()
        onProgress(state.progress(root: nil))
        return state.result
    }

    private static func isTraversableRoot(_ root: URL) throws -> Bool {
        guard root.path.hasPrefix("/"), root.path != "/" else { return false }
        let components = root.pathComponents.dropFirst()
        var ancestor = URL(fileURLWithPath: "/", isDirectory: true)
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isUbiquitousItemKey]
        for component in components {
            ancestor.append(path: component)
            let values = try ancestor.resourceValues(forKeys: keys)
            guard values.isDirectory == true, values.isSymbolicLink == false,
                  values.isUbiquitousItem != true else { return false }
        }
        return true
    }

    private static func localDirectoryURL(_ url: URL) -> URL? {
        guard url.isFileURL, url.path.hasPrefix("/"),
              [nil, "", "localhost"].contains(url.host),
              !url.pathComponents.contains("."), !url.pathComponents.contains("..") else { return nil }
        // URL.standardizedFileURL can change a verified /private/var path to
        // its /var alias. Preserve the path being checked component by component.
        return URL(fileURLWithPath: url.path, isDirectory: true)
    }

    private static func excludedLocations(home: URL) -> [String] {
        let fixed = [
            "/System", "/Volumes", "/Network", "/dev",
            "/private/var/root", "/private/var/vm",
        ]
        let personal = [
            "Library/CloudStorage", "Library/Mobile Documents", "Library/Group Containers",
            "Library/Application Support/MobileSync", ".Trash",
        ]
        return (fixed + personal.map { home.appending(path: $0).path }).map { $0.lowercased() }
    }

    private static func excludedReason(_ originalPath: String, excludedRoots: [String], home: String) -> String? {
        // These exclusions apply on both case-sensitive and case-insensitive volumes.
        let path = originalPath.lowercased()
        if path == "/" || excludedRoots.contains(where: { contains(path, in: $0) }) {
            return "系统、云同步、共享或备份目录超出扫描范围"
        }
        if contains(path, in: "/users"), !contains(path, in: home) {
            return "其他用户目录超出扫描范围"
        }
        let name = (path as NSString).lastPathComponent
        if name == ".trashes" || name == ".trash" || name == "backups.backupdb" {
            return "废纸篓或备份目录超出扫描范围"
        }
        return nil
    }

    private static func contains(_ path: String, in root: String) -> Bool {
        path == root || path.hasPrefix(root + "/")
    }
}

private struct CleanupLocation {
    let url: URL
    let kind: DiskScanItemKind
    var allocated: UInt64 = 0
    var logical: UInt64 = 0
    var allocatedIsKnown = true
    var isPartial = false
}

private struct ScanState {
    let itemLimit: Int
    var visited = 0
    var files = 0
    var allocated: UInt64 = 0
    var skippedEntries = 0
    var directories: [DiskScanDirectory] = []
    var largeFiles: [DiskScanItem] = []
    var cleanupFolders: [DiskScanItem] = []
    var skips: [DiskScanSkip] = []

    var result: DiskScanResult {
        .init(directories: directories, largeFiles: largeFiles, cleanupFolders: cleanupFolders,
              estimatedAllocatedBytes: allocated, files: files, skips: skips,
              skippedEntries: skippedEntries, isPartial: skippedEntries > 0)
    }

    func progress(root: URL?) -> DiskScanProgress {
        .init(visitedEntries: visited, files: files, estimatedAllocatedBytes: allocated, currentRoot: root)
    }

    mutating func skip(_ url: URL, _ reason: String, count: Int = 1) {
        skippedEntries += count
        if skips.count < itemLimit { skips.append(.init(url: url, reason: reason)) }
    }

    mutating func addFile(
        _ url: URL,
        values: URLResourceValues,
        largeThreshold: UInt64,
        location: inout CleanupLocation?
    ) {
        files += 1
        let logical = UInt64(max(0, values.fileSize ?? 0))
        // Shared hard-link contents can't be attributed independently to every path.
        let diskBytes = if values.linkCount == 1,
                           let value = values.totalFileAllocatedSize ?? values.fileAllocatedSize, value >= 0 {
            UInt64(value)
        } else {
            Optional<UInt64>.none
        }
        if let diskBytes {
            allocated += min(diskBytes, .max - allocated)
            if let existing = location?.allocated {
                location?.allocated += min(diskBytes, .max - existing)
            }
        } else {
            location?.allocatedIsKnown = false
        }
        if let existing = location?.logical {
            location?.logical += min(logical, .max - existing)
        }
        if logical >= largeThreshold {
            insert(.init(url: url, logicalBytes: logical, allocatedBytes: diskBytes, kind: .largeFile),
                   into: &largeFiles, limit: itemLimit, rankedBy: \.logicalBytes)
        }
    }

    mutating func addLocation(_ location: CleanupLocation) {
        let bytes = location.allocatedIsKnown ? location.allocated : nil
        let item = DiskScanItem(url: location.url, logicalBytes: location.logical, allocatedBytes: bytes,
                                kind: location.kind, isPartial: location.isPartial)
        insert(item, into: &cleanupFolders, limit: itemLimit,
               rankedBy: { $0.allocatedBytes ?? $0.logicalBytes })
    }
}

private func insert(
    _ item: DiskScanItem,
    into items: inout [DiskScanItem],
    limit: Int,
    rankedBy: (DiskScanItem) -> UInt64
) {
    let bytes = rankedBy(item)
    if let last = items.last, items.count >= limit, rankedBy(last) >= bytes { return }
    let index = items.firstIndex { rankedBy($0) < bytes } ?? items.endIndex
    items.insert(item, at: index)
    if items.count > limit { items.removeLast() }
}
