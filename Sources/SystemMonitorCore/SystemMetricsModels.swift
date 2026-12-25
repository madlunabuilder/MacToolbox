import Foundation

/// 内存压力等级（对应 macOS 活动监视器绿/黄/红）。
public enum MemoryPressureLevel: String, Codable, Sendable, Equatable {
    case nominal
    case warning
    case critical

    public var displayName: String {
        switch self {
        case .nominal: return "正常"
        case .warning: return "偏高"
        case .critical: return "紧张"
        }
    }
}

/// CPU 实时快照。
public struct CPUSnapshot: Sendable, Equatable {
    public let totalUsage: Double       // 0.0 ... 1.0
    public let userUsage: Double        // 0.0 ... 1.0
    public let systemUsage: Double      // 0.0 ... 1.0
    public let idleUsage: Double        // 0.0 ... 1.0
    public let perCoreUsage: [Double]   // 每颗逻辑核心 0.0 ... 1.0
    public let coreCount: Int
    public let loadAvg1m: Double
    public let loadAvg5m: Double
    public let loadAvg15m: Double

    public static let empty = CPUSnapshot(
        totalUsage: 0, userUsage: 0, systemUsage: 0, idleUsage: 1,
        perCoreUsage: [], coreCount: ProcessInfo.processInfo.processorCount,
        loadAvg1m: 0, loadAvg5m: 0, loadAvg15m: 0
    )

    public init(
        totalUsage: Double,
        userUsage: Double,
        systemUsage: Double,
        idleUsage: Double,
        perCoreUsage: [Double],
        coreCount: Int,
        loadAvg1m: Double,
        loadAvg5m: Double,
        loadAvg15m: Double
    ) {
        self.totalUsage = totalUsage
        self.userUsage = userUsage
        self.systemUsage = systemUsage
        self.idleUsage = idleUsage
        self.perCoreUsage = perCoreUsage
        self.coreCount = coreCount
        self.loadAvg1m = loadAvg1m
        self.loadAvg5m = loadAvg5m
        self.loadAvg15m = loadAvg15m
    }
}

/// 内存实时快照（与 macOS 活动监视器口径对齐）。
public struct MemorySnapshot: Sendable, Equatable {
    public let totalBytes: UInt64
    public let usedBytes: UInt64
    public let appBytes: UInt64
    public let wiredBytes: UInt64
    public let compressedBytes: UInt64
    public let cachedFilesBytes: UInt64
    public let availableBytes: UInt64
    public let swapUsedBytes: UInt64
    public let swapTotalBytes: UInt64
    public let pressure: MemoryPressureLevel

    public var usedRatio: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1.0, max(0.0, Double(usedBytes) / Double(totalBytes)))
    }

    public static let empty = MemorySnapshot(
        totalBytes: ProcessInfo.processInfo.physicalMemory,
        usedBytes: 0, appBytes: 0, wiredBytes: 0, compressedBytes: 0,
        cachedFilesBytes: 0, availableBytes: ProcessInfo.processInfo.physicalMemory,
        swapUsedBytes: 0, swapTotalBytes: 0, pressure: .nominal
    )

    public init(
        totalBytes: UInt64,
        usedBytes: UInt64,
        appBytes: UInt64,
        wiredBytes: UInt64,
        compressedBytes: UInt64,
        cachedFilesBytes: UInt64,
        availableBytes: UInt64,
        swapUsedBytes: UInt64,
        swapTotalBytes: UInt64,
        pressure: MemoryPressureLevel
    ) {
        self.totalBytes = totalBytes
        self.usedBytes = usedBytes
        self.appBytes = appBytes
        self.wiredBytes = wiredBytes
        self.compressedBytes = compressedBytes
        self.cachedFilesBytes = cachedFilesBytes
        self.availableBytes = availableBytes
        self.swapUsedBytes = swapUsedBytes
        self.swapTotalBytes = swapTotalBytes
        self.pressure = pressure
    }
}

/// 温度传感器分类。
public enum ThermalSensorCategory: String, Sendable, CaseIterable, Identifiable {
    case cpuSoC = "芯片核心 (SoC)"
    case gpu = "GPU / 次级核心"
    case storage = "固态硬盘 (SSD)"
    case battery = "电池"
    case system = "主板与供电"

    public var id: String { rawValue }
}

/// 单个硬件温度传感器读数。
public struct ThermalSensorReading: Identifiable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let category: ThermalSensorCategory
    public let celsius: Double

    public init(id: String, name: String, category: ThermalSensorCategory, celsius: Double) {
        self.id = id
        self.name = name
        self.category = category
        self.celsius = celsius
    }
}

/// 单个物理风扇转速读数。
public struct FanReading: Identifiable, Sendable, Equatable {
    public let id: String
    public let index: Int
    public let name: String
    public let currentRPM: Double
    public let minRPM: Double
    public let maxRPM: Double

    /// 当前转速在 [minRPM, maxRPM] 中的相对比例（0...1）。
    public var speedRatio: Double {
        guard maxRPM > minRPM else {
            return maxRPM > 0 ? min(1.0, max(0.0, currentRPM / maxRPM)) : 0
        }
        return min(1.0, max(0.0, (currentRPM - minRPM) / (maxRPM - minRPM)))
    }

    public init(id: String, index: Int, name: String, currentRPM: Double, minRPM: Double, maxRPM: Double) {
        self.id = id
        self.index = index
        self.name = name
        self.currentRPM = currentRPM
        self.minRPM = minRPM
        self.maxRPM = maxRPM
    }
}

/// 温度与散热快照。
public struct ThermalSnapshot: Sendable, Equatable {
    /// 主温度（优先取 CPU/SoC 芯片均温，无则取全体有效传感器均温）。
    public let primaryCelsius: Double?
    /// 最高热点温度。
    public let peakCelsius: Double?
    /// GPU / 次级核心均温。
    public let gpuCelsius: Double?
    /// SSD 均温。
    public let ssdCelsius: Double?
    /// 系统热状态。
    public let thermalState: ProcessInfo.ThermalState
    /// 全部有效传感器读数（按温度降序）。
    public let sensors: [ThermalSensorReading]
    /// 物理风扇列表（无风扇机型为空）。
    public let fans: [FanReading]

    public static let empty = ThermalSnapshot(
        primaryCelsius: nil,
        peakCelsius: nil,
        gpuCelsius: nil,
        ssdCelsius: nil,
        thermalState: .nominal,
        sensors: [],
        fans: []
    )

    public var thermalLevelDescription: String {
        if let temp = primaryCelsius {
            if temp >= 85 { return "过热" }
            if temp >= 72 { return "较热" }
            if temp >= 55 { return "偏温" }
            return "凉爽"
        }
        switch thermalState {
        case .nominal: return "凉爽"
        case .fair: return "偏温"
        case .serious: return "较热"
        case .critical: return "过热"
        @unknown default: return "正常"
        }
    }

    public init(
        primaryCelsius: Double?,
        peakCelsius: Double?,
        gpuCelsius: Double?,
        ssdCelsius: Double?,
        thermalState: ProcessInfo.ThermalState,
        sensors: [ThermalSensorReading],
        fans: [FanReading] = []
    ) {
        self.primaryCelsius = primaryCelsius
        self.peakCelsius = peakCelsius
        self.gpuCelsius = gpuCelsius
        self.ssdCelsius = ssdCelsius
        self.thermalState = thermalState
        self.sensors = sensors
        self.fans = fans
    }
}

/// 实时网络速率快照。
public struct NetworkSnapshot: Sendable, Equatable {
    public let downloadBytesPerSec: Double
    public let uploadBytesPerSec: Double

    public static let empty = NetworkSnapshot(downloadBytesPerSec: 0, uploadBytesPerSec: 0)

    public init(downloadBytesPerSec: Double, uploadBytesPerSec: Double) {
        self.downloadBytesPerSec = downloadBytesPerSec
        self.uploadBytesPerSec = uploadBytesPerSec
    }
}

/// 启动卷磁盘空间快照。
public struct DiskSnapshot: Sendable, Equatable {
    public let totalBytes: UInt64
    public let availableBytes: UInt64

    public var usedBytes: UInt64 {
        totalBytes >= availableBytes ? (totalBytes - availableBytes) : 0
    }

    public var usedRatio: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1.0, max(0.0, Double(usedBytes) / Double(totalBytes)))
    }

    public static let empty = DiskSnapshot(totalBytes: 0, availableBytes: 0)

    public init(totalBytes: UInt64, availableBytes: UInt64) {
        self.totalBytes = totalBytes
        self.availableBytes = availableBytes
    }
}

/// 电池状态与健康度快照（仅带内置电池的 MacBook 生效；台式 Mac 上 hasBattery = false）。
public struct BatterySnapshot: Sendable, Equatable {
    public let hasBattery: Bool
    public let percent: Int?
    public let isCharging: Bool
    public let isPluggedIn: Bool
    /// 电池健康度百分比（0...100，当前最大容量 / 出厂设计容量）。
    public let healthPercent: Int?
    /// 充放电循环次数。
    public let cycleCount: Int?
    /// 实时充放电功率（瓦特 W；正值为充电功率，负值为放电功耗）。
    public let powerWatts: Double?
    /// 电池温度（°C）。
    public let temperatureCelsius: Double?

    public static let empty = BatterySnapshot(
        hasBattery: false,
        percent: nil,
        isCharging: false,
        isPluggedIn: true,
        healthPercent: nil,
        cycleCount: nil,
        powerWatts: nil,
        temperatureCelsius: nil
    )

    public init(
        hasBattery: Bool,
        percent: Int?,
        isCharging: Bool,
        isPluggedIn: Bool,
        healthPercent: Int? = nil,
        cycleCount: Int? = nil,
        powerWatts: Double? = nil,
        temperatureCelsius: Double? = nil
    ) {
        self.hasBattery = hasBattery
        self.percent = percent
        self.isCharging = isCharging
        self.isPluggedIn = isPluggedIn
        self.healthPercent = healthPercent
        self.cycleCount = cycleCount
        self.powerWatts = powerWatts
        self.temperatureCelsius = temperatureCelsius
    }
}

/// 聚合后的单个软件（含其所有 Helper / Renderer 子进程）资源占用条目。
public struct AppUsageItem: Identifiable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let appBundlePath: String?
    /// 活动监视器同口径 CPU 占比（百分比数值，如 36.4 表示 36.4%，多核场景可超过 100%）。
    public let cpuPercent: Double
    /// 聚合后的真实物理内存足迹（ri_phys_footprint）。
    public let memoryBytes: UInt64
    /// 聚合包含的进程数。
    public let processCount: Int
    /// 聚合包含的进程 PID 列表（用于优雅退出 / 强制退出）。
    public let pids: [pid_t]

    public init(
        id: String,
        name: String,
        appBundlePath: String?,
        cpuPercent: Double,
        memoryBytes: UInt64,
        processCount: Int,
        pids: [pid_t] = []
    ) {
        self.id = id
        self.name = name
        self.appBundlePath = appBundlePath
        self.cpuPercent = cpuPercent
        self.memoryBytes = memoryBytes
        self.processCount = processCount
        self.pids = pids
    }
}

/// 聚合系统监控快照。
public struct SystemMetricsSnapshot: Sendable, Equatable {
    public let cpu: CPUSnapshot
    public let memory: MemorySnapshot
    public let thermal: ThermalSnapshot
    public let network: NetworkSnapshot
    public let disk: DiskSnapshot
    public let battery: BatterySnapshot
    public let topCPUApps: [AppUsageItem]
    public let topMemoryApps: [AppUsageItem]
    public let timestamp: Date

    public static let empty = SystemMetricsSnapshot(
        cpu: .empty,
        memory: .empty,
        thermal: .empty,
        network: .empty,
        disk: .empty,
        battery: .empty,
        topCPUApps: [],
        topMemoryApps: [],
        timestamp: Date()
    )

    public init(
        cpu: CPUSnapshot,
        memory: MemorySnapshot,
        thermal: ThermalSnapshot,
        network: NetworkSnapshot,
        disk: DiskSnapshot,
        battery: BatterySnapshot,
        topCPUApps: [AppUsageItem] = [],
        topMemoryApps: [AppUsageItem] = [],
        timestamp: Date
    ) {
        self.cpu = cpu
        self.memory = memory
        self.thermal = thermal
        self.network = network
        self.disk = disk
        self.battery = battery
        self.topCPUApps = topCPUApps
        self.topMemoryApps = topMemoryApps
        self.timestamp = timestamp
    }
}

/// 顶部状态栏显示风格。
public enum MenuBarDisplayStyle: String, Codable, Sendable, CaseIterable, Identifiable {
    case compactTwoLine
    case singleLine

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .compactTwoLine: return "双行紧凑仪表（省空间，推荐）"
        case .singleLine: return "单行文字"
        }
    }
}

/// 系统监控设置（持久化到 ~/Library/Application Support/MacToolbox/system-monitor.json）。
public struct SystemMonitorSettings: Codable, Sendable, Equatable {
    public static let currentSchemaVersion = 2

    public var schemaVersion: Int
    public var showInMenuBar: Bool
    public var menuBarStyle: MenuBarDisplayStyle
    public var showCPU: Bool
    public var showMemory: Bool
    public var showTemperature: Bool
    public var showNetwork: Bool
    public var refreshIntervalSeconds: Double

    public init(
        schemaVersion: Int = SystemMonitorSettings.currentSchemaVersion,
        showInMenuBar: Bool = true,
        menuBarStyle: MenuBarDisplayStyle = .compactTwoLine,
        showCPU: Bool = true,
        showMemory: Bool = true,
        showTemperature: Bool = false,
        showNetwork: Bool = true,
        refreshIntervalSeconds: Double = 2.0
    ) {
        self.schemaVersion = schemaVersion
        self.showInMenuBar = showInMenuBar
        self.menuBarStyle = menuBarStyle
        self.showCPU = showCPU
        self.showMemory = showMemory
        self.showTemperature = showTemperature
        self.showNetwork = showNetwork
        self.refreshIntervalSeconds = refreshIntervalSeconds
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, showInMenuBar, menuBarStyle
        case showCPU, showMemory, showTemperature, showNetwork, refreshIntervalSeconds
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let ver = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        self.showInMenuBar = try c.decodeIfPresent(Bool.self, forKey: .showInMenuBar) ?? true
        self.menuBarStyle = try c.decodeIfPresent(MenuBarDisplayStyle.self, forKey: .menuBarStyle) ?? .compactTwoLine
        self.showCPU = try c.decodeIfPresent(Bool.self, forKey: .showCPU) ?? true
        self.showMemory = try c.decodeIfPresent(Bool.self, forKey: .showMemory) ?? true
        self.refreshIntervalSeconds = try c.decodeIfPresent(Double.self, forKey: .refreshIntervalSeconds) ?? 2.0

        // 从 v1 升级到 v2：顶部状态栏默认隐藏温度、显示实时网速
        if ver < Self.currentSchemaVersion {
            self.schemaVersion = Self.currentSchemaVersion
            self.showTemperature = false
            self.showNetwork = true
        } else {
            self.schemaVersion = ver
            self.showTemperature = try c.decodeIfPresent(Bool.self, forKey: .showTemperature) ?? false
            self.showNetwork = try c.decodeIfPresent(Bool.self, forKey: .showNetwork) ?? true
        }
    }
}

public final class SystemMonitorSettingsStore: @unchecked Sendable {
    private let fileURL: URL
    private let lock = NSLock()
    private var cached: SystemMonitorSettings

    public init(directory: URL? = nil) {
        let baseDir: URL
        if let directory {
            baseDir = directory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
            baseDir = appSupport.appendingPathComponent("MacToolbox", isDirectory: true)
        }
        self.fileURL = baseDir.appendingPathComponent("system-monitor.json", isDirectory: false)
        self.cached = Self.readFromDisk(url: self.fileURL) ?? SystemMonitorSettings()
    }

    public func load() -> SystemMonitorSettings {
        lock.withLock { cached }
    }

    public func save(_ settings: SystemMonitorSettings) {
        lock.withLock { cached = settings }
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(settings)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            // Non-fatal
        }
    }

    private static func readFromDisk(url: URL) -> SystemMonitorSettings? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(SystemMonitorSettings.self, from: data)
    }
}
