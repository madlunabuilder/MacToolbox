import Foundation

/// Colab 支持的硬件加速器规格。
public enum AcceleratorType: String, Codable, Sendable, CaseIterable, Identifiable {
    case cpu = "CPU"
    case t4 = "T4"
    case l4 = "L4"
    case a100 = "A100"
    case h100 = "H100"
    case tpuV5e1 = "TPU_V5E1"
    case tpuV6e1 = "TPU_V6E1"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .cpu: return "CPU"
        case .t4: return "T4 GPU"
        case .l4: return "L4 GPU"
        case .a100: return "A100 GPU"
        case .h100: return "H100 GPU"
        case .tpuV5e1: return "TPU v5e-1"
        case .tpuV6e1: return "TPU v6e-1"
        }
    }

    /// 供预估显示用的参考消耗速率（CU/h），实际消耗以 Colab 官方 usage 返回为准。
    public var referenceBurnRatePerHour: Double {
        switch self {
        case .cpu: return 0.1
        case .t4: return 1.96
        case .l4: return 4.82
        case .a100: return 11.77
        case .h100: return 18.5
        case .tpuV5e1: return 3.6
        case .tpuV6e1: return 6.2
        }
    }

    /// 转换为 `colab new` CLI 参数。
    public var cliFlags: [String] {
        switch self {
        case .cpu:
            return []
        case .t4:
            return ["--gpu", "T4"]
        case .l4:
            return ["--gpu", "L4"]
        case .a100:
            return ["--gpu", "A100"]
        case .h100:
            return ["--gpu", "H100"]
        case .tpuV5e1:
            return ["--tpu", "v5e1"]
        case .tpuV6e1:
            return ["--tpu", "v6e1"]
        }
    }

    public static func parse(from raw: String) -> AcceleratorType {
        let upper = raw.uppercased()
        if upper.contains("H100") { return .h100 }
        if upper.contains("A100") { return .a100 }
        if upper.contains("L4") { return .l4 }
        if upper.contains("T4") { return .t4 }
        if upper.contains("V6E") { return .tpuV6e1 }
        if upper.contains("V5E") || upper.contains("TPU") { return .tpuV5e1 }
        return .cpu
    }
}

/// 单个正在运行的 Colab Runtime。
public struct ColabRuntime: Identifiable, Codable, Sendable, Equatable {
    public let id: String
    public var name: String
    public var accelerator: AcceleratorType
    public var highRAM: Bool
    public var region: String?
    public var startedAt: Date
    public var autoStopAt: Date?
    public var estimatedBurnRatePerHour: Double
    public var estimatedSpent: Double
    /// false 表示非本应用启动（例如在浏览器中打开的），无本应用注入的自动停止守护。
    public var managedByApp: Bool
    /// 远端 watchdog 是否已确认成功启动。
    public var watchdogActive: Bool

    public init(
        id: String,
        name: String,
        accelerator: AcceleratorType,
        highRAM: Bool = false,
        region: String? = nil,
        startedAt: Date = Date(),
        autoStopAt: Date? = nil,
        estimatedBurnRatePerHour: Double? = nil,
        estimatedSpent: Double = 0,
        managedByApp: Bool = true,
        watchdogActive: Bool = false
    ) {
        self.id = id
        self.name = name
        self.accelerator = accelerator
        self.highRAM = highRAM
        self.region = region
        self.startedAt = startedAt
        self.autoStopAt = autoStopAt
        self.estimatedBurnRatePerHour = estimatedBurnRatePerHour ?? accelerator.referenceBurnRatePerHour
        self.estimatedSpent = estimatedSpent
        self.managedByApp = managedByApp
        self.watchdogActive = watchdogActive
    }
}

/// 计算单元用量状态：严格区分已知、过期与未知，绝不将未知伪造为 0。
public enum UsageSnapshot: Sendable, Equatable {
    case known(balance: Double, burnRatePerHour: Double?, updatedAt: Date)
    case stale(balance: Double, burnRatePerHour: Double?, updatedAt: Date, reason: String)
    case unknown(reason: String)

    public var balance: Double? {
        switch self {
        case .known(let b, _, _), .stale(let b, _, _, _):
            return b
        case .unknown:
            return nil
        }
    }

    public var burnRatePerHour: Double? {
        switch self {
        case .known(_, let r, _), .stale(_, let r, _, _):
            return r
        case .unknown:
            return nil
        }
    }

    public var updatedAt: Date? {
        switch self {
        case .known(_, _, let d), .stale(_, _, let d, _):
            return d
        case .unknown:
            return nil
        }
    }

    public var isKnownAndFresh: Bool {
        if case .known = self { return true }
        return false
    }

    /// 预估剩余可运行小时数（余额 / 消耗速率）。
    public func estimatedRemainingHours(fallbackBurnRate: Double? = nil) -> Double? {
        guard let bal = balance else { return nil }
        let rate = burnRatePerHour ?? fallbackBurnRate
        guard let rate, rate > 0.001 else { return nil }
        return max(0, bal / rate)
    }
}

/// 费用守护策略。
public struct CostGuardPolicy: Codable, Sendable, Equatable {
    /// 新建会话默认远端自动停止时长（分钟），0 表示禁用。
    public var defaultAutoStopMinutes: Int
    /// 余额下限（CU），低于此值触发守护；nil 表示不启用。
    public var balanceFloor: Double?
    /// 活跃会话总计花费上限（CU），超过此值触发守护；nil 表示不启用。
    public var spendCap: Double?
    /// 触发费用守护红线时，是否自动停止本应用托管的会话。
    public var autoStopOnTrigger: Bool
    /// 有活跃会话时的后台轮询间隔（秒），范围 15...600。
    public var activePollIntervalSeconds: Int

    public init(
        defaultAutoStopMinutes: Int = 120,
        balanceFloor: Double? = 10.0,
        spendCap: Double? = 25.0,
        autoStopOnTrigger: Bool = true,
        activePollIntervalSeconds: Int = 45
    ) {
        self.defaultAutoStopMinutes = defaultAutoStopMinutes
        self.balanceFloor = balanceFloor
        self.spendCap = spendCap
        self.autoStopOnTrigger = autoStopOnTrigger
        self.activePollIntervalSeconds = max(15, min(600, activePollIntervalSeconds))
    }
}

/// 环境与 CLI 检测状态。
public enum EnvironmentState: Sendable, Equatable {
    case unknown
    case ready(accountEmail: String?)
    case cliMissing
    case notSignedIn(details: String)
    case error(String)

    public var isReady: Bool {
        if case .ready = self { return true }
        return false
    }
}

public struct EnvironmentReport: Sendable, Equatable {
    public var cliPath: String?
    public var cliVersion: String?
    public var state: EnvironmentState
    public var checkedAt: Date

    public init(
        cliPath: String? = nil,
        cliVersion: String? = nil,
        state: EnvironmentState = .unknown,
        checkedAt: Date = Date()
    ) {
        self.cliPath = cliPath
        self.cliVersion = cliVersion
        self.state = state
        self.checkedAt = checkedAt
    }
}

/// 新建会话参数。
public struct StartSessionRequest: Sendable, Equatable {
    public var name: String
    public var accelerator: AcceleratorType
    public var highRAM: Bool
    public var autoStopMinutes: Int

    public init(
        name: String,
        accelerator: AcceleratorType = .t4,
        highRAM: Bool = false,
        autoStopMinutes: Int = 120
    ) {
        self.name = name
        self.accelerator = accelerator
        self.highRAM = highRAM
        self.autoStopMinutes = autoStopMinutes
    }
}

/// Colab 模块本地持久化设置（不保存任何 Token）。
public struct ColabSettings: Codable, Sendable, Equatable {
    public var customCLIPath: String
    public var defaultAccelerator: AcceleratorType
    public var defaultHighRAM: Bool
    public var guardPolicy: CostGuardPolicy

    public init(
        customCLIPath: String = "",
        defaultAccelerator: AcceleratorType = .t4,
        defaultHighRAM: Bool = false,
        guardPolicy: CostGuardPolicy = CostGuardPolicy()
    ) {
        self.customCLIPath = customCLIPath
        self.defaultAccelerator = defaultAccelerator
        self.defaultHighRAM = defaultHighRAM
        self.guardPolicy = guardPolicy
    }
}

/// Colab 后端错误。
public enum ColabBackendError: Error, LocalizedError, Sendable {
    case cliNotFound
    case notAuthenticated(String)
    case commandFailed(command: String, exitCode: Int32, stderr: String)
    case invalidSessionName(String)
    case sessionNotFound(String)
    case externalSessionCannotExtend

    public var errorDescription: String? {
        switch self {
        case .cliNotFound:
            return "未检测到 colab CLI。请先安装 google-colab-cli 或在设置中指定可执行文件路径。"
        case .notAuthenticated(let msg):
            return "尚未登录 Google Colab：\(msg)"
        case .commandFailed(let cmd, let code, let stderr):
            let detail = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return "命令 `\(cmd)` 失败（退出码 \(code)）\(detail.isEmpty ? "" : "：\(detail)")"
        case .invalidSessionName(let name):
            return "会话名无效（仅允许字母、数字、-、_）：\(name)"
        case .sessionNotFound(let name):
            return "未找到会话：\(name)"
        case .externalSessionCannotExtend:
            return "非本应用创建的外部会话无法自动注入延长脚本。"
        }
    }
}
