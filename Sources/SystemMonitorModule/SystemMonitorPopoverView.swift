import Observation
import SwiftUI
import SystemMonitorCore
import ToolboxCore

private enum PopoverRankMode: String, CaseIterable, Identifiable {
    case memory = "内存最高"
    case cpu = "CPU 最高"

    var id: String { rawValue }
}

@MainActor
@Observable
private final class SystemMonitorPopoverUIState: ObservableObject {
    var rankMode: PopoverRankMode = .memory
    var pendingForceQuitApp: AppUsageItem?
}

/// 菜单栏 Popover 内的「系统监控」控制中心风格面板（宽 340pt）。
public struct SystemMonitorPopoverView: View {
    @Bindable var store: SystemMonitorStore
    let openMainWindow: @MainActor () -> Void

    @StateObject private var ui = SystemMonitorPopoverUIState()

    public init(store: SystemMonitorStore, openMainWindow: @escaping @MainActor () -> Void) {
        self.store = store
        self.openMainWindow = openMainWindow
    }

    public var body: some View {
        @Bindable var ui = ui
        let snap = store.snapshot
        VStack(alignment: .leading, spacing: 11) {
            headerBar(snap: snap)
            heroRingsCard(snap: snap)
            airDropControlCard
            diskUsageCard(snap: snap)
            topAppsCard(snap: snap, rankMode: $ui.rankMode)
            networkAndBatteryFooterCard(snap: snap)
        }
        .padding(14)
        .frame(width: 340)
        .onAppear {
            store.refreshAirDropStatus()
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
            Text("强制退出会立即终止该软件的所有相关进程，未保存的数据可能会丢失。")
        }
    }

    private func headerBar(snap: SystemMetricsSnapshot) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text("系统监控")
                    .font(.headline)
                Text("\(snap.cpu.coreCount) 核 · \(SystemMonitorFormatters.bytesGB(snap.memory.totalBytes)) 内存")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                Task { await store.refreshNow() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .help("立即采样")
        }
    }

    private func heroRingsCard(snap: SystemMetricsSnapshot) -> some View {
        let cpuRatio = snap.cpu.totalUsage
        let memRatio = snap.memory.usedRatio
        let temp = snap.thermal.primaryCelsius
        let tempProgress = temp.map { min(1.0, max(0.05, ($0 - 25.0) / 75.0)) } ?? 0.2

        return HStack(spacing: 8) {
            CircularMetricRing(
                title: "CPU",
                valueText: SystemMonitorFormatters.percent(cpuRatio),
                subtitle: "用户 \(SystemMonitorFormatters.percent(snap.cpu.userUsage))",
                progress: cpuRatio,
                gradientColors: [SystemMonitorFormatters.cpuColor(cpuRatio), .blue],
                diameter: 74
            )

            CircularMetricRing(
                title: "内存",
                valueText: SystemMonitorFormatters.percent(memRatio),
                subtitle: SystemMonitorFormatters.bytesGB(snap.memory.usedBytes),
                progress: memRatio,
                gradientColors: [SystemMonitorFormatters.memoryColor(snap.memory.pressure, ratio: memRatio), .pink],
                diameter: 74
            )

            CircularMetricRing(
                title: "芯片温度",
                valueText: SystemMonitorFormatters.celsiusShort(temp),
                subtitle: snap.thermal.thermalLevelDescription,
                progress: tempProgress,
                gradientColors: [SystemMonitorFormatters.tempColor(temp), .orange],
                diameter: 74
            )
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 8)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
    }

    private var airDropControlCard: some View {
        let isOn = store.airDropMode.isEnabled
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                SettingsIconBadge(
                    systemName: "airdrop",
                    color: isOn ? .blue : .gray,
                    size: 28
                )

                VStack(alignment: .leading, spacing: 1) {
                    Text("隔空投送")
                        .font(.callout.weight(.semibold))
                    Text(store.airDropMode.displayName)
                        .font(.caption2)
                        .foregroundStyle(isOn ? Color.blue : Color.secondary)
                }

                Spacer()

                if isOn {
                    Button {
                        let next: AirDropDiscoverableMode = (store.airDropMode == .everyone) ? .contactsOnly : .everyone
                        store.setAirDropMode(next)
                    } label: {
                        Text(store.airDropMode == .everyone ? "切仅联系人" : "切所有人")
                            .font(.caption2)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(store.isUpdatingAirDrop)
                }

                Toggle("", isOn: Binding(
                    get: { store.airDropMode.isEnabled },
                    set: { store.setAirDropEnabled($0) }
                ))
                .toggleStyle(.switch)
                .labelsHidden()
                .controlSize(.small)
                .disabled(store.isUpdatingAirDrop)
            }

            if let err = store.airDropError {
                Text(err)
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .lineLimit(2)
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isOn ? Color.blue.opacity(0.08) : Color.primary.opacity(0.05))
        )
    }

    private func diskUsageCard(snap: SystemMetricsSnapshot) -> some View {
        let disk = snap.disk
        let ratio = disk.usedRatio
        let barColor: Color = ratio >= 0.90 ? .red : (ratio >= 0.80 ? .orange : .teal)

        return VStack(alignment: .leading, spacing: 7) {
            HStack {
                Label("硬盘空间", systemImage: "internaldrive")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("已用 \(SystemMonitorFormatters.percent(ratio))")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(barColor)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Color.primary.opacity(0.08))
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(barColor.gradient)
                        .frame(width: geo.size.width * min(1.0, max(0.02, ratio)))
                }
            }
            .frame(height: 7)

            HStack {
                Text("总计 \(SystemMonitorFormatters.bytesGB(disk.totalBytes))")
                Spacer()
                Text("已用 \(SystemMonitorFormatters.bytesGB(disk.usedBytes))")
                Spacer()
                Text("剩余 \(SystemMonitorFormatters.bytesGB(disk.availableBytes))")
            }
            .font(.caption2)
            .monospacedDigit()
            .foregroundStyle(.secondary)
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
    }

    private func topAppsCard(snap: SystemMetricsSnapshot, rankMode: Binding<PopoverRankMode>) -> some View {
        let mode = rankMode.wrappedValue
        let list = Array((mode == .memory ? snap.topMemoryApps : snap.topCPUApps).prefix(4))
        let maxMem = Double(max(1, snap.topMemoryApps.first?.memoryBytes ?? 1))
        let maxCPU = max(10.0, snap.topCPUApps.first?.cpuPercent ?? 100.0)

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("软件占用排行")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Picker("", selection: rankMode) {
                    ForEach(PopoverRankMode.allCases) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .controlSize(.mini)
                .frame(width: 136)
            }

            if list.isEmpty {
                Text("正在采样进程占用…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            } else {
                VStack(spacing: 7) {
                    ForEach(list) { app in
                        if mode == .memory {
                            AppUsageRowView(
                                item: app,
                                valueText: SystemMonitorFormatters.bytesGB(app.memoryBytes),
                                fillRatio: Double(app.memoryBytes) / maxMem,
                                barColor: .purple,
                                compact: true,
                                onQuit: { store.terminateApp(app, force: false) },
                                onRequestForceQuit: { ui.pendingForceQuitApp = app }
                            )
                        } else {
                            AppUsageRowView(
                                item: app,
                                valueText: String(format: "%.1f%%", app.cpuPercent),
                                fillRatio: app.cpuPercent / maxCPU,
                                barColor: SystemMonitorFormatters.cpuColor(min(1.0, app.cpuPercent / 100.0)),
                                compact: true,
                                onQuit: { store.terminateApp(app, force: false) },
                                onRequestForceQuit: { ui.pendingForceQuitApp = app }
                            )
                        }
                    }
                }
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
    }

    private func networkAndBatteryFooterCard(snap: SystemMetricsSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.down").font(.system(size: 9, weight: .bold)).foregroundStyle(.blue)
                    Text(SystemMonitorFormatters.speed(snap.network.downloadBytesPerSec))
                        .foregroundStyle(.primary)
                }
                HStack(spacing: 4) {
                    Image(systemName: "arrow.up").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
                    Text(SystemMonitorFormatters.speed(snap.network.uploadBytesPerSec))
                }
                Spacer(minLength: 4)
                if let fan = snap.thermal.fans.first {
                    Label("\(Int(fan.currentRPM.rounded())) RPM", systemImage: "fan.fill")
                }
            }

            if snap.battery.hasBattery {
                Divider()
                HStack(spacing: 10) {
                    if let pct = snap.battery.percent {
                        Label("\(pct)%", systemImage: snap.battery.isCharging ? "battery.100.bolt" : "battery.75")
                            .foregroundStyle(.primary)
                    }
                    if let health = snap.battery.healthPercent {
                        Text("健康 \(health)%")
                            .foregroundStyle(health < 80 ? .orange : .secondary)
                    }
                    if let cycles = snap.battery.cycleCount {
                        Text("\(cycles) 次循环")
                    }
                    Spacer(minLength: 2)
                    if let watts = snap.battery.powerWatts {
                        Text(String(format: "%+.1fW", watts))
                            .foregroundStyle(watts >= 0 ? .green : .secondary)
                    }
                }
            }
        }
        .font(.caption2)
        .monospacedDigit()
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
    }
}
