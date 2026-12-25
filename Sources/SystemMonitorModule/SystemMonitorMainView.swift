import Observation
import SwiftUI
import SystemMonitorCore
import ToolboxCore

private enum SystemMonitorTab: String, CaseIterable, Identifiable {
    case overview = "实时监控"
    case menuBarSettings = "状态栏设置"

    var id: String { rawValue }
}

@MainActor
@Observable
private final class SystemMonitorMainUIState: ObservableObject {
    var activeTab: SystemMonitorTab = .overview
    var pendingForceQuitApp: AppUsageItem?
}

/// 主窗口「系统监控」详情页：精简概览（CPU / 内存 / 下载网速 / 芯片温度）+ 硬盘空间 + Top 占用软件排行 + 状态栏设置。
public struct SystemMonitorMainView: View {
    @Bindable var store: SystemMonitorStore
    @StateObject private var ui = SystemMonitorMainUIState()

    public init(store: SystemMonitorStore) {
        self.store = store
    }

    public var body: some View {
        @Bindable var ui = ui
        Group {
            switch ui.activeTab {
            case .overview:
                realtimeOverviewTab
            case .menuBarSettings:
                menuBarSettingsTab
            }
        }
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("", selection: $ui.activeTab) {
                    ForEach(SystemMonitorTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 220)
            }

            ToolbarItem(placement: .primaryAction) {
                Button {
                    Task { await store.refreshNow() }
                } label: {
                    Label("刷新", systemImage: "arrow.clockwise")
                }
                .help("立即采样硬件指标")
            }
        }
        .confirmationDialog(
            "确认强制退出「\(ui.pendingForceQuitApp?.name ?? "")」？",
            isPresented: Binding(
                get: { ui.pendingForceQuitApp != nil },
                set: { if !$0 { ui.pendingForceQuitApp = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("强制退出", role: .destructive) {
                if let target = ui.pendingForceQuitApp {
                    ui.pendingForceQuitApp = nil
                    store.terminateApp(target, force: true)
                }
            }
            Button("取消", role: .cancel) {
                ui.pendingForceQuitApp = nil
            }
        } message: {
            Text("强制退出会立即终止该软件及其子进程，未保存的数据可能会丢失。")
        }
    }

    // MARK: - Tab 1: 实时监控

    private var realtimeOverviewTab: some View {
        let snap = store.snapshot
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let feedback = store.lastActionError ?? store.lastActionNotice {
                    let isErr = (store.lastActionError != nil)
                    HStack(spacing: 8) {
                        Image(systemName: isErr ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .foregroundStyle(isErr ? .red : .green)
                        Text(feedback)
                            .font(.callout)
                        Spacer()
                        Button {
                            store.clearActionFeedback()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.borderless)
                    }
                    .padding(10)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill((isErr ? Color.red : Color.green).opacity(0.1))
                    )
                }

                // 顶部 4 联精简实时卡片
                LazyVGrid(columns: [
                    GridItem(.flexible(), spacing: 12),
                    GridItem(.flexible(), spacing: 12)
                ], spacing: 12) {
                    summaryCard(
                        title: "处理器 (CPU)",
                        icon: "cpu.fill",
                        tint: SystemMonitorFormatters.cpuColor(snap.cpu.totalUsage),
                        bigValue: SystemMonitorFormatters.percentOneDecimal(snap.cpu.totalUsage),
                        badge: "\(snap.cpu.coreCount) 核",
                        detail: "用户 \(SystemMonitorFormatters.percent(snap.cpu.userUsage)) · 系统 \(SystemMonitorFormatters.percent(snap.cpu.systemUsage)) · 空闲 \(SystemMonitorFormatters.percent(snap.cpu.idleUsage))"
                    )

                    summaryCard(
                        title: "内存 (Memory)",
                        icon: "memorychip.fill",
                        tint: SystemMonitorFormatters.memoryColor(snap.memory.pressure, ratio: snap.memory.usedRatio),
                        bigValue: SystemMonitorFormatters.bytesGB(snap.memory.usedBytes),
                        badge: "压力\(snap.memory.pressure.displayName)",
                        detail: "总计 \(SystemMonitorFormatters.bytesGB(snap.memory.totalBytes)) · 可用 \(SystemMonitorFormatters.bytesGB(snap.memory.availableBytes)) · 已用 \(SystemMonitorFormatters.percent(snap.memory.usedRatio))"
                    )

                    summaryCard(
                        title: "实时网速",
                        icon: "arrow.down.circle.fill",
                        tint: .blue,
                        bigValue: "↓ \(SystemMonitorFormatters.speed(snap.network.downloadBytesPerSec))",
                        badge: snap.battery.hasBattery ? (snap.battery.percent.map { "电量 \($0)%" } ?? "电池") : "接通电源",
                        detail: "当前优先展示下载速率 · 上传 ↑ \(SystemMonitorFormatters.speed(snap.network.uploadBytesPerSec))"
                    )

                    summaryCard(
                        title: "芯片温度",
                        icon: "thermometer.medium",
                        tint: SystemMonitorFormatters.tempColor(snap.thermal.primaryCelsius),
                        bigValue: SystemMonitorFormatters.celsiusDetailed(snap.thermal.primaryCelsius),
                        badge: snap.thermal.thermalLevelDescription,
                        detail: "热点 \(SystemMonitorFormatters.celsius(snap.thermal.peakCelsius)) · GPU \(SystemMonitorFormatters.celsius(snap.thermal.gpuCelsius)) · SSD \(SystemMonitorFormatters.celsius(snap.thermal.ssdCelsius))"
                    )
                }

                // 简洁硬盘占用卡（总容量 / 已使用 / 剩余可用）
                diskOverviewCard(disk: snap.disk)

                // 电池健康（MacBook 自适应显示）& 风扇转速（有风扇机型自适应显示）
                if snap.battery.hasBattery || !snap.thermal.fans.isEmpty {
                    HStack(alignment: .top, spacing: 14) {
                        if snap.battery.hasBattery {
                            batteryHealthCard(battery: snap.battery)
                        }
                        if !snap.thermal.fans.isEmpty {
                            fansCard(fans: snap.thermal.fans)
                        }
                    }
                }

                // 隔空投送快捷开关卡片
                airDropSectionCard

                // 核心主体：CPU 占用最高 & 内存占用最高 软件双列排行（支持一键退出）
                HStack(alignment: .top, spacing: 14) {
                    topCPUCard(apps: snap.topCPUApps)
                    topMemoryCard(apps: snap.topMemoryApps, totalMem: snap.memory.totalBytes)
                }
            }
            .padding(20)
        }
        .onAppear {
            store.refreshAirDropStatus()
        }
    }

    private var airDropSectionCard: some View {
        let isOn = store.airDropMode.isEnabled
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                SettingsIconBadge(
                    systemName: "airdrop",
                    color: isOn ? .blue : .gray,
                    size: 32
                )

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("隔空投送 (AirDrop)")
                            .font(.headline)
                        StatusPill(text: store.airDropMode.displayName, color: isOn ? .blue : .gray)
                    }
                    Text("开启时默认设为「所有人」，切换后会轻刷新系统 sharingd 立即生效。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if isOn {
                    Picker("", selection: Binding(
                        get: { store.airDropMode == .contactsOnly ? AirDropDiscoverableMode.contactsOnly : AirDropDiscoverableMode.everyone },
                        set: { store.setAirDropMode($0) }
                    )) {
                        Text("所有人").tag(AirDropDiscoverableMode.everyone)
                        Text("仅限联系人").tag(AirDropDiscoverableMode.contactsOnly)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 170)
                    .disabled(store.isUpdatingAirDrop)
                }

                Toggle("", isOn: Binding(
                    get: { store.airDropMode.isEnabled },
                    set: { store.setAirDropEnabled($0) }
                ))
                .toggleStyle(.switch)
                .labelsHidden()
                .disabled(store.isUpdatingAirDrop)
            }

            if let err = store.airDropError {
                Label(err, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(isOn ? Color.blue.opacity(0.28) : Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private func diskOverviewCard(disk: DiskSnapshot) -> some View {
        let ratio = disk.usedRatio
        let barColor: Color = ratio >= 0.90 ? .red : (ratio >= 0.80 ? .orange : .teal)

        return dashboardSectionCard(
            title: "硬盘空间",
            subtitle: "已使用 \(SystemMonitorFormatters.percentOneDecimal(ratio))"
        ) {
            VStack(alignment: .leading, spacing: 12) {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(Color.primary.opacity(0.08))
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(barColor.gradient)
                            .frame(width: geo.size.width * min(1.0, max(0.02, ratio)))
                    }
                }
                .frame(height: 10)

                HStack(spacing: 16) {
                    statItem(label: "总体容量", value: SystemMonitorFormatters.bytesGB(disk.totalBytes))
                    statItem(label: "已使用", value: SystemMonitorFormatters.bytesGB(disk.usedBytes), accent: barColor)
                    statItem(label: "剩余可用", value: SystemMonitorFormatters.bytesGB(disk.availableBytes))
                }
            }
        }
    }

    private func batteryHealthCard(battery: BatterySnapshot) -> some View {
        let stateText: String = {
            if battery.isCharging { return "充电中" }
            if battery.isPluggedIn { return "电源供电" }
            return "电池供电"
        }()
        let healthColor: Color = {
            guard let h = battery.healthPercent else { return .secondary }
            if h < 75 { return .red }
            if h < 85 { return .orange }
            return .green
        }()

        return dashboardSectionCard(
            title: "电池健康",
            subtitle: stateText
        ) {
            HStack(spacing: 14) {
                statItem(
                    label: "当前电量",
                    value: battery.percent.map { "\($0)%" } ?? "—",
                    accent: battery.isCharging ? .green : .primary
                )
                statItem(
                    label: "电池健康度",
                    value: battery.healthPercent.map { "\($0)%" } ?? "—",
                    accent: healthColor
                )
                statItem(
                    label: "循环次数",
                    value: battery.cycleCount.map { "\($0) 次" } ?? "—"
                )
                statItem(
                    label: "实时功率",
                    value: battery.powerWatts.map { String(format: "%+.1f W", $0) } ?? "—",
                    accent: (battery.powerWatts ?? 0) >= 0 ? .green : .primary
                )
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func fansCard(fans: [FanReading]) -> some View {
        dashboardSectionCard(
            title: "风扇转速",
            subtitle: "\(fans.count) 个物理风扇"
        ) {
            VStack(spacing: 10) {
                ForEach(fans) { fan in
                    let color: Color = fan.speedRatio >= 0.80 ? .orange : .teal
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Label(fan.name, systemImage: "fan.fill")
                                .font(.callout.weight(.medium))
                            Spacer()
                            Text("\(Int(fan.currentRPM.rounded())) RPM")
                                .font(.callout.weight(.semibold).monospacedDigit())
                                .foregroundStyle(color)
                            if fan.maxRPM > 0 {
                                Text("/ \(Int(fan.maxRPM.rounded()))")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                RoundedRectangle(cornerRadius: 3)
                                    .fill(Color.primary.opacity(0.08))
                                RoundedRectangle(cornerRadius: 3)
                                    .fill(color.gradient)
                                    .frame(width: geo.size.width * max(0.04, fan.speedRatio))
                            }
                        }
                        .frame(height: 6)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func topCPUCard(apps: [AppUsageItem]) -> some View {
        let peak = max(20.0, apps.first?.cpuPercent ?? 100.0)
        return dashboardSectionCard(
            title: "CPU 占用最高",
            subtitle: "点右侧 … 可退出"
        ) {
            if apps.isEmpty {
                Text("当前无显著 CPU 占用软件")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 12)
            } else {
                VStack(spacing: 10) {
                    ForEach(apps) { app in
                        AppUsageRowView(
                            item: app,
                            valueText: String(format: "%.1f%%", app.cpuPercent),
                            fillRatio: app.cpuPercent / peak,
                            barColor: SystemMonitorFormatters.cpuColor(min(1.0, app.cpuPercent / 100.0)),
                            onQuit: { store.terminateApp(app, force: false) },
                            onRequestForceQuit: { ui.pendingForceQuitApp = app }
                        )
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func topMemoryCard(apps: [AppUsageItem], totalMem: UInt64) -> some View {
        let peak = Double(max(1, apps.first?.memoryBytes ?? totalMem))
        return dashboardSectionCard(
            title: "内存占用最高",
            subtitle: "物理内存足迹"
        ) {
            if apps.isEmpty {
                Text("正在采样进程内存…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 12)
            } else {
                VStack(spacing: 10) {
                    ForEach(apps) { app in
                        AppUsageRowView(
                            item: app,
                            valueText: SystemMonitorFormatters.bytesGB(app.memoryBytes),
                            fillRatio: Double(app.memoryBytes) / peak,
                            barColor: .purple,
                            onQuit: { store.terminateApp(app, force: false) },
                            onRequestForceQuit: { ui.pendingForceQuitApp = app }
                        )
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func summaryCard(
        title: String,
        icon: String,
        tint: Color,
        bigValue: String,
        badge: String,
        detail: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                SettingsIconBadge(systemName: icon, color: tint, size: 24)
                Text(title)
                    .font(.callout.weight(.semibold))
                Spacer()
                StatusPill(text: badge, color: tint)
            }

            Text(bigValue)
                .font(.system(size: 26, weight: .bold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)

            Text(detail)
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private func dashboardSectionCard<Content: View>(
        title: String,
        subtitle: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                Text(subtitle)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            content()
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private func statItem(label: String, value: String, accent: Color = .primary) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption2).foregroundStyle(.secondary)
            Text(value)
                .font(.title3.weight(.semibold).monospacedDigit())
                .foregroundStyle(accent)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Tab 2: 顶部状态栏设置

    private var menuBarSettingsTab: some View {
        Form {
            Section {
                HStack {
                    Text("实时预览")
                        .foregroundStyle(.secondary)
                    Spacer()
                    SystemMonitorMenuBarLabel(store: store, colabActiveCount: 0, colabWarning: false)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.primary.opacity(0.07))
                        )
                }
                .padding(.vertical, 4)
            } header: {
                Text("顶部状态栏效果")
            } footer: {
                Text("默认显示 CPU、内存与下载网速；当有活跃 Colab 会话时，右侧会自动附带 ⚡ 闪电标识。")
            }

            Section("显示内容") {
                Toggle("在顶部状态栏显示硬件状态", isOn: Binding(
                    get: { store.settings.showInMenuBar },
                    set: { val in store.updateSettings { $0.showInMenuBar = val } }
                ))

                Picker("显示样式", selection: Binding(
                    get: { store.settings.menuBarStyle },
                    set: { val in store.updateSettings { $0.menuBarStyle = val } }
                )) {
                    ForEach(MenuBarDisplayStyle.allCases) { style in
                        Text(style.displayName).tag(style)
                    }
                }
                .disabled(!store.settings.showInMenuBar)

                Toggle("显示 CPU 占用率", isOn: Binding(
                    get: { store.settings.showCPU },
                    set: { val in store.updateSettings { $0.showCPU = val } }
                ))
                .disabled(!store.settings.showInMenuBar)

                Toggle("显示内存占用率", isOn: Binding(
                    get: { store.settings.showMemory },
                    set: { val in store.updateSettings { $0.showMemory = val } }
                ))
                .disabled(!store.settings.showInMenuBar)

                Toggle("显示实时网速 (↑/↓)", isOn: Binding(
                    get: { store.settings.showNetwork },
                    set: { val in store.updateSettings { $0.showNetwork = val } }
                ))
                .disabled(!store.settings.showInMenuBar)

                Toggle("显示芯片温度 (°C)", isOn: Binding(
                    get: { store.settings.showTemperature },
                    set: { val in store.updateSettings { $0.showTemperature = val } }
                ))
                .disabled(!store.settings.showInMenuBar)
            }

            Section {
                Picker("采集刷新频率", selection: Binding(
                    get: { store.settings.refreshIntervalSeconds },
                    set: { val in store.updateSettings { $0.refreshIntervalSeconds = val } }
                )) {
                    Text("每秒 1 次（最流畅）").tag(1.0)
                    Text("每 2 秒 1 次（均衡推荐）").tag(2.0)
                    Text("每 5 秒 1 次（极致省电）").tag(5.0)
                }
            } header: {
                Text("性能与功耗")
            } footer: {
                Text("全部指标与软件排行均通过 macOS 原生 Mach / libproc / IOKit C 接口直读，不启动任何外部子进程，极低资源消耗。")
            }
        }
        .formStyle(.grouped)
    }
}
