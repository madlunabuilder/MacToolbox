import Foundation

/// 费用守护检查结果。
public enum CostGuardStatus: Sendable, Equatable {
    case idle
    case healthy
    case warning(String)
    case triggered(reason: String, shouldAutoStopManaged: Bool)
    case cannotVerify(reason: String)

    public var isAlert: Bool {
        switch self {
        case .warning, .triggered, .cannotVerify:
            return true
        case .idle, .healthy:
            return false
        }
    }

    public var message: String? {
        switch self {
        case .idle, .healthy:
            return nil
        case .warning(let msg), .triggered(let msg, _), .cannotVerify(let msg):
            return msg
        }
    }
}

/// 纯函数费用守护评估器：
/// 1. 无运行中会话时直接返回 `.idle`（触发自适应轮询休眠）。
/// 2. 余额未知或过期时明确返回 `.cannotVerify`，绝不按 0 误判也不静默放行。
/// 3. 检查余额下限、总花费上限、以及外部未托管会话警示。
public enum CostGuardEngine {
    public static func evaluate(
        sessions: [ColabRuntime],
        usage: UsageSnapshot,
        policy: CostGuardPolicy
    ) -> CostGuardStatus {
        guard !sessions.isEmpty else {
            return .idle
        }

        // 1. 若配置了余额下限，先检查余额
        if let floor = policy.balanceFloor {
            switch usage {
            case .unknown(let reason):
                return .cannotVerify(reason: "无法获取余额（\(reason)），费用守护无法校验下限")
            case .stale(let balance, _, _, let reason):
                if balance <= floor {
                    return .triggered(
                        reason: "余额（已过期快照 \(formatCU(balance)) CU）已低于下限 \(formatCU(floor)) CU",
                        shouldAutoStopManaged: policy.autoStopOnTrigger
                    )
                }
                return .cannotVerify(reason: "用量数据已过期（\(reason)），请检查网络后刷新")
            case .known(let balance, _, _):
                if balance <= floor {
                    return .triggered(
                        reason: "当前余额 \(formatCU(balance)) CU 已触达下限 \(formatCU(floor)) CU",
                        shouldAutoStopManaged: policy.autoStopOnTrigger
                    )
                }
                if balance <= floor * 1.25 {
                    return .warning("余额 \(formatCU(balance)) CU 接近下限 \(formatCU(floor)) CU")
                }
            }
        } else if case .unknown(let reason) = usage {
            return .cannotVerify(reason: "当前用量未知（\(reason)）")
        }

        // 2. 检查当前活跃会话累计估算花费是否超上限
        if let cap = policy.spendCap {
            let totalSpent = sessions.reduce(0.0) { $0 + $1.estimatedSpent }
            if totalSpent >= cap {
                return .triggered(
                    reason: "活跃会话估算花费 \(formatCU(totalSpent)) CU 已达到上限 \(formatCU(cap)) CU",
                    shouldAutoStopManaged: policy.autoStopOnTrigger
                )
            }
            if totalSpent >= cap * 0.85 {
                return .warning("活跃会话估算花费 \(formatCU(totalSpent)) CU 接近上限 \(formatCU(cap)) CU")
            }
        }

        // 3. 提醒非本应用启动的外部会话或 watchdog 未生效会话
        let externalCount = sessions.filter { !$0.managedByApp }.count
        if externalCount > 0 {
            return .warning("检测到 \(externalCount) 个非本应用启动的会话（无自动停止守护，仍在计费）")
        }

        let noWatchdogCount = sessions.filter { $0.managedByApp && $0.autoStopAt != nil && !$0.watchdogActive }.count
        if noWatchdogCount > 0 {
            return .warning("有 \(noWatchdogCount) 个会话的远端自动停止守护未生效，请留意计费")
        }

        return .healthy
    }

    private static func formatCU(_ value: Double) -> String {
        String(format: "%.2f", value)
    }
}
