import AppKit
import SwiftUI

// Use the property wrapper when the Command Line Tools lack the SwiftUI macro plug-in.
private typealias ViewState<Value> = SwiftUI.State<Value>

enum CleanerSection: String, CaseIterable, Identifiable {
    case overview, storage, apps, recovery

    var id: Self { self }

    var title: String {
        switch self {
        case .overview: "存储概览"
        case .storage: "磁盘扫描"
        case .apps: "应用卸载"
        case .recovery: "清理记录"
        }
    }

    var symbol: String {
        switch self {
        case .overview: "internaldrive"
        case .storage: "magnifyingglass"
        case .apps: "square.grid.2x2"
        case .recovery: "clock.arrow.circlepath"
        }
    }
}

enum CleanerItemKind: String, CaseIterable, Identifiable {
    case cache, log, build, largeFile, personal, application, background, protected, other

    var id: Self { self }

    var title: String {
        switch self {
        case .cache: "缓存"
        case .log: "日志"
        case .build: "构建产物"
        case .largeFile: "大文件"
        case .personal: "个人数据"
        case .application: "应用文件"
        case .background: "后台组件"
        case .protected: "受保护"
        case .other: "其他"
        }
    }

    var symbol: String {
        switch self {
        case .cache: "square.stack.3d.up"
        case .log: "doc.text"
        case .build: "hammer"
        case .largeFile: "doc.badge.magnifyingglass"
        case .personal: "doc"
        case .application: "app.dashed"
        case .background: "gearshape"
        case .protected: "lock.shield"
        case .other: "folder"
        }
    }

    var tint: Color {
        switch self {
        case .cache, .background: .teal
        case .log, .other: .blue
        case .build, .application: .indigo
        case .largeFile, .personal: .orange
        case .protected: .secondary
        }
    }
}

struct CleanerDiskItem: Identifiable {
    let id: String
    let name: String
    let path: String
    let detail: String
    let bytes: Int64
    let kind: CleanerItemKind
    var selectable: Bool = true

    var canSelect: Bool { selectable && kind != .protected && kind != .largeFile }
}

struct CleanerAppRow: Identifiable {
    let id: String
    let name: String
    let path: String
    let detail: String
}

struct CleanerRecoveryRow: Identifiable {
    let id: String
    let name: String
    let path: String
    let detail: String
    let bytes: Int64
    var canReveal: Bool = false
}

@MainActor
struct ContentView: View {
    @ObservedObject var model: CleanerModel
    @Environment(\.colorScheme) private var colorScheme
    @ViewState private var selectedKind: CleanerItemKind?
    @ViewState private var appQuery = ""
    @ViewState private var pendingTrash: TrashConfirmation?
    @ViewState private var showsFullStatus = false

    private enum TrashConfirmation: String, Identifiable {
        case scan, application

        var id: Self { self }
    }

    private var busy: Bool { model.isScanning || model.isWorking }

    private var selectedApplication: CleanerAppRow? {
        model.applications.first { $0.id == model.selectedAppID }
    }

    private var matchingApplications: [CleanerAppRow] {
        let query = appQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return model.applications }
        return model.applications.filter {
            $0.name.localizedStandardContains(query) || $0.detail.localizedStandardContains(query)
        }
    }

    private var visibleScanItems: [CleanerDiskItem] {
        guard let selectedKind else { return model.scanItems }
        return model.scanItems.filter { $0.kind == selectedKind }
    }

    var body: some View {
        HStack(spacing: 27) {
            sidebar
                .frame(width: 179)

            VStack(spacing: 12) {
                Group {
                    switch model.selectedSection {
                    case .overview: overview
                    case .storage: storage
                    case .apps: applications
                    case .recovery: recovery
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if let status = model.status, !status.isEmpty {
                    statusBar(status)
                }
            }
        }
        .padding(.top, 43)
        .padding(.leading, 22)
        .padding(.trailing, 27)
        .padding(.bottom, 23)
        .frame(minWidth: 920, minHeight: 625)
        .background { QingyuBackdrop() }
        .tint(QingyuPalette.accent(dark: colorScheme == .dark))
        .onChange(of: model.selectedSection, initial: true) { _, section in
            if section == .apps { model.loadApplications() }
            if section == .overview { model.refreshVolume() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if model.selectedSection == .overview { model.refreshVolume() }
        }
        .alert(item: $pendingTrash, content: trashConfirmation)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 27) {
            HStack(spacing: 10) {
                QingyuBrandMark()
                Text("清屿")
                    .font(.system(size: 25, weight: .semibold))
                    .tracking(-0.6)
            }
            .padding(.horizontal, 8)

            VStack(spacing: 4) {
                ForEach(CleanerSection.allCases) { section in
                    let selected = model.selectedSection == section
                    Button {
                        model.selectedSection = section
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: section.symbol)
                                .font(.system(size: 15, weight: selected ? .semibold : .medium))
                                .frame(width: 17)
                                .accessibilityHidden(true)
                            Text(section.title)
                                .font(.system(size: 14, weight: selected ? .semibold : .medium))
                            Spacer(minLength: 0)
                            if selected {
                                Circle()
                                    .fill(QingyuPalette.accent(dark: colorScheme == .dark))
                                    .frame(width: 5, height: 5)
                                    .accessibilityHidden(true)
                            }
                        }
                        .foregroundStyle(selected ? QingyuPalette.accent(dark: colorScheme == .dark) : .primary)
                        .padding(.horizontal, 11)
                        .frame(height: 41)
                        .background {
                            if selected {
                                Capsule()
                                    .fill(QingyuPalette.jade.opacity(colorScheme == .dark ? 0.23 : 0.13))
                            }
                        }
                        .contentShape(.capsule)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.top, 22)
        .padding(.bottom, 17)
        .frame(maxHeight: .infinity, alignment: .top)
        .modifier(QingyuGlass(cornerRadius: 27, tint: QingyuPalette.jade.opacity(0.08)))
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.24 : 0.11), radius: 15, y: 6)
    }

    private var overview: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 21) {
                HStack {
                    PageHeading(title: "存储概览")
                    Spacer()
                    QingyuToolbar {
                        Button("刷新", systemImage: "arrow.clockwise") { model.refreshVolume() }
                            .buttonStyle(ChromeButtonStyle())
                            .disabled(model.isRefreshingStorage)
                            .help("重新读取存储空间")
                        Button("扫描磁盘", systemImage: "magnifyingglass") { openDiskScan() }
                            .buttonStyle(ChromeButtonStyle(prominent: true))
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    capacityCard
                    capacityCaption
                }
                HStack(spacing: 14) {
                    shortcutCard(
                        title: "分析文件夹",
                        subtitle: "查看指定目录的空间占用",
                        symbol: "folder",
                        color: QingyuPalette.jade
                    ) {
                        model.selectedSection = .storage
                        if !busy { model.scanFolder() }
                    }
                    shortcutCard(
                        title: "应用卸载",
                        subtitle: "应用本体和关联文件",
                        symbol: "square.grid.2x2",
                        color: QingyuPalette.indigo
                    ) {
                        model.selectedSection = .apps
                    }
                }
            }
            .frame(maxWidth: 940, alignment: .leading)
            .padding(.horizontal, 2)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .scrollIndicators(.hidden)
        .defaultScrollAnchor(.top)
    }

    private func openDiskScan() {
        model.selectedSection = .storage
        if !busy, model.scanItems.isEmpty { model.scan() }
    }

    private var capacityCaption: some View {
        HStack(alignment: .top, spacing: 10) {
            if let snapshot = model.storageCapacity {
                let explanation = switch snapshot.availabilitySource {
                case .importantUsage:
                    if let free = snapshot.immediatelyFreeBytes {
                        "当前空闲 " + displayBytes(free) + "。系统估算可用还可能计入可回收空间。"
                    } else {
                        "系统估算可用空间，随磁盘使用情况更新。"
                    }
                case .immediatelyFree: "当前空闲为即时读数。"
                case .unavailable: "本次只读取到了部分存储数据。"
                }
                Label("\(snapshot.scope.label) · \(explanation)", systemImage: "info.circle")
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                let time = snapshot.sampledAt.formatted(date: .omitted, time: .standard)
                Text(model.isRefreshingStorage ? "更新中 · 上次 \(time)" : "取样于 \(time)")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .fixedSize()
            } else if !model.isRefreshingStorage {
                Label("刷新可重新读取本机的存储数据。", systemImage: "info.circle")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 3)
    }

    private var capacityCard: some View {
        let snapshot = model.storageCapacity
        let capacity = snapshot?.totalBytes
        let free = snapshot?.availableBytes
        let used = snapshot?.estimatedUsedBytes
        let isEstimate = snapshot?.availabilitySource == .importantUsage
        let spaceLabel = free == nil ? "可用空间" : (isEstimate ? "系统估算可用" : "当前空闲")
        let usedLabel = isEstimate ? "估算已用" : "已用"
        return VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 2) {
                Label(spaceLabel, systemImage: "internaldrive")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(QingyuPalette.seaGlass)
                Text(free.map(displayBytes) ?? (model.isRefreshingStorage ? "正在读取…" : "暂不可用"))
                    .font(.system(size: free == nil ? 44 : 68, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .tracking(-2.8)
                    .lineLimit(1)
                    .minimumScaleFactor(0.62)
                    .foregroundStyle(.white)
            }

            if let capacity, capacity > 0, let used {
                let usedFraction = min(1, max(0, Double(used) / Double(capacity)))
                VStack(alignment: .leading, spacing: 9) {
                    GeometryReader { geometry in
                        Capsule().fill(.white.opacity(0.19))
                        Capsule()
                            .fill(
                                LinearGradient(
                                    colors: [QingyuPalette.jade, QingyuPalette.seaGlass],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .frame(width: geometry.size.width * usedFraction)
                    }
                    .frame(height: 6)
                    .accessibilityHidden(true)

                    HStack {
                        Text("\(usedLabel) \(displayBytes(used))")
                        Spacer(minLength: 8)
                        Text("总容量 \(displayBytes(capacity))")
                    }
                    .font(.system(size: 12, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.85))
                }
                .frame(maxWidth: 350)
            } else if let capacity {
                Text("总容量 \(displayBytes(capacity))")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.85))
            }
        }
        .frame(maxWidth: 445, alignment: .leading)
        .padding(.horizontal, 28)
        .padding(.vertical, 24)
        .frame(maxWidth: .infinity, minHeight: 236, alignment: .leading)
        .background {
            ZStack {
                LinearGradient(
                    colors: [
                        Color(red: 0.05, green: 0.12, blue: 0.19),
                        Color(red: 0.09, green: 0.17, blue: 0.30)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                QingyuStorageArt()
            }
        }
        .clipShape(.rect(cornerRadius: 25))
        .overlay(alignment: .trailing) {
            if let capacity, capacity > 0, let used {
                let fraction = min(1, max(0, Double(used) / Double(capacity)))
                Label("\(usedLabel) \(fraction.formatted(.percent.precision(.fractionLength(0))))", systemImage: "chart.pie")
                    .font(.system(size: 12, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .frame(height: 34)
                    .modifier(QingyuGlass(cornerRadius: 17, tint: QingyuPalette.jade.opacity(0.15), clear: true))
                    .environment(\.colorScheme, .dark)
                    .padding(.trailing, 21)
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 25)
                .strokeBorder(QingyuPalette.seaGlass.opacity(0.31))
                .allowsHitTesting(false)
        }
        .accessibilityElement(children: .combine)
    }

    private var storage: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center, spacing: 14) {
                PageHeading(
                    title: "磁盘扫描",
                    subtitle: "可清理项目需要勾选。大文件可定位到访达。"
                )
                Spacer()
                QingyuToolbar {
                    if model.isScanning {
                        Button("取消扫描", systemImage: "xmark", action: model.cancelScan)
                            .buttonStyle(ChromeButtonStyle())
                    } else {
                        Button("选择文件夹", systemImage: "folder", action: model.scanFolder)
                            .buttonStyle(ChromeButtonStyle())
                        Button("扫描", systemImage: "magnifyingglass") {
                            selectedKind = nil
                            model.scan()
                        }
                        .buttonStyle(ChromeButtonStyle(prominent: true))
                    }
                }
                .disabled(model.isWorking)
            }

            if model.isScanning {
                ProgressView()
                    .progressViewStyle(.linear)
                    .accessibilityLabel("正在扫描")
            }

            if let summary = model.scanSummary, !summary.isEmpty {
                Text(summary)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if model.scanItems.isEmpty {
                if model.isScanning {
                    EmptyPanel(
                        symbol: "magnifyingglass",
                        title: "正在扫描",
                        detail: "扫描过程中可以随时取消。"
                    )
                } else if model.scanSummary != nil {
                    EmptyPanel(
                        symbol: "checkmark.circle",
                        title: "没有可显示的项目",
                        detail: "可以选择其他文件夹查看空间占用。"
                    )
                } else {
                    EmptyPanel(
                        symbol: "internaldrive",
                        title: "准备扫描",
                        detail: "扫描常见缓存、日志和空间占用较大的文件。"
                    )
                }
            } else {
                let kinds = Set(model.scanItems.map(\.kind))
                let eligibleIDs = Set(visibleScanItems.filter(\.canSelect).map(\.id))
                let allVisibleSelected = eligibleIDs.isSubset(of: model.selectedScanIDs)
                HStack(spacing: 10) {
                    Picker("类型", selection: $selectedKind) {
                        Text("全部项目").tag(Optional<CleanerItemKind>.none)
                        ForEach(CleanerItemKind.allCases.filter { kinds.contains($0) }) { kind in
                            Text(kind.title).tag(Optional(kind))
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                    .accessibilityLabel("筛选文件类型")
                    Text("\(visibleScanItems.count) 项")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if !eligibleIDs.isEmpty {
                        Button(allVisibleSelected ? "取消选择可清理项" : "选择可清理项") {
                            if allVisibleSelected {
                                model.selectedScanIDs.subtract(eligibleIDs)
                            } else {
                                model.selectedScanIDs.formUnion(eligibleIDs)
                            }
                        }
                        .buttonStyle(ChromeButtonStyle(compact: true))
                        .disabled(busy)
                    }
                }
                diskList(visibleScanItems, selection: $model.selectedScanIDs)
                selectionFooter(
                    items: model.scanItems,
                    selection: model.selectedScanIDs,
                    action: .scan
                )
            }
        }
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: model.scanItems.map(\.kind)) { _, kinds in
            if let selectedKind, !kinds.contains(selectedKind) { self.selectedKind = nil }
        }
    }

    private var applications: some View {
        VStack(alignment: .leading, spacing: 19) {
            PageHeading(
                title: "应用卸载",
                subtitle: "核对应用及其关联文件，勾选后移入废纸篓。"
            )

            HStack(spacing: 12) {
                applicationList
                    .frame(width: 220)
                    .panelSurface(cornerRadius: 22)
                VStack(alignment: .leading, spacing: 14) {
                    if let app = selectedApplication {
                        HStack(spacing: 11) {
                            AppIcon(path: app.path, size: 44)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(app.name)
                                    .font(.system(size: 20, weight: .semibold))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Text(app.path)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .truncationMode(.middle)
                                    .lineLimit(1)
                            }
                            Spacer()
                        }
                        if model.isInspectingApplication {
                            ProgressView("正在检查关联文件…")
                                .controlSize(.small)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else {
                            appInspection
                                .id(app.id)
                        }
                    } else {
                        EmptyPanel(
                            symbol: "app.dashed",
                            title: "选择一个应用",
                            detail: "查看应用本体和可识别的关联文件。",
                            framed: false
                        )
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .panelSurface(cornerRadius: 22)
            }
        }
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var appInspection: some View {
        let report = model.inspectionReport
        let needsVendor = report?.requiresVendorUninstall == true
        let items = needsVendor ? [] : model.appItems
        let showsReportFirst = needsVendor || items.isEmpty

        return Group {
            if items.isEmpty && report == nil {
                VStack(spacing: 12) {
                    Text("尚无可显示的检查结果")
                        .font(.headline)
                    Button("重新检查", systemImage: "arrow.clockwise", action: model.recheckInspectedApp)
                        .buttonStyle(ChromeButtonStyle())
                        .disabled(busy)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if showsReportFirst, let report {
                            inspectionPanel(report, hasItems: !items.isEmpty)
                        }
                        if !items.isEmpty {
                            diskRows(items, selection: $model.selectedAppItemIDs)
                                .panelSurface(cornerRadius: 14)
                        }
                        if !showsReportFirst, let report {
                            inspectionPanel(report, hasItems: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, 2)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

                if !items.isEmpty {
                    selectionFooter(
                        items: items,
                        selection: model.selectedAppItemIDs,
                        action: .application
                    )
                }
            }
        }
    }

    private func inspectionPanel(_ report: AppInspectionReport, hasItems: Bool) -> some View {
        AppInspectionPanel(
            report: report,
            hasItems: hasItems,
            isBusy: busy,
            openTarget: model.openInspectedApp,
            recheck: model.recheckInspectedApp,
            reveal: model.revealInspectionPath
        )
    }

    private var applicationList: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField("搜索应用", text: $appQuery)
                    .textFieldStyle(.plain)
                if !appQuery.isEmpty {
                    Button {
                        appQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清除搜索")
                }
            }
            .padding(10)
            .background(.primary.opacity(0.065), in: .rect(cornerRadius: 10))

            if model.isLoadingApps {
                ProgressView("正在读取应用…")
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if matchingApplications.isEmpty {
                Text(appQuery.isEmpty ? "暂无应用" : "没有匹配的应用")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 3) {
                        ForEach(matchingApplications) { app in
                            let selected = model.selectedAppID == app.id
                            Button {
                                model.inspectApplication(app.id)
                            } label: {
                                HStack(spacing: 8) {
                                    AppIcon(path: app.path, size: 27)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(app.name)
                                            .font(.subheadline.weight(.medium))
                                            .lineLimit(1)
                                        if !app.detail.isEmpty {
                                            Text(app.detail)
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                        }
                                    }
                                    Spacer(minLength: 0)
                                }
                                .padding(8)
                                .background(
                                    selected ? QingyuPalette.jade.opacity(0.18) : .clear,
                                    in: .rect(cornerRadius: 10)
                                )
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                            .help(app.path)
                        }
                    }
                }
                .disabled(busy)
            }

            Text("\(matchingApplications.count) 个应用")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(13)
    }

    private var recovery: some View {
        VStack(alignment: .leading, spacing: 19) {
            PageHeading(
                title: "清理记录",
                subtitle: "可在废纸篓中找到仍保留的项目。右键选择「放回原处」即可恢复。"
            )
            if model.recoveryItems.isEmpty {
                EmptyPanel(
                    symbol: "clock.arrow.circlepath",
                    title: "暂无清理记录",
                    detail: "清屿会在这里记录已移入废纸篓的项目。"
                )
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(model.recoveryItems) { item in
                            HStack(spacing: 11) {
                                IconTile(symbol: "trash", tint: .teal, size: 32)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(item.name)
                                        .font(.subheadline.weight(.semibold))
                                    Text(item.path)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    if !item.detail.isEmpty {
                                        Text(item.detail)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .help(item.path)
                                Spacer()
                                Text(displayBytes(item.bytes))
                                    .font(.subheadline.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                Button("在访达中查看") {
                                    model.restoreRecovery(item.id)
                                }
                                .buttonStyle(ChromeButtonStyle(compact: true))
                                .disabled(!item.canReveal || model.isWorking)
                            }
                            .padding(14)
                            RowSeparator().padding(.horizontal, 14)
                        }
                    }
                }
                .panelSurface(cornerRadius: 22)
            }
        }
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func statusBar(_ text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: model.isWorking || model.isScanning ? "clock" : "info.circle")
                .foregroundStyle(QingyuPalette.accent(dark: colorScheme == .dark))
                .accessibilityHidden(true)
            Text(text)
                .lineLimit(2)
                .help(text)
                .frame(maxWidth: .infinity, alignment: .leading)
            if text.count > 55 {
                Button {
                    showsFullStatus.toggle()
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 16))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("查看完整状态")
                .help("查看完整状态")
                .popover(isPresented: $showsFullStatus, arrowEdge: .bottom) {
                    ScrollView {
                        Text(text)
                            .font(.callout)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(16)
                    }
                    .frame(width: 390)
                    .frame(idealHeight: 130, maxHeight: 250)
                }
            }
        }
        .foregroundStyle(.secondary)
        .font(.caption)
        .padding(.vertical, 8)
        .padding(.horizontal, 12)
        .panelSurface(cornerRadius: 13)
    }

    private func shortcutCard(
        title: String,
        subtitle: String,
        symbol: String,
        color: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    IconTile(symbol: symbol, tint: color, size: 39)
                    Spacer(minLength: 7)
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.system(size: 17, weight: .semibold))
                    Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(alignment: .bottomTrailing) {
                QingyuWake(tint: color)
                    .frame(width: 174, height: 124)
            }
            .modifier(QingyuReadingSurface(cornerRadius: 20, tint: color))
            .contentShape(.rect(cornerRadius: 20))
        }
        .buttonStyle(.plain)
    }

    private func diskList(_ items: [CleanerDiskItem], selection: Binding<Set<String>>) -> some View {
        ScrollView {
            diskRows(items, selection: selection)
        }
        .panelSurface(cornerRadius: 17)
    }

    private func diskRows(_ items: [CleanerDiskItem], selection: Binding<Set<String>>) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(items) { item in
                let isSelected = Binding(
                    get: { selection.wrappedValue.contains(item.id) },
                    set: { checked in
                        if checked {
                            selection.wrappedValue.insert(item.id)
                        } else {
                            selection.wrappedValue.remove(item.id)
                        }
                    }
                )
                DiskRow(item: item, isSelected: isSelected, allowSelection: !busy)
                if item.id != items.last?.id {
                    RowSeparator().padding(.horizontal, 12)
                }
            }
        }
    }

    private func selectionFooter(
        items: [CleanerDiskItem],
        selection: Set<String>,
        action: TrashConfirmation
    ) -> some View {
        let chosen = items.filter { $0.canSelect && selection.contains($0.id) }
        let knownBytes = chosen.reduce(Int64(0)) { $0 + max(0, $1.bytes) }
        let hasUnknownBytes = chosen.contains { $0.bytes < 0 }
        return HStack(spacing: 9) {
            Text("已选 \(chosen.count) 项")
                .font(.subheadline.weight(.medium))
            if !chosen.isEmpty {
                let bytesLabel = hasUnknownBytes
                    ? (knownBytes > 0 ? "已统计 \(displayBytes(knownBytes))" : "大小未统计")
                    : displayBytes(knownBytes)
                Text(bytesLabel)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("移入废纸篓", systemImage: "trash") {
                pendingTrash = action
            }
            .buttonStyle(ChromeButtonStyle(destructive: true))
            .disabled(chosen.isEmpty || busy)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 5)
        .panelSurface(cornerRadius: 15)
    }

    private func trashConfirmation(_ action: TrashConfirmation) -> Alert {
        let count = switch action {
        case .scan: model.scanItems.filter { $0.canSelect && model.selectedScanIDs.contains($0.id) }.count
        case .application: model.appItems.filter { $0.canSelect && model.selectedAppItemIDs.contains($0.id) }.count
        }
        return Alert(
            title: Text("将 \(count) 个项目移入废纸篓？"),
            message: Text("勾选的项目将从原位置移走。操作完成后，可在清理记录中查看结果。"),
            primaryButton: .destructive(Text("移入废纸篓")) {
                guard !busy else { return }
                switch action {
                case .scan: model.trashScanSelection()
                case .application: model.trashAppSelection()
                }
            },
            secondaryButton: .cancel(Text("取消"))
        )
    }
}

private struct AppInspectionPanel: View {
    let report: AppInspectionReport
    let hasItems: Bool
    let isBusy: Bool
    let openTarget: () -> Void
    let recheck: () -> Void
    let reveal: (URL) -> Void

    private var title: String {
        if !report.components.isEmpty { return "检测到后台组件" }
        if report.requiresVendorUninstall { return "使用应用的卸载流程" }
        if !report.preferences.isEmpty { return "应用偏好设置" }
        return "检查结果"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                IconTile(
                    symbol: report.requiresVendorUninstall ? "shield.lefthalf.filled" : "doc.text.magnifyingglass",
                    tint: report.requiresVendorUninstall ? .orange : QingyuPalette.jade,
                    size: 30
                )
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
            }

            if !report.guidance.isEmpty {
                Text(report.guidance)
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if report.requiresVendorUninstall || !hasItems || report.officialHelpURL != nil {
                HStack(spacing: 6) {
                    if report.canOpenTarget {
                        Button("在访达中显示 App", systemImage: "folder", action: openTarget)
                            .buttonStyle(ChromeButtonStyle(compact: true))
                            .disabled(isBusy)
                    }
                    if let helpURL = report.officialHelpURL {
                        Link(destination: helpURL) {
                            Label("官方支持", systemImage: "arrow.up.right")
                        }
                        .buttonStyle(ChromeButtonStyle(compact: true))
                    }
                    Button("重新检查", systemImage: "arrow.clockwise", action: recheck)
                        .buttonStyle(ChromeButtonStyle(compact: true))
                        .disabled(isBusy)
                }
            }

            if !report.locationChecks.isEmpty {
                recheckResults
            }

            if !report.components.isEmpty || !report.preferences.isEmpty {
                VStack(alignment: .leading, spacing: 9) {
                    evidenceGroup("后台组件", icon: "gearshape.2", paths: report.components)
                    evidenceGroup("偏好文件 · 仅定位", icon: "slider.horizontal.3", paths: report.preferences)
                }
            }

            if !report.notes.isEmpty {
                if hasItems {
                    DisclosureGroup("检查说明") {
                        notes
                            .padding(.top, 6)
                    }
                    .font(.subheadline.weight(.medium))
                } else {
                    notes
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(13)
        .modifier(
            QingyuReadingSurface(
                cornerRadius: 14,
                tint: report.requiresVendorUninstall ? .orange : .clear
            )
        )
    }

    private var notes: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(report.notes.enumerated()), id: \.offset) { _, note in
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var recheckResults: some View {
        let present = report.locationChecks.filter { $0.status == .present }.count
        let unreadable = report.locationChecks.filter { $0.status == .unreadable }.count
        let summary = if present == 0 && unreadable == 0 {
            "所查路径均未找到项目"
        } else if unreadable == 0 {
            "仍存在 \(present) 项"
        } else {
            "仍存在 \(present) 项，\(unreadable) 项无法读取"
        }

        return DisclosureGroup {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(report.locationChecks, id: \.url) { result in
                    evidenceRow(result.url, check: result)
                    if result.url != report.locationChecks.last?.url { RowSeparator() }
                }
            }
            .padding(.top, 5)
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Label("复查结果", systemImage: "checklist")
                    .font(.subheadline.weight(.semibold))
                Text(summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(9)
        .background(.primary.opacity(0.045), in: .rect(cornerRadius: 9))
    }

    @ViewBuilder
    private func evidenceGroup(_ title: String, icon: String, paths: [URL]) -> some View {
        if !paths.isEmpty {
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(paths, id: \.self) { url in
                        evidenceRow(url)
                        if url != paths.last {
                            RowSeparator()
                        }
                    }
                }
                .padding(.top, 5)
            } label: {
                HStack(spacing: 6) {
                    Label(title, systemImage: icon)
                        .font(.subheadline.weight(.medium))
                    Text("\(paths.count) 项")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func evidenceRow(_ url: URL, check: CleaningLocationCheck? = nil) -> some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: url.lastPathComponent)
                    .font(.caption.weight(.semibold))
                    .truncationMode(.middle)
                    .lineLimit(1)
                Text(verbatim: url.path)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .help(url.path)

            if let check {
                let status = switch check.status {
                case .present: "仍存在"
                case .missing: "未找到"
                case .unreadable: "无法读取"
                }
                Text(status)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .padding(.top, 2)
            }

            if check == nil || check?.status == .present {
                Button {
                    reveal(url)
                } label: {
                    Image(systemName: "folder")
                }
                .buttonStyle(ChromeButtonStyle(compact: true))
                .help("在访达中显示")
                .accessibilityLabel("在访达中显示 \(url.lastPathComponent)")
            }
        }
        .padding(.vertical, 6)
    }
}

private struct PageHeading: View {
    let title: String
    var subtitle: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 33, weight: .semibold))
                .tracking(-0.65)
                .accessibilityAddTraits(.isHeader)
            if let subtitle {
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct EmptyPanel: View {
    let symbol: String
    let title: String
    let detail: String
    var framed = true

    @ViewBuilder
    var body: some View {
        if framed {
            contents.panelSurface(cornerRadius: 22)
        } else {
            contents
        }
    }

    private var contents: some View {
        VStack(spacing: 11) {
            IconTile(symbol: symbol, tint: QingyuPalette.jade, size: 49)
            Text(title).font(.system(size: 17, weight: .semibold))
            Text(detail)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(alignment: .bottomTrailing) {
            QingyuWake(tint: QingyuPalette.jade)
                .frame(width: 255, height: 190)
                .opacity(0.64)
        }
    }
}

private struct IconTile: View {
    let symbol: String
    let tint: Color
    let size: CGFloat

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let original = NSColor(tint)
        let darkened = original.blended(withFraction: 0.25, of: .black) ?? original
        Image(systemName: symbol)
            .font(.system(size: size * 0.44, weight: .medium))
            .foregroundStyle(scheme == .dark ? tint : Color(nsColor: darkened))
            .frame(width: size, height: size)
            .background(tint.opacity(scheme == .dark ? 0.19 : 0.14), in: .rect(cornerRadius: size * 0.31))
            .accessibilityHidden(true)
    }
}

private struct AppIcon: View {
    let path: String
    let size: CGFloat

    var body: some View {
        Image(nsImage: NSWorkspace.shared.icon(forFile: path))
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

private struct DiskRow: View {
    let item: CleanerDiskItem
    @Binding var isSelected: Bool
    let allowSelection: Bool

    var body: some View {
        HStack(spacing: 10) {
            if item.canSelect {
                Toggle("选择 \(item.name)", isOn: $isSelected)
                    .labelsHidden()
                    .toggleStyle(.checkbox)
                    .disabled(!allowSelection)
                    .frame(width: 18)
            } else {
                Image(systemName: item.kind == .protected ? "lock" : "eye")
                    .foregroundStyle(.tertiary)
                    .font(.system(size: 11))
                    .frame(width: 18)
                    .accessibilityLabel(item.kind == .protected ? "受保护" : "仅查看")
            }
            IconTile(symbol: item.kind.symbol, tint: item.kind.tint, size: 32)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.name)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if !item.detail.isEmpty {
                    Text(item.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Text(item.path)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .help([item.detail, item.path].filter { !$0.isEmpty }.joined(separator: "\n"))
            Spacer(minLength: 5)
            VStack(alignment: .trailing, spacing: 4) {
                Text(displayBytes(item.bytes))
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.primary)
                Text(item.kind.title)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: true, vertical: false)
            if item.kind == .largeFile {
                Button(action: revealInFinder) {
                    Image(systemName: "arrow.up.forward.square")
                }
                .buttonStyle(.borderless)
                .help("在访达中显示")
                .accessibilityLabel("在访达中显示 \(item.name)")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(isSelected ? QingyuPalette.jade.opacity(0.12) : .clear)
        .contextMenu {
            Button("在访达中显示", action: revealInFinder)
            Button("复制路径") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(item.path, forType: .string)
            }
        }
    }

    private func revealInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.path)])
    }
}

private struct RowSeparator: View {
    var body: some View {
        Rectangle()
            .fill(.primary.opacity(0.085))
            .frame(height: 1)
            .accessibilityHidden(true)
    }
}

private struct QingyuToolbar<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: 9) {
                HStack(spacing: 8, content: content)
            }
        } else {
            HStack(spacing: 8, content: content)
        }
        #else
        HStack(spacing: 8, content: content)
        #endif
    }
}

private struct ChromeButtonStyle: ButtonStyle {
    var prominent = false
    var destructive = false
    var compact = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var scheme

    @ViewBuilder
    func makeBody(configuration: Configuration) -> some View {
        let accent: Color = destructive ? .red : QingyuPalette.accent(dark: scheme == .dark)
        let emphasized = prominent || destructive
        let label = configuration.label
            .font(.system(size: compact ? 12 : 13, weight: .semibold))
            .foregroundStyle(emphasized && isEnabled ? accent : .primary)
            .padding(.horizontal, compact ? 11 : 13)
            .frame(minHeight: compact ? 29 : 36)
            .opacity(isEnabled ? 1 : 0.45)
            .contentShape(.capsule)
        if compact {
            label
                .background(.primary.opacity(configuration.isPressed ? 0.13 : 0.07), in: .capsule)
        } else {
            label.modifier(
                QingyuGlass(
                    cornerRadius: 18,
                    tint: emphasized ? accent.opacity(configuration.isPressed ? 0.28 : 0.18) : .clear,
                    interactive: isEnabled
                )
            )
        }
    }
}

private extension View {
    func panelSurface(cornerRadius: CGFloat) -> some View {
        modifier(QingyuReadingSurface(cornerRadius: cornerRadius))
    }
}

private func displayBytes(_ bytes: Int64) -> String {
    guard bytes >= 0 else { return "未统计" }
    return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}
