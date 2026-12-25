import Foundation
import IOKit

/// 原生 AppleSMC 读取器（免 root、纯 IOKit、支持 Intel 与 Apple Silicon）：
/// - 读取风扇实时转速（FNum / F0Ac / F0Mn / F0Mx / F1Ac ...），适配单风扇与双风扇 MacBook
/// - 在 Intel Mac 上作为主力温度读取器（TC0P / TC0D / TG0P / TB0T 等），Apple Silicon 上作为补充兜底
public final class AppleSMCReader: @unchecked Sendable {
    // 严格匹配 AppleSMC 内核驱动的 80 字节 SMCKeyData_t 内存布局（64-bit Intel & arm64 一致）
    private struct SMCKeyDataVersion {
        var major: UInt8 = 0
        var minor: UInt8 = 0
        var build: UInt8 = 0
        var reserved: UInt8 = 0
        var release: UInt16 = 0
    }

    private struct SMCKeyDataPLimitData {
        var version: UInt16 = 0
        var length: UInt16 = 0
        var cpuPLimit: UInt32 = 0
        var gpuPLimit: UInt32 = 0
        var memPLimit: UInt32 = 0
    }

    private struct SMCKeyDataKeyInfo {
        var dataSize: UInt32 = 0
        var dataType: UInt32 = 0
        var dataAttributes: UInt8 = 0
    }

    private typealias SMCBytes = (
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8
    )

    private struct SMCKeyData {
        var key: UInt32 = 0
        var vers = SMCKeyDataVersion()
        var pLimitData = SMCKeyDataPLimitData()
        var keyInfo = SMCKeyDataKeyInfo()
        var result: UInt8 = 0
        var status: UInt8 = 0
        var data8: UInt8 = 0
        var data32: UInt32 = 0
        var bytes: SMCBytes = (
            0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
            0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
        )
    }

    private static let kernelIndexSMC: UInt32 = 2
    private static let smcCmdReadBytes: UInt8 = 5
    private static let smcCmdReadKeyInfo: UInt8 = 9

    private var connection: io_connect_t = 0
    private var keyInfoCache: [UInt32: SMCKeyDataKeyInfo] = [:]

    public init() {
        let matching = IOServiceMatching("AppleSMC")
        var iterator: io_iterator_t = 0
        let kr = IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator)
        guard kr == kIOReturnSuccess else { return }
        defer { IOObjectRelease(iterator) }

        let device = IOIteratorNext(iterator)
        guard device != 0 else { return }
        defer { IOObjectRelease(device) }

        var conn: io_connect_t = 0
        if IOServiceOpen(device, mach_task_self_, 0, &conn) == kIOReturnSuccess {
            self.connection = conn
        }
    }

    deinit {
        if connection != 0 {
            IOServiceClose(connection)
            connection = 0
        }
    }

    public var isAvailable: Bool {
        connection != 0
    }

    /// 读取全部物理风扇转速（无风扇机型返回空数组）。
    public func readFans() -> [FanReading] {
        guard connection != 0, let countVal = readNumericValue(key: "FNum") else {
            return []
        }
        let fanCount = Int(countVal.rounded())
        guard fanCount > 0, fanCount <= 8 else { return [] }

        var fans: [FanReading] = []
        fans.reserveCapacity(fanCount)
        for idx in 0..<fanCount {
            let current = readNumericValue(key: "F\(idx)Ac") ?? 0
            let minRPM = readNumericValue(key: "F\(idx)Mn") ?? 0
            let maxRPM = readNumericValue(key: "F\(idx)Mx") ?? 0
            let name: String
            if fanCount == 1 {
                name = "主风扇"
            } else if fanCount == 2 {
                name = idx == 0 ? "左侧风扇" : "右侧风扇"
            } else {
                name = "风扇 \(idx + 1)"
            }
            fans.append(
                FanReading(
                    id: "fan-\(idx)",
                    index: idx,
                    name: name,
                    currentRPM: max(0, current),
                    minRPM: max(0, minRPM),
                    maxRPM: max(0, maxRPM)
                )
            )
        }
        return fans
    }

    /// 读取 Intel / 通用 SMC 温度传感器（当 Apple Silicon IOHID 无读数时作为 Intel 主力源）。
    public func readThermalSensors() -> [ThermalSensorReading] {
        guard connection != 0 else { return [] }

        let candidates: [(key: String, label: String, category: ThermalSensorCategory)] = [
            ("TC0D", "CPU Die", .cpuSoC),
            ("TC0P", "CPU Proximity", .cpuSoC),
            ("TC0E", "CPU Core E", .cpuSoC),
            ("TC0F", "CPU Core F", .cpuSoC),
            ("TC1C", "CPU Core 1", .cpuSoC),
            ("TC2C", "CPU Core 2", .cpuSoC),
            ("TC3C", "CPU Core 3", .cpuSoC),
            ("TC4C", "CPU Core 4", .cpuSoC),
            ("TG0D", "GPU Die", .gpu),
            ("TG0P", "GPU Proximity", .gpu),
            ("TH0a", "SSD A", .storage),
            ("TH0b", "SSD B", .storage),
            ("TB0T", "Battery", .battery),
            ("Tm0P", "Mainboard", .system),
            ("Tp0P", "Power Supply", .system)
        ]

        var readings: [ThermalSensorReading] = []
        for item in candidates {
            if let value = readNumericValue(key: item.key), value >= 10.0, value <= 125.0 {
                readings.append(
                    ThermalSensorReading(
                        id: "smc-\(item.key)",
                        name: item.label,
                        category: item.category,
                        celsius: value
                    )
                )
            }
        }
        return readings.sorted { $0.celsius > $1.celsius }
    }

    /// 读取单个 4 字符 SMC Key 并按其原生类型解码为 Double。
    public func readNumericValue(key: String) -> Double? {
        guard connection != 0, let fourCC = Self.fourCharCode(key) else { return nil }

        let info: SMCKeyDataKeyInfo
        if let cached = keyInfoCache[fourCC] {
            info = cached
        } else {
            var input = SMCKeyData()
            input.key = fourCC
            input.data8 = Self.smcCmdReadKeyInfo
            guard let out = callSMC(input: input), out.keyInfo.dataSize > 0 else {
                return nil
            }
            info = out.keyInfo
            keyInfoCache[fourCC] = info
        }

        var readInput = SMCKeyData()
        readInput.key = fourCC
        readInput.keyInfo.dataSize = info.dataSize
        readInput.data8 = Self.smcCmdReadBytes

        guard let readOut = callSMC(input: readInput) else { return nil }
        let rawBytes = Self.extractBytes(readOut.bytes, count: Int(min(32, info.dataSize)))
        return Self.decodeSMCValue(typeCode: info.dataType, bytes: rawBytes)
    }

    private func callSMC(input: SMCKeyData) -> SMCKeyData? {
        var inp = input
        var out = SMCKeyData()
        let inSize = MemoryLayout<SMCKeyData>.stride
        var outSize = MemoryLayout<SMCKeyData>.stride

        let kr = IOConnectCallStructMethod(
            connection,
            Self.kernelIndexSMC,
            &inp,
            inSize,
            &out,
            &outSize
        )
        guard kr == kIOReturnSuccess, out.result == 0 else {
            return nil
        }
        return out
    }

    private static func extractBytes(_ tuple: SMCBytes, count: Int) -> [UInt8] {
        var copy = tuple
        return withUnsafeBytes(of: &copy) { raw in
            Array(raw.prefix(max(0, min(32, count))))
        }
    }

    public static func fourCharCode(_ key: String) -> UInt32? {
        let utf8 = Array(key.utf8)
        guard utf8.count == 4 else { return nil }
        return (UInt32(utf8[0]) << 24)
            | (UInt32(utf8[1]) << 16)
            | (UInt32(utf8[2]) << 8)
            | UInt32(utf8[3])
    }

    /// 供单元测试验证的纯函数解码器：支持 sp78 / fpe2 / flt / ui8 / ui16 / si16。
    public static func decodeSMCValue(typeCode: UInt32, bytes: [UInt8]) -> Double? {
        let sp78 = fourCharCode("sp78")!
        let fpe2 = fourCharCode("fpe2")!
        let flt  = fourCharCode("flt ")!
        let ui8  = fourCharCode("ui8 ")!
        let ui16 = fourCharCode("ui16")!
        let si16 = fourCharCode("si16")!

        switch typeCode {
        case sp78 where bytes.count >= 2:
            let raw = Int16(bitPattern: (UInt16(bytes[0]) << 8) | UInt16(bytes[1]))
            return Double(raw) / 256.0
        case fpe2 where bytes.count >= 2:
            let raw = (UInt16(bytes[0]) << 8) | UInt16(bytes[1])
            return Double(raw) / 4.0
        case flt where bytes.count >= 4:
            let bits = UInt32(bytes[0])
                | (UInt32(bytes[1]) << 8)
                | (UInt32(bytes[2]) << 16)
                | (UInt32(bytes[3]) << 24)
            let val = Double(Float(bitPattern: bits))
            return val.isFinite ? val : nil
        case ui8 where bytes.count >= 1:
            return Double(bytes[0])
        case ui16 where bytes.count >= 2:
            return Double((UInt16(bytes[0]) << 8) | UInt16(bytes[1]))
        case si16 where bytes.count >= 2:
            let raw = Int16(bitPattern: (UInt16(bytes[0]) << 8) | UInt16(bytes[1]))
            return Double(raw)
        default:
            return nil
        }
    }
}
