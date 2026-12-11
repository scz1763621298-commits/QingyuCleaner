import Darwin
import Foundation

private struct CheckFailure: LocalizedError {
    let detail: String
    var errorDescription: String? { detail }
}

private func check(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
    guard try condition() else { throw CheckFailure(detail: message) }
}

private func require<Value>(_ value: Value?, _ message: String) throws -> Value {
    guard let value else { throw CheckFailure(detail: message) }
    return value
}

private struct CleaningFixture: Sendable {
    static let bundleID = "com.example.cleaningfixture"

    let root: URL
    let home: URL
    let applications: URL
    let journal: URL
    let trash: URL
    let app: URL

    init(in testsRoot: URL, named name: String) throws {
        root = testsRoot.appendingPathComponent(name, isDirectory: true)
        home = root.appendingPathComponent("Home", isDirectory: true)
        applications = root.appendingPathComponent("Applications", isDirectory: true)
        journal = home.appendingPathComponent("Library/Application Support/MacCleaner/Journal", isDirectory: true)
        trash = root.appendingPathComponent("FixtureTrash", isDirectory: true)
        app = applications.appendingPathComponent("Fixture.app", isDirectory: true)
        let appSupport = home.appendingPathComponent("Library/Application Support", isDirectory: true)
        for directory in [appSupport, applications, trash] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let info: [String: String] = [
            "CFBundleIdentifier": Self.bundleID,
            "CFBundleName": "Fixture",
            "CFBundlePackageType": "APPL",
            "CFBundleVersion": "1",
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try write(data, to: app.appendingPathComponent("Contents/Info.plist"))
    }

    var cache: URL { home.appendingPathComponent("Library/Caches/\(Self.bundleID)/fixture.cache") }
    var secondCache: URL { home.appendingPathComponent("Library/Caches/\(Self.bundleID)/second.cache") }
    var preference: URL { home.appendingPathComponent("Library/Preferences/\(Self.bundleID).plist") }
    var outside: URL { root.appendingPathComponent("Outside/protected.dat") }
    var resource: URL { app.appendingPathComponent("Contents/Resources/resource.dat") }

    func write(_ content: String, to url: URL) throws {
        try write(Data(content.utf8), to: url)
    }

    func writePropertyList(_ values: [String: Any], to url: URL) throws {
        try write(PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0), to: url)
    }

    private func write(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }

    func service(
        journalDirectory: URL? = nil,
        systemComponentDirectories: [URL] = [],
        runningApplication: @escaping @Sendable (String) -> Bool = { _ in false },
        afterMove: @escaping @Sendable (URL) throws -> Void = { _ in },
        beforeMove: @escaping @Sendable (URL) throws -> Void = { _ in }
    ) -> CleaningService {
        CleaningService(
            homeDirectory: home,
            applicationDirectories: [applications],
            journalDirectory: journalDirectory ?? journal,
            systemComponentDirectories: systemComponentDirectories,
            runningApplication: runningApplication
        ) { source in
            // The production trash API is deliberately never invoked by these checks.
            guard source.path.hasPrefix(home.path + "/") || source.path.hasPrefix(applications.path + "/") else {
                throw CheckFailure(detail: "Move called for a path outside the fixture's Home or Applications")
            }
            try beforeMove(source)
            let destination = trash.appendingPathComponent(source.lastPathComponent)
            try FileManager.default.moveItem(at: source, to: destination)
            try afterMove(destination)
            return destination
        }
    }
}

private func candidate(
    at url: URL,
    for fixture: CleaningFixture,
    using service: CleaningService
) throws -> CleaningCandidate {
    let report = service.scan(application: fixture.app)
    let found = report.candidates.map { $0.url.lastPathComponent }.joined(separator: ", ")
    return try require(
        report.candidates.first { $0.url.path == url.path },
        "Expected candidate for \(url.lastPathComponent). Found: \(found). \(report.messages.joined(separator: " "))"
    )
}

private func testTrashJournalAndRecovery(_ fixture: CleaningFixture) throws {
    try fixture.write("fixture cache", to: fixture.cache)
    try fixture.write("fixture preferences", to: fixture.preference)
    let service = fixture.service(beforeMove: { _ in
        let entries = try FileManager.default.contentsOfDirectory(at: fixture.journal, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
        let entry = try require(entries.first, "The action must be journaled before a move")
        let action = try JSONDecoder().decode(CleaningActionResult.self, from: Data(contentsOf: entry))
        try check(action.status == .pending, "The in-flight action must be marked pending")
        try check(action.originalURL.path == fixture.cache.path, "The pending action lacks its source")
    })
    let selected = try candidate(at: fixture.cache, for: fixture, using: service)
    let preview = service.scan(application: fixture.app)
    try check(preview.candidates.allSatisfy { $0.url.path != fixture.preference.path }, "Preferences should be locate-only")
    try check(preview.preferenceLocations == [fixture.preference], "Locate-only preferences were not reported")
    try check(!preview.requiresVendorUninstall, "A preference by itself must not require a vendor uninstaller")
    try check(!FileManager.default.fileExists(atPath: fixture.journal.path), "Preview should not create the journal")
    let result = try require(service.trash([selected]).first, "Expected a move outcome")
    try check(result.status == .trashed, "Cache should move to the fixture trash")
    try check(result.originalURL.path == fixture.cache.path, "Outcome must identify the original path")
    let destination = try require(result.trashURL, "A successful move must record its destination")
    try check(destination.deletingLastPathComponent().path == fixture.trash.path, "Unexpected move destination")
    try check(!FileManager.default.fileExists(atPath: fixture.cache.path), "Moved source still exists")
    try check(try String(contentsOf: destination, encoding: .utf8) == "fixture cache", "Moved contents changed")
    try check(FileManager.default.fileExists(atPath: fixture.preference.path), "An unselected preference moved")

    let reopenedService = fixture.service()
    let history = try require(reopenedService.history().first { $0.id == result.id }, "Move outcome was not persisted")
    try check(history.status == .trashed, "Move status did not survive reopening")
    try check(history.originalURL.path == fixture.cache.path, "Recovery history lost the source")
    try check(history.trashURL?.path == destination.path, "Recovery history lost the destination")
    let recovery = service.recovery(for: result)
    try check(!recovery.originalOccupied, "A vacant original path was marked occupied")
    try check(recovery.revealURL?.path == destination.path, "Recovery did not identify the verified destination")
    try check(
        reopenedService.recovery(for: history).revealURL?.path != destination.path,
        "Recovery trusted an individual trash entry without verifying its session identity"
    )

    try fixture.write("replacement", to: fixture.cache)
    try check(service.recovery(for: result).originalOccupied, "Recovery missed an occupied original path")
    try check(try String(contentsOf: fixture.cache, encoding: .utf8) == "replacement", "Recovery changed the replacement")
    try check(try String(contentsOf: destination, encoding: .utf8) == "fixture cache", "Recovery changed trashed data")
    try FileManager.default.removeItem(at: fixture.cache)
    // Simulate the manual Finder recovery documented by the app.
    try FileManager.default.moveItem(at: destination, to: fixture.cache)
    try check(try String(contentsOf: fixture.cache, encoding: .utf8) == "fixture cache", "Restored data differs")
    try check(service.recovery(for: result).revealURL?.path != destination.path, "A vanished trash entry was trusted")
}

private func testChangedCandidate(_ fixture: CleaningFixture) throws {
    try fixture.write("old", to: fixture.cache)
    let service = fixture.service()
    let selected = try candidate(at: fixture.cache, for: fixture, using: service)
    try fixture.write("new data written after scanning", to: fixture.cache)
    let result = try require(service.trash([selected]).first, "Expected an outcome for the changed file")
    try check(result.status == .skipped, "A file changed after scanning must be skipped")
    try check(try String(contentsOf: fixture.cache, encoding: .utf8) == "new data written after scanning", "Changed data was lost")
}

private func testSymlinkReplacement(_ fixture: CleaningFixture) throws {
    try fixture.write("candidate", to: fixture.cache)
    try fixture.write("outside the allowed roots", to: fixture.outside)
    let service = fixture.service()
    let selected = try candidate(at: fixture.cache, for: fixture, using: service)
    try FileManager.default.removeItem(at: fixture.cache)
    try FileManager.default.createSymbolicLink(at: fixture.cache, withDestinationURL: fixture.outside)
    let result = try require(service.trash([selected]).first, "Expected an outcome for the replaced file")
    try check(result.status == .skipped, "A candidate replaced by a symlink must be skipped")
    try check(
        service.scan(application: fixture.app).candidates.allSatisfy { $0.url.path != fixture.cache.path },
        "A new scan offered the symlink for removal"
    )
    try check(try String(contentsOf: fixture.outside, encoding: .utf8) == "outside the allowed roots", "Symlink target was changed")
    let linkDestination = try FileManager.default.destinationOfSymbolicLink(atPath: fixture.cache.path)
    try check(linkDestination == fixture.outside.path, "The replacement link was moved or changed")
}

private func testSymlinkInParent(_ fixture: CleaningFixture) throws {
    try fixture.write("candidate", to: fixture.cache)
    let service = fixture.service()
    let selected = try candidate(at: fixture.cache, for: fixture, using: service)
    let parent = fixture.cache.deletingLastPathComponent()
    let movedParent = fixture.root.appendingPathComponent("RelocatedCache", isDirectory: true)
    try FileManager.default.moveItem(at: parent, to: movedParent)
    try FileManager.default.createSymbolicLink(at: parent, withDestinationURL: movedParent)

    let result = try require(service.trash([selected]).first, "Expected an outcome for the replaced parent")
    try check(result.status == .skipped, "A candidate with a symlink in its parent path must be skipped")
    let relocated = movedParent.appendingPathComponent(fixture.cache.lastPathComponent)
    try check(try String(contentsOf: relocated, encoding: .utf8) == "candidate", "A file outside the allowlist was moved")
}

private func testChangedApp(_ fixture: CleaningFixture) throws {
    try fixture.write("old resource", to: fixture.resource)
    let service = fixture.service()
    let selected = try candidate(at: fixture.app, for: fixture, using: service)
    try check(selected.kind == .application, "The fixture application was not recognized")
    try fixture.write("application resource replaced after scanning", to: fixture.resource)
    let result = try require(service.trash([selected]).first, "Expected an outcome for the changed bundle")
    try check(result.status == .skipped, "An app containing a changed file must be skipped")
    try check(FileManager.default.fileExists(atPath: fixture.resource.path), "Changed app was moved")
}

private func testUninstallApp(_ fixture: CleaningFixture) throws {
    try fixture.write("resource", to: fixture.resource)
    try fixture.write("cache", to: fixture.cache)
    let service = fixture.service()
    let selected = try candidate(at: fixture.app, for: fixture, using: service)
    let result = try require(service.trash([selected]).first, "Expected an app move outcome")
    try check(result.status == .trashed, "Unchanged fixture app should move successfully")
    let destination = try require(result.trashURL, "The move did not record the app's destination")
    let resource = destination.appendingPathComponent("Contents/Resources/resource.dat")
    try check(try String(contentsOf: resource, encoding: .utf8) == "resource", "Uninstall changed the app contents")
    try check(try String(contentsOf: fixture.cache, encoding: .utf8) == "cache", "Unselected cache was removed")
    let locations = service.recheckKnownLocations([fixture.app, fixture.resource, fixture.cache])
    try check(
        locations.map(\.status) == [.missing, .missing, .present],
        "A removed app and its nested files should be missing while the known cache remains present"
    )
}

private func testForeignCandidate(_ fixture: CleaningFixture, other: CleaningFixture) throws {
    try fixture.write("fixture cache", to: fixture.cache)
    let originalService = fixture.service()
    let foreign = try candidate(at: fixture.cache, for: fixture, using: originalService)
    let service = other.service()
    let result = try require(service.trash([foreign]).first, "Expected an outcome for the foreign candidate")
    try check(result.status == .skipped, "A candidate outside the service's configured roots must be skipped")
    try check(FileManager.default.fileExists(atPath: fixture.cache.path), "Foreign candidate was moved")
}

private func testMoveFailure(_ fixture: CleaningFixture) throws {
    try fixture.write("must remain", to: fixture.cache)
    let service = fixture.service(beforeMove: { _ in
        throw CocoaError(.fileWriteNoPermission)
    })
    let selected = try candidate(at: fixture.cache, for: fixture, using: service)
    let result = try require(service.trash([selected]).first, "Expected an outcome when moving fails")
    try check(result.status == .failed, "A move error must be recorded as a failure")
    try check(result.trashURL == nil, "A failed move must not claim a trash location")
    try check(service.history().contains { $0.id == result.id && $0.status == .failed }, "Failure was not recorded")
    try check(try String(contentsOf: fixture.cache, encoding: .utf8) == "must remain", "Move failure removed the source")
}

private func testJournalFailure(_ fixture: CleaningFixture) throws {
    try fixture.write("must remain", to: fixture.cache)
    let unavailable = fixture.root.appendingPathComponent("JournalIsAFile")
    try fixture.write("a directory cannot be created here", to: unavailable)
    let service = fixture.service(journalDirectory: unavailable)
    let selected = try candidate(at: fixture.cache, for: fixture, using: service)
    let result = try require(service.trash([selected]).first, "Expected an outcome when the journal cannot be written")
    try check(result.status == .failed || result.status == .skipped, "An unusable journal must stop the move")
    try check(try String(contentsOf: fixture.cache, encoding: .utf8) == "must remain", "A file was moved without a journal")
}

private func testInterruptedJournal(_ fixture: CleaningFixture) throws {
    try fixture.write("first", to: fixture.cache)
    try fixture.write("second", to: fixture.secondCache)
    let service = fixture.service(afterMove: { _ in
        // Simulate a failed journal update after the move has already succeeded.
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fixture.journal.path)
    })
    let first = try candidate(at: fixture.cache, for: fixture, using: service)
    let second = try candidate(at: fixture.secondCache, for: fixture, using: service)
    let results = service.trash([first, second])
    try check(results.count == 1 && results.first?.status == .uncertain, "A failed outcome write must interrupt the batch")
    try check(try String(contentsOf: fixture.secondCache, encoding: .utf8) == "second", "The interrupted batch continued")
    try check(!FileManager.default.fileExists(atPath: fixture.cache.path), "The first file did not reach the fixture trash")

    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fixture.journal.path)
    let reopenedService = fixture.service()
    let pending = try require(reopenedService.history().first, "The interrupted action was lost")
    try check(pending.status == .uncertain, "An unfinished action must be reported as uncertain")
    try check(pending.originalURL.path == fixture.cache.path, "The unfinished action lost its source")
    try check(reopenedService.recovery(for: pending).revealURL == nil, "Recovery guessed an unverified trash location")
    let destination = fixture.trash.appendingPathComponent(fixture.cache.lastPathComponent)
    try check(try String(contentsOf: destination, encoding: .utf8) == "first", "Reopening changed the moved fixture file")
}

private func testHelperStartsAfterPreview(_ fixture: CleaningFixture) throws {
    let helperID = CleaningFixture.bundleID + ".login"
    let helperInfo = fixture.app.appendingPathComponent("Contents/Library/LoginItems/Helper.app/Contents/Info.plist")
    try fixture.writePropertyList(["CFBundleIdentifier": helperID, "CFBundlePackageType": "APPL"], to: helperInfo)
    let service = fixture.service(runningApplication: { identifier in
        identifier == helperID && FileManager.default.fileExists(atPath: fixture.journal.path)
    })
    let selected = try candidate(at: fixture.app, for: fixture, using: service)
    let result = try require(service.trash([selected]).first, "Expected a skipped result after a helper starts")
    try check(result.status == .skipped, "The running helper did not block removal")
    try check(FileManager.default.fileExists(atPath: fixture.app.path), "The running helper's app was moved")
    try check(service.history().first?.status == .skipped, "The late helper was not recorded after the pending intent")
}

private func testServiceAddedAfterPreview(_ fixture: CleaningFixture) throws {
    try fixture.write("cache", to: fixture.cache)
    try fixture.write("preference", to: fixture.preference)
    let service = fixture.service()
    let original = try candidate(at: fixture.app, for: fixture, using: service)
    let cache = try candidate(at: fixture.cache, for: fixture, using: service)
    let launch = fixture.home.appendingPathComponent("Library/LaunchAgents/com.unrelated.filename.plist")
    try fixture.writePropertyList([
        "Label": "com.unrelated.label",
        "ProgramArguments": [fixture.app.appendingPathComponent("Contents/MacOS/helper").path]
    ], to: launch)
    let blocked = service.scan(application: fixture.app)
    try check(blocked.components == [launch], "The external launch item path was not reported")
    try check(blocked.preferenceLocations == [fixture.preference], "The preference should still be available for review")
    try check(blocked.requiresVendorUninstall && blocked.candidates.isEmpty, "A detected service should withhold all moves")
    try check(
        !blocked.messages.contains { $0.contains(launch.path) || $0.contains(fixture.preference.path) },
        "Typed report paths should not be repeated in the summary"
    )
    let outcomes = service.trash([original, cache])
    try check(outcomes.count == 2 && outcomes.allSatisfy { $0.status == .skipped }, "A launch item should block both moves")
    try check(FileManager.default.fileExists(atPath: fixture.app.path), "An app with a launch item was moved")
    try check(FileManager.default.fileExists(atPath: fixture.cache.path), "A launch item's app cache was moved")

    // Stand in for the vendor removing the launch item while leaving its application installed.
    try FileManager.default.removeItem(at: launch)
    let reopened = fixture.service()
    let refreshed = reopened.scan(application: fixture.app)
    try check(!refreshed.requiresVendorUninstall && refreshed.components.isEmpty, "A cleared component still blocked the app")
    try check(refreshed.preferenceLocations == [fixture.preference], "Reopening lost the checked preference location")
    try check(
        Set(refreshed.candidates.map(\.url)) == Set([fixture.app, fixture.cache]),
        "Reopening did not offer the installed app and cache after the component was removed"
    )
    let known = reopened.recheckKnownLocations([fixture.app, launch, fixture.preference])
    try check(known.map(\.status) == [.present, .missing, .present], "Reopening reported incorrect location states")
}

private func testIncompleteComponentInventory(_ fixture: CleaningFixture) throws {
    try fixture.write("cache", to: fixture.cache)
    let knownDirectory = fixture.root.appendingPathComponent("LaunchDaemons", isDirectory: true)
    let knownComponent = knownDirectory.appendingPathComponent(CleaningFixture.bundleID + ".helper.plist")
    try fixture.writePropertyList(["Label": CleaningFixture.bundleID + ".helper"], to: knownComponent)
    let unreadableDirectory = fixture.root.appendingPathComponent("InvalidComponentDirectory")
    try fixture.write("not a directory", to: unreadableDirectory)
    let service = fixture.service(systemComponentDirectories: [knownDirectory, unreadableDirectory])
    let report = service.scan(application: fixture.app)
    try check(report.components == [knownComponent], "A partial scan lost a component already discovered")
    try check(report.requiresVendorUninstall && report.candidates.isEmpty, "A partial inventory with a known component must block moves")
}

private func testEmbeddedComponentAndRecheck(_ fixture: CleaningFixture) throws {
    let embedded = fixture.app.appendingPathComponent("Contents/Library/LaunchAgents/vendor.plist")
    try fixture.writePropertyList(["Label": "com.example.agent"], to: embedded)
    let service = fixture.service()
    let report = service.scan(application: fixture.app)
    try check(report.components == [embedded], "An embedded component should appear in the typed report")
    try check(report.requiresVendorUninstall && report.candidates.isEmpty, "An embedded component must block moves")

    try FileManager.default.removeItem(at: embedded)
    try FileManager.default.createSymbolicLink(at: embedded, withDestinationURL: fixture.outside)
    let replaced = service.recheckKnownLocations([embedded])
    try check(replaced.first?.status == .unreadable, "A replacement symlink must not be counted as absent")

    guard geteuid() != 0 else { return }
    try fixture.write("permission fixture", to: fixture.outside)
    let parent = fixture.outside.deletingLastPathComponent()
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: parent.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: parent.path) }
    let inaccessible = service.recheckKnownLocations([fixture.outside])
    try check(inaccessible.first?.status == .unreadable, "A permission failure must not be counted as absent")
}

private func testDuplicateAppAfterPreview(_ fixture: CleaningFixture) throws {
    try fixture.write("cache", to: fixture.cache)
    let service = fixture.service()
    let selected = try candidate(at: fixture.cache, for: fixture, using: service)
    let duplicate = fixture.applications.appendingPathComponent("Other.app/Contents/Info.plist")
    try fixture.writePropertyList([
        "CFBundleIdentifier": CleaningFixture.bundleID.uppercased(), "CFBundlePackageType": "APPL"
    ], to: duplicate)
    let result = try require(service.trash([selected]).first, "Expected a flagged ambiguous cache")
    try check(result.status == .skipped, "Ambiguous application identity must block a cache move")
    try check(FileManager.default.fileExists(atPath: fixture.cache.path), "Ambiguous cache was moved")
}

private func testIncompleteAppInventory(_ fixture: CleaningFixture) throws {
    try fixture.write("cache", to: fixture.cache)
    let service = fixture.service()
    let selected = try candidate(at: fixture.cache, for: fixture, using: service)
    let unreadableIdentity = fixture.applications.appendingPathComponent("Unknown.app/Contents/Info.plist")
    try fixture.write("not an application manifest", to: unreadableIdentity)
    try check(service.scan().candidates.isEmpty, "The scan should withhold ownership-dependent results")
    let result = try require(service.trash([selected]).first, "Expected the incomplete inventory to block cleanup")
    try check(result.status == .skipped, "An incomplete application inventory must block a cache move")
    try check(FileManager.default.fileExists(atPath: fixture.cache.path), "The cache was moved without verified ownership")
}

@main
struct CleaningChecks {
    static func main() {
        do {
            try run()
            print("Cleaning checks passed.")
        } catch {
            let message = "Cleaning checks failed: \(error.localizedDescription)\n"
            FileHandle.standardError.write(Data(message.utf8))
            exit(1)
        }
    }

    private static func run() throws {
        let manager = FileManager.default
        let physicalTemporaryPath = try require(
            manager.temporaryDirectory.withUnsafeFileSystemRepresentation { path in
                path.flatMap { realpath($0, nil) }
            },
            "Cannot resolve the fixture temporary directory"
        )
        defer { free(physicalTemporaryPath) }
        let root = URL(fileURLWithPath: String(cString: physicalTemporaryPath), isDirectory: true)
            .appendingPathComponent("MacCleaner-checks-\(UUID())", isDirectory: true)
        try manager.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: root) }

        try testTrashJournalAndRecovery(CleaningFixture(in: root, named: "trash-journal-recovery"))
        try testChangedCandidate(CleaningFixture(in: root, named: "changed-candidate"))
        try testSymlinkReplacement(CleaningFixture(in: root, named: "symlink-replacement"))
        try testSymlinkInParent(CleaningFixture(in: root, named: "symlink-in-parent"))
        try testChangedApp(CleaningFixture(in: root, named: "changed-app"))
        try testUninstallApp(CleaningFixture(in: root, named: "uninstall-app"))
        try testForeignCandidate(
            CleaningFixture(in: root, named: "foreign-source"),
            other: CleaningFixture(in: root, named: "foreign-destination")
        )
        try testMoveFailure(CleaningFixture(in: root, named: "move-failure"))
        try testJournalFailure(CleaningFixture(in: root, named: "journal-failure"))
        try testInterruptedJournal(CleaningFixture(in: root, named: "interrupted-journal"))
        try testHelperStartsAfterPreview(CleaningFixture(in: root, named: "helper-started"))
        try testServiceAddedAfterPreview(CleaningFixture(in: root, named: "service-added"))
        try testIncompleteComponentInventory(CleaningFixture(in: root, named: "incomplete-component-inventory"))
        try testEmbeddedComponentAndRecheck(CleaningFixture(in: root, named: "embedded-component"))
        try testDuplicateAppAfterPreview(CleaningFixture(in: root, named: "ambiguous-ownership"))
        try testIncompleteAppInventory(CleaningFixture(in: root, named: "incomplete-inventory"))
    }
}
