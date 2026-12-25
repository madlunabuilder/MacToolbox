import Foundation
import Observation
import ToolboxCore

/// 系统监控响应式状态中心（@MainActor + @Observable）。
/// 性能特性：
/// - 固定 60 点环形历史缓冲，内存零持续增长；
/// - 全部原生 C/Mach/IOKit 采集跑在后台 actor，主线程仅接收值类型快照；
/// - 停用模块时自动停止定时采样，零 CPU 唤醒。
@MainActor
@Observable
public final class SystemMonitorStore {
    public static let historyCapacity = 60

    public private(set) var snapshot: SystemMetricsSnapshot = .empty
    public private(set) var cpuHistory: [Double] = []
    public private(set) var memoryHistory: [Double] = []
    public private(set) var temperatureHistory: [Double] = []
    public private(set) var settings: SystemMonitorSettings
    public private(set) var isRunning: Bool = false

    // 隔空投送（AirDrop）快捷控制状态
    public private(set) var airDropMode: AirDropDiscoverableMode = .off
    public private(set) var preferredAirDropOnMode: AirDropDiscoverableMode = .everyone
    public private(set) var isUpdatingAirDrop: Bool = false
    public private(set) var airDropError: String?

    // 进程退出操作反馈
    public private(set) var lastActionNotice: String?
    public private(set) var lastActionError: String?

    private let sampler: NativeMetricsSampler
    private let settingsStore: SystemMonitorSettingsStore
    private let airDropService: AirDropService?
    private var pollingTask: Task<Void, Never>?

    public init(
        processHost: ProcessHost? = nil,
        sampler: NativeMetricsSampler = NativeMetricsSampler(),
        settingsStore: SystemMonitorSettingsStore = SystemMonitorSettingsStore()
    ) {
        self.sampler = sampler
        self.settingsStore = settingsStore
        self.airDropService = processHost.map { AirDropService(processHost: $0) }
        self.settings = settingsStore.load()
        self.airDropMode = AirDropService.readCurrentMode()
        if self.airDropMode.isEnabled {
            self.preferredAirDropOnMode = self.airDropMode
        }
    }

    public func start() {
        guard pollingTask == nil else { return }
        isRunning = true
        refreshAirDropStatus()

        pollingTask = Task { [weak self] in
            guard let self else { return }
            // 首次基线采集 + 200ms 快速差分，启动瞬间即可看到真实 CPU 占用
            _ = await self.sampler.sample()
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            await self.captureOnce()

            while !Task.isCancelled {
                let interval = max(1.0, min(10.0, self.settings.refreshIntervalSeconds))
                try? await Task.sleep(for: .seconds(interval))
                guard !Task.isCancelled else { break }
                await self.captureOnce()
            }
        }
    }

    public func stop() {
        pollingTask?.cancel()
        pollingTask = nil
        isRunning = false
    }

    public func refreshNow() async {
        refreshAirDropStatus()
        await captureOnce()
    }

    public func refreshAirDropStatus() {
        guard !isUpdatingAirDrop else { return }
        let current = AirDropService.readCurrentMode()
        airDropMode = current
        if current.isEnabled {
            preferredAirDropOnMode = current
        }
    }

    /// 开关隔空投送：开启时默认切到「所有人」（或用户当前选中的开启档位），关闭切到 Off。
    public func setAirDropEnabled(_ enabled: Bool) {
        let target: AirDropDiscoverableMode = enabled ? preferredAirDropOnMode : .off
        setAirDropMode(target)
    }

    /// 明确切换隔空投送模式（所有人 / 仅限联系人 / 关闭）。
    public func setAirDropMode(_ mode: AirDropDiscoverableMode) {
        guard !isUpdatingAirDrop, let service = airDropService else { return }
        if mode.isEnabled {
            preferredAirDropOnMode = mode
        }
        let previous = airDropMode
        airDropMode = mode
        airDropError = nil
        isUpdatingAirDrop = true

        Task { [weak self] in
            guard let self else { return }
            do {
                try await service.setMode(mode)
                self.airDropMode = AirDropService.readCurrentMode()
                if self.airDropMode.isEnabled {
                    self.preferredAirDropOnMode = self.airDropMode
                }
            } catch {
                self.airDropMode = previous
                self.airDropError = error.localizedDescription
            }
            self.isUpdatingAirDrop = false
        }
    }

    public func updateSettings(_ transform: (inout SystemMonitorSettings) -> Void) {
        transform(&settings)
        settings.refreshIntervalSeconds = max(1.0, min(10.0, settings.refreshIntervalSeconds))
        settingsStore.save(settings)
    }

    /// 优雅退出或强制退出占用资源过高的软件，并在 350ms 后立即刷新列表。
    public func terminateApp(_ item: AppUsageItem, force: Bool) {
        lastActionError = nil
        lastActionNotice = nil
        do {
            try ProcessTerminator.terminate(item, force: force)
            lastActionNotice = force ? "已强制退出「\(item.name)」" : "已向「\(item.name)」发送退出请求"
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(350))
                await self?.captureOnce()
            }
        } catch {
            lastActionError = error.localizedDescription
        }
    }

    public func clearActionFeedback() {
        lastActionNotice = nil
        lastActionError = nil
    }

    private func captureOnce() async {
        let next = await sampler.sample()
        snapshot = next
        appendHistory(&cpuHistory, value: next.cpu.totalUsage)
        appendHistory(&memoryHistory, value: next.memory.usedRatio)
        if let temp = next.thermal.primaryCelsius {
            appendHistory(&temperatureHistory, value: temp)
        }
    }

    private func appendHistory(_ array: inout [Double], value: Double) {
        array.append(value)
        if array.count > Self.historyCapacity {
            array.removeFirst(array.count - Self.historyCapacity)
        }
    }
}
