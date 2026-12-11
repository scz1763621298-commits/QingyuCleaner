import Darwin
import Foundation

enum ScannerChecks {
    private enum CheckFailure: LocalizedError {
        case unexpectedResult(String)

        var errorDescription: String? {
            switch self {
            case .unexpectedResult(let reason): reason
            }
        }
    }

    static func run() async throws {
        let files = FileManager.default
        let temporaryPath = try physicalPath(files.temporaryDirectory)
        let sandbox = URL(fileURLWithPath: temporaryPath, isDirectory: true)
            .appending(path: "mac-cleaner-scanner-check-\(UUID())", directoryHint: .isDirectory)
        let home = sandbox.appending(path: "home", directoryHint: .isDirectory)
        let downloads = home.appending(path: "Downloads", directoryHint: .isDirectory)
        let cache = home.appending(path: "Library/Caches/com.example.app", directoryHint: .isDirectory)
        let logs = home.appending(path: "Library/Logs/com.example.app", directoryHint: .isDirectory)
        let cloud = home.appending(path: "Library/CloudStorage/provider", directoryHint: .isDirectory)
        let linkTarget = sandbox.appending(path: "outside", directoryHint: .isDirectory)

        try files.createDirectory(at: sandbox, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: sandbox) }
        for directory in [downloads, cache, logs, cloud, linkTarget] {
            try files.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let tiny = Data("local-only check".utf8)
        try tiny.write(to: cache.appending(path: "payload.bin"))
        try tiny.write(to: logs.appending(path: "debug.log"))
        try tiny.write(to: cloud.appending(path: "cloud-file.bin"))
        try tiny.write(to: linkTarget.appending(path: "outside.bin"))
        let link = downloads.appending(path: "outside-link")
        try files.createSymbolicLink(at: link, withDestinationURL: linkTarget)

        let archived = downloads.appending(path: "archive.bin")
        try Data().write(to: archived)
        let handle = try FileHandle(forWritingTo: archived)
        try handle.truncate(atOffset: 200_000_000_000)
        try handle.close()
        let creation = try files.attributesOfItem(atPath: archived.path)[.modificationDate] as? Date

        var options = DiskScanOptions()
        options.homeDirectory = home
        options.minimumLargeFileBytes = 100
        let cacheRoot = cache.deletingLastPathComponent()
        let logRoot = logs.deletingLastPathComponent()
        try require(DiskScanner.standardRoots(home: home).map(\.path) == [cacheRoot.path, logRoot.path],
                    "default scan should leave personal folders to explicit selection")
        let result = try DiskScanner.scan(
            roots: [downloads, cache, cacheRoot, logRoot, cloud, link],
            options: options
        )
        let included = result.directories.map(\.name)
        let skipped = result.skips.map { "\($0.url.lastPathComponent): \($0.reason)" }
        try require(result.directories.count == 3,
                    "expected three roots, scanned \(included), skipped \(skipped)")
        try require(result.files == 3, "only the three eligible regular files should be counted")
        try require(result.cleanupFolders.count == 2, "both cleanup directory types should be discovered")
        try require(result.cleanupFolders.contains { $0.kind == .cache && $0.url.path == cache.path },
                    "cache folder should match the standard path")
        try require(result.cleanupFolders.contains { $0.kind == .log && $0.url.path == logs.path },
                    "log folder should match the standard path")
        try require(result.isPartial && result.skippedEntries >= 2,
                    "excluded cloud paths and symlinks should be accounted for")
        try require(result.largeFiles.count == 1, "only the large archive should be retained")
        guard let archive = result.largeFiles.first else { throw CheckFailure.unexpectedResult("missing archive") }
        try require(archive.url.path == archived.path && archive.logicalBytes == 200_000_000_000,
                    "sparse file logical size should match its metadata")
        try require((archive.allocatedBytes ?? .max) < 1_000_000,
                    "sparse logical size must not be presented as SSD usage")
        let current = try files.attributesOfItem(atPath: archived.path)[.modificationDate] as? Date
        try require(creation == current, "scanning should not modify archived files")

        options.maximumEntries = 1
        let limited = try DiskScanner.scan(roots: [downloads, cacheRoot], options: options)
        try require(limited.isPartial && limited.files <= 1, "entry budget should cap the scan")

        options.maximumEntries = 200_000
        options.maximumDuration = .zero
        let expired = try DiskScanner.scan(roots: [downloads], options: options)
        try require(expired.isPartial && expired.files == 0, "expired scan should skip directory enumeration")

        let cancellationOptions = DiskScanOptions(homeDirectory: home)
        let task = Task.detached {
            try? await Task.sleep(for: .seconds(30))
            return try DiskScanner.scan(roots: [downloads], options: cancellationOptions)
        }
        task.cancel()
        do {
            _ = try await task.value
            throw CheckFailure.unexpectedResult("a canceled worker must stop before scanning")
        } catch is CancellationError {
            // The scanner propagates task cancellation.
        }
    }

    private static func require(_ condition: @autoclosure () -> Bool, _ reason: String) throws {
        if !condition() { throw CheckFailure.unexpectedResult(reason) }
    }

    private static func physicalPath(_ url: URL) throws -> String {
        guard let pointer = url.path.withCString({ realpath($0, nil) }) else {
            throw CheckFailure.unexpectedResult("Could not resolve fixture directory")
        }
        defer { free(pointer) }
        return String(cString: pointer)
    }
}

#if SCANNER_STANDALONE
@main
enum ScannerCheckMain {
    static func main() async throws {
        try await ScannerChecks.run()
        print("Scanner checks passed")
    }
}
#endif
