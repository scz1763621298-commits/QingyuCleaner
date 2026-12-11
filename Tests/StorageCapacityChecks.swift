import Foundation

@main
enum StorageCapacityChecks {
    static func main() {
        let normal = sample(total: 1_000, free: 500, important: 620, optional: 430)
        precondition(normal.totalBytes == 1_000 && normal.immediatelyFreeBytes == 500)
        precondition(normal.availableBytes == 620 && normal.estimatedUsedBytes == 380)
        precondition(normal.availabilitySource == .importantUsage && normal.opportunisticUsageBytes == 430)

        for estimate in [nil, 0, -1, 499, 1_001] as [Int64?] {
            let fallback = sample(total: 1_000, free: 500, important: estimate)
            precondition(fallback.importantUsageBytes == nil)
            precondition(fallback.availableBytes == 500 && fallback.estimatedUsedBytes == 500)
            precondition(fallback.availabilitySource == .immediatelyFree)
        }

        let fullDisk = sample(total: 1_000, free: 0, important: 0)
        precondition(fullDisk.availableBytes == 0 && fullDisk.estimatedUsedBytes == 1_000)
        precondition(fullDisk.availabilitySource == .immediatelyFree)

        let estimateOnly = sample(total: 1_000, free: nil, important: 800)
        precondition(estimateOnly.availableBytes == 800 && estimateOnly.immediatelyFreeBytes == nil)
        precondition(estimateOnly.availabilitySource == .importantUsage)

        let unknownTotal = sample(total: -1, free: 450, important: nil)
        precondition(unknownTotal.availableBytes == 450 && unknownTotal.totalBytes == nil)
        precondition(unknownTotal.estimatedUsedBytes == nil)

        let invalid = sample(total: 1_000, free: 2_000, important: 0, optional: -1)
        precondition(invalid.availableBytes == nil && invalid.opportunisticUsageBytes == nil)
        precondition(invalid.availabilitySource == .unavailable)
        print("Storage capacity checks passed")
    }

    private static func sample(
        total: Int64?,
        free: Int64?,
        important: Int64?,
        optional: Int64? = nil
    ) -> StorageCapacity {
        StorageCapacity(
            totalBytes: total,
            immediatelyFreeBytes: free,
            importantUsageBytes: important,
            opportunisticUsageBytes: optional
        )
    }
}
