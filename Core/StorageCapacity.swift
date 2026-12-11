import Foundation

struct StorageCapacity: Equatable, Sendable {
    enum Scope: Equatable, Sendable {
        case startupDisk
        case homeVolume

        var label: String {
            switch self {
            case .startupDisk: "启动磁盘"
            case .homeVolume: "当前账户所在卷"
            }
        }
    }

    enum AvailabilitySource: Equatable, Sendable {
        case importantUsage
        case immediatelyFree
        case unavailable
    }

    let totalBytes: Int64?
    let immediatelyFreeBytes: Int64?
    let importantUsageBytes: Int64?
    let opportunisticUsageBytes: Int64?
    let sampledAt: Date
    let scope: Scope

    var availableBytes: Int64? { importantUsageBytes ?? immediatelyFreeBytes }

    var availabilitySource: AvailabilitySource {
        if importantUsageBytes != nil { return .importantUsage }
        if immediatelyFreeBytes != nil { return .immediatelyFree }
        return .unavailable
    }

    var estimatedUsedBytes: Int64? {
        guard let totalBytes, let availableBytes else { return nil }
        return totalBytes - availableBytes
    }

    init(
        totalBytes: Int64?,
        immediatelyFreeBytes: Int64?,
        importantUsageBytes: Int64?,
        opportunisticUsageBytes: Int64?,
        sampledAt: Date = .now,
        scope: Scope = .startupDisk
    ) {
        let total = totalBytes.flatMap { $0 > 0 ? $0 : nil }
        func validCapacity(_ value: Int64?) -> Int64? {
            guard let value, value >= 0 else { return nil }
            if let total, value > total { return nil }
            return value
        }

        let free = validCapacity(immediatelyFreeBytes)
        let important = validCapacity(importantUsageBytes)
        self.totalBytes = total
        self.immediatelyFreeBytes = free
        // Restricted processes can receive zero even with substantial free space.
        // Use this estimate only when it is nonzero and at least the direct reading.
        self.importantUsageBytes = important.flatMap { value in
            value > 0 && value >= (free ?? 0) ? value : nil
        }
        self.opportunisticUsageBytes = validCapacity(opportunisticUsageBytes)
        self.sampledAt = sampledAt
        self.scope = scope
    }

    static func readStartupDisk() -> StorageCapacity? {
        let locations: [(URL, Scope)] = [
            (URL(fileURLWithPath: "/System/Volumes/Data", isDirectory: true), .startupDisk),
            (URL(fileURLWithPath: "/", isDirectory: true), .startupDisk),
            (FileManager.default.homeDirectoryForCurrentUser, .homeVolume),
        ]
        var partial: StorageCapacity?
        for (url, scope) in locations {
            let snapshot = read(at: url, scope: scope)
            if snapshot.totalBytes != nil, snapshot.availableBytes != nil { return snapshot }
            if partial == nil, snapshot.totalBytes != nil || snapshot.availableBytes != nil {
                partial = snapshot
            }
        }
        return partial
    }

    private static func read(at url: URL, scope: Scope) -> StorageCapacity {
        let raw = try? url.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey])
        // Query this separately so unavailable estimates can't hide immediate free space.
        let estimates = try? url.resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityForOpportunisticUsageKey,
        ])
        return StorageCapacity(
            totalBytes: raw?.volumeTotalCapacity.map(Int64.init),
            immediatelyFreeBytes: raw?.volumeAvailableCapacity.map(Int64.init),
            importantUsageBytes: estimates?.volumeAvailableCapacityForImportantUsage,
            opportunisticUsageBytes: estimates?.volumeAvailableCapacityForOpportunisticUsage,
            scope: scope
        )
    }
}
