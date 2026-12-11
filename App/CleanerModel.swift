import AppKit
import Foundation
import SwiftUI

struct AppInspectionReport {
    let requiresVendorUninstall: Bool
    let components: [URL]
    let preferences: [URL]
    let notes: [String]
    let guidance: String
    let officialHelpURL: URL?
    let canOpenTarget: Bool
    let locationChecks: [CleaningLocationCheck]
}

@MainActor
final class CleanerModel: ObservableObject {
    @Published var selectedSection: CleanerSection = .overview
    @Published var scanItems: [CleanerDiskItem] = []
    @Published var selectedScanIDs: Set<String> = []
    @Published var applications: [CleanerAppRow] = []
    @Published var selectedAppID: String?
    @Published var appItems: [CleanerDiskItem] = []
    @Published private(set) var inspectionReport: AppInspectionReport?
    @Published var selectedAppItemIDs: Set<String> = []
    @Published var recoveryItems: [CleanerRecoveryRow] = []
    @Published private(set) var storageCapacity: StorageCapacity?
    @Published private(set) var isRefreshingStorage = false
    var freeBytes: Int64? { storageCapacity?.availableBytes }
    var capacityBytes: Int64? { storageCapacity?.totalBytes }
    @Published var isScanning = false
    @Published var isWorking = false
    @Published private(set) var isInspectingApplication = false
    @Published private(set) var isLoadingApps = false
    @Published var status: String?
    @Published var scanSummary: String?

    private let service = CleaningService()
    private var scanWorker: Task<Void, Never>?
    private var scans: [String: CleaningCandidate] = [:]
    private var appCandidates: [String: CleaningCandidate] = [:]
    private var historyEntries: [String: CleaningActionResult] = [:]
    private var didLoadApps = false
    private var inventoryWorker: Task<[InstalledApplication], Never>?
    private var inspectionID = UUID()
    private var scanID = UUID()
    private var inspectionWorker: Task<Void, Never>?
    private var historyID = UUID()

    init() {
        refreshVolume()
        loadHistory()
    }

    func refreshVolume() {
        guard !isRefreshingStorage else { return }
        isRefreshingStorage = true
        Task.detached(priority: .utility) { [weak self] in
            let snapshot = StorageCapacity.readStartupDisk()
            await self?.finishVolumeRefresh(snapshot)
        }
    }

    private func finishVolumeRefresh(_ snapshot: StorageCapacity?) {
        storageCapacity = snapshot
        isRefreshingStorage = false
    }

    func scan() { startScan(folder: nil) }

    func scanFolder() {
        guard !isWorking, !isScanning else { return }
        let panel = NSOpenPanel()
        panel.title = "选择要分析的本地文件夹"
        panel.prompt = "只读分析"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { startScan(folder: url) }
    }

    private func startScan(folder: URL?) {
        guard !isScanning, !isWorking else { return }
        let token = UUID()
        let previousInspection = inspectionWorker
        previousInspection?.cancel()
        inspectionID = UUID()
        inspectionWorker = nil
        isInspectingApplication = false
        let inventory = inventoryWorker
        scanID = token
        isScanning = true
        selectedScanIDs.removeAll()
        scans.removeAll()
        scanItems.removeAll()
        scanSummary = nil
        status = "正在读取文件大小…"
        let service = service
        let progressUpdate: @Sendable (DiskScanProgress) -> Void = { [weak self] progress in
            Task { @MainActor in
                guard let self, self.scanID == token, self.isScanning,
                      self.scanWorker?.isCancelled != true else { return }
                self.status = "已检查 " + String(progress.visitedEntries) + " 个项目"
            }
        }
        scanWorker = Task.detached(priority: .utility) { [weak self] in
            do {
                await previousInspection?.value
                _ = await inventory?.value
                try Task.checkCancellation()
                let roots = folder.map { [$0] } ?? DiskScanner.standardRoots()
                let result = try DiskScanner.scan(roots: roots, onProgress: progressUpdate)
                try Task.checkCancellation()
                let candidates = folder == nil ? service.scan() : nil
                try Task.checkCancellation()
                await self?.finishDiskScan(result, cleanup: candidates, folder: folder, token: token)
            } catch {
                await self?.endScan(token: token, message: error is CancellationError ? "扫描已取消" : error.localizedDescription)
            }
        }
    }

    func cancelScan() {
        guard isScanning else { return }
        scanWorker?.cancel()
        status = "正在停止扫描…"
    }

    private func endScan(token: UUID, message: String) {
        guard scanID == token else { return }
        isScanning = false
        scanWorker = nil
        status = message
        if selectedSection == .apps { loadApplications() }
    }

    private func finishDiskScan(_ result: DiskScanResult, cleanup: CleaningScan?, folder: URL?, token: UUID) {
        guard scanID == token else { return }
        let safe = cleanup?.candidates ?? []
        scans = Dictionary(uniqueKeysWithValues: safe.map { ($0.id.uuidString, $0) })
        var rows = safe.map(Self.row)
        var knownPaths = Set(rows.map(\.path))
        for file in result.largeFiles where knownPaths.insert(file.url.path).inserted {
            rows.append(CleanerDiskItem(id: "file:" + file.url.path, name: file.name, path: file.url.path, detail: "大文件 · 仅定位", bytes: Int64(clamping: file.logicalBytes), kind: .largeFile, selectable: false))
        }
        for dir in result.directories where knownPaths.insert(dir.url.path).inserted {
            rows.append(CleanerDiskItem(id: "root:" + dir.url.path, name: dir.name, path: dir.url.path, detail: dir.isPartial ? "目录小计 · 部分可读" : "目录小计 · 仅定位", bytes: Int64(clamping: dir.estimatedAllocatedBytes), kind: .other, selectable: false))
        }
        for entry in result.cleanupFolders where knownPaths.insert(entry.url.path).inserted {
            rows.append(CleanerDiskItem(id: "dir:" + entry.url.path, name: entry.name, path: entry.url.path, detail: "目录占用 · 仅定位", bytes: entry.allocatedBytes.map { Int64(clamping: $0) } ?? -1, kind: .other, selectable: false))
        }
        scanItems = rows
        var notes = ["已检查 " + String(result.files) + " 个文件", "可审阅 " + String(safe.count) + " 项"]
        if let folder { notes.insert(folder.lastPathComponent, at: 0) }
        if result.isPartial || result.skippedEntries > 0 { notes.append("部分范围未检查") }
        if let reason = result.skips.first { notes.append(reason.url.lastPathComponent + "：" + reason.reason) }
        if let message = cleanup?.messages.first { notes.append(message) }
        scanSummary = notes.joined(separator: " · ")
        endScan(token: token, message: "扫描完成")
        refreshVolume()
    }

    private static func row(_ item: CleaningCandidate) -> CleanerDiskItem {
        let kind: CleanerItemKind
        let components = item.url.pathComponents
        if item.url.pathExtension.lowercased() == "app" { kind = .application }
        else if components.contains("Caches") { kind = .cache }
        else if components.contains("Logs") { kind = .log }
        else { kind = .personal }
        return CleanerDiskItem(id: item.id.uuidString, name: item.name, path: item.url.path, detail: item.detail, bytes: item.bytes ?? -1, kind: kind)
    }

    func loadApplications() {
        guard !didLoadApps, !isLoadingApps, !isScanning, !isWorking else { return }
        isLoadingApps = true
        let service = service
        let worker = Task.detached(priority: .utility) { service.applications() }
        inventoryWorker = worker
        Task {
            let installed = await worker.value
            applications = installed.map { app in
                CleanerAppRow(id: app.url.path, name: app.name, path: app.url.path, detail: app.bundleIdentifier ?? "未提供应用标识")
            }
            didLoadApps = true
            isLoadingApps = false
            inventoryWorker = nil
        }
    }

    func inspectApplication(_ id: String) {
        guard !isWorking, !isScanning, applications.contains(where: { $0.id == id }) else { return }
        runInspection(id, previous: nil)
    }

    func recheckInspectedApp() {
        guard !isWorking, !isScanning, let id = selectedAppID else { return }
        runInspection(id, previous: inspectionReport)
    }

    private func runInspection(_ id: String, previous report: AppInspectionReport?) {
        let previous = inspectionWorker
        previous?.cancel()
        let token = UUID()
        inspectionID = token
        selectedAppID = id
        selectedAppItemIDs.removeAll()
        appItems.removeAll()
        appCandidates.removeAll()
        inspectionReport = report
        isInspectingApplication = true
        status = "正在检查应用关联项目…"
        let service = service
        let appURL = URL(fileURLWithPath: id)
        let remembered = Set((report?.locationChecks.map(\.url) ?? []) +
                             (report?.components ?? []) + (report?.preferences ?? []) + [appURL])
            .sorted { $0.path < $1.path }
        inspectionWorker = Task.detached(priority: .utility) { [weak self] in
            await previous?.value
            guard !Task.isCancelled else { return }
            let checks = report == nil ? [] : service.recheckKnownLocations(remembered)
            let appState = checks.first { $0.url.path == id }?.status
            let scan = appState == .missing || appState == .unreadable
                ? CleaningScan(candidates: [], messages: []) : service.scan(application: appURL)
            guard !Task.isCancelled else { return }
            await self?.finishInspection(scan, checks: checks, token: token)
        }
    }

    private func finishInspection(_ scan: CleaningScan, checks: [CleaningLocationCheck], token: UUID) {
        guard token == inspectionID, let id = selectedAppID else { return }
        let appState = checks.first { $0.url.path == id }?.status
        let canReveal = appState != .missing && appState != .unreadable
        let isLemon = applications.first { $0.id == id }?.detail == "com.tencent.Lemon"
        let guidance: String
        if appState == .missing {
            guidance = "原位置已找不到这个 App。下方列出上次记录路径的复查结果。"
        } else if appState == .unreadable {
            guidance = "当前无法核对 App 的原位置，可查看其他已记录路径的状态。"
        } else if scan.requiresVendorUninstall, isLemon {
            guidance = "已找到后台配置文件。先退出柠檬清理及菜单栏小窗，再点“在访达中显示 App”，按 ⌘⌫ 移入废纸篓。回到此页重新检查，核对仍在的项目。若后台配置仍在，可通过腾讯官网寻求支持。"
        } else if scan.requiresVendorUninstall {
            guidance = "在访达定位 App，优先使用开发者提供的卸载程序。完成后回到这里重新检查已发现的组件。"
        } else {
            guidance = ""
        }
        inspectionReport = AppInspectionReport(
            requiresVendorUninstall: canReveal && scan.requiresVendorUninstall,
            components: canReveal ? scan.components : [],
            preferences: canReveal ? scan.preferenceLocations : [],
            notes: scan.messages, guidance: guidance,
            officialHelpURL: isLemon ? URL(string: "https://lemon.qq.com/") : nil,
            canOpenTarget: canReveal, locationChecks: checks)
        appItems = scan.candidates.map(Self.row)
        appCandidates = Dictionary(uniqueKeysWithValues: scan.candidates.map { ($0.id.uuidString, $0) })
        status = checks.isEmpty ? "已检查应用关联项目" : "已复查上次记录的位置"
        inspectionWorker = nil
        isInspectingApplication = false
    }

    func openInspectedApp() {
        guard inspectionReport?.canOpenTarget == true, let id = selectedAppID else { return }
        revealInspectionPath(URL(fileURLWithPath: id))
    }

    func revealInspectionPath(_ url: URL) {
        guard let report = inspectionReport,
              url.path == selectedAppID || report.components.contains(url) ||
                report.preferences.contains(url) || report.locationChecks.contains(where: { $0.url == url }) else { return }
        guard service.recheckKnownLocations([url]).first?.status == .present else {
            status = "当前位置无法显示，请重新检查。"
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func trashScanSelection() { moveToTrash(selectedScanIDs.compactMap { scans[$0] }) }
    func trashAppSelection() { moveToTrash(selectedAppItemIDs.compactMap { appCandidates[$0] }) }

    private func moveToTrash(_ items: [CleaningCandidate]) {
        guard !items.isEmpty, !isWorking, !isScanning else { return }
        inspectionWorker?.cancel()
        inspectionID = UUID()
        isInspectingApplication = false
        isWorking = true
        status = "正在核验并移入废纸篓…"
        let service = service
        Task {
            let records = await Task.detached(priority: .utility) { service.trash(items) }.value
            let moved = Set(records.filter { $0.status == .trashed }.map { $0.originalURL.path })
            scans = scans.filter { !moved.contains($0.value.url.path) }
            appCandidates = appCandidates.filter { !moved.contains($0.value.url.path) }
            scanItems.removeAll { moved.contains($0.path) }
            appItems.removeAll { moved.contains($0.path) }
            applications.removeAll { moved.contains($0.path) }
            selectedScanIDs.removeAll()
            selectedAppItemIDs.removeAll()
            if let id = selectedAppID, moved.contains(id) { selectedAppID = nil }
            let remaining = records.filter { $0.status != .trashed }
            var report = ["已移入废纸篓 " + String(moved.count) + " 项"]
            if !remaining.isEmpty { report.append("需核对 " + String(remaining.count) + " 项") }
            if records.count < items.count { report.append("未执行 " + String(items.count - records.count) + " 项") }
            if let first = remaining.first { report.append(first.message) }
            status = report.joined(separator: " · ")
            scanSummary = nil
            isWorking = false
            refreshVolume()
            loadHistory()
            if selectedSection == .apps { loadApplications() }
        }
    }

    private func loadHistory() {
        let service = service
        let token = UUID()
        historyID = token
        Task {
            let rows = await Task.detached(priority: .utility) {
                service.history().sorted { $0.date > $1.date }.map { ($0, service.recovery(for: $0)) }
            }.value
            guard historyID == token else { return }
            historyEntries = Dictionary(uniqueKeysWithValues: rows.map { ($0.0.id.uuidString, $0.0) })
            recoveryItems = rows.map { record, info in
                CleanerRecoveryRow(id: record.id.uuidString, name: record.originalURL.lastPathComponent, path: record.originalURL.path, detail: record.message + " · " + info.message, bytes: -1, canReveal: record.status == .trashed || record.status == .uncertain)
            }
        }
    }

    func restoreRecovery(_ id: String) {
        guard let entry = historyEntries[id] else { return }
        let info = service.recovery(for: entry)
        if let target = info.revealURL {
            NSWorkspace.shared.activateFileViewerSelecting([target])
        } else if let trash = try? FileManager.default.url(for: .trashDirectory, in: .userDomainMask, appropriateFor: nil, create: false) {
            NSWorkspace.shared.open(trash)
        }
        status = info.message
    }
}
