import Darwin
import Foundation
import IOKit
import IOKit.ps

/// Apple Silicon IOKit HID 温度传感器免 root 原生读取器（严格遵循 CF Create/Copy 所有权规则，零泄漏）。
private final class IOHIDThermalReader: @unchecked Sendable {
    private typealias CreateFn = @convention(c) (CFAllocator?) -> Unmanaged<AnyObject>?
    private typealias SetMatchingFn = @convention(c) (AnyObject, CFDictionary?) -> Void
    private typealias CopyServicesFn = @convention(c) (AnyObject) -> Unmanaged<CFArray>?
    private typealias CopyPropFn = @convention(c) (AnyObject, CFString) -> Unmanaged<AnyObject>?
    private typealias CopyEventFn = @convention(c) (AnyObject, Int64, Int32, Int64) -> Unmanaged<AnyObject>?
    private typealias GetFloatFn = @convention(c) (AnyObject, Int32) -> Double

    private let handle: UnsafeMutableRawPointer?
    private let client: AnyObject?
    private let copyServicesFn: CopyServicesFn?
    private let copyPropFn: CopyPropFn?
    private let copyEventFn: CopyEventFn?
    private let getFloatFn: GetFloatFn?

    init() {
        guard let h = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW),
              let symCreate = dlsym(h, "IOHIDEventSystemClientCreate"),
              let symSetMatching = dlsym(h, "IOHIDEventSystemClientSetMatching"),
              let symCopyServices = dlsym(h, "IOHIDEventSystemClientCopyServices"),
              let symCopyProp = dlsym(h, "IOHIDServiceClientCopyProperty"),
              let symCopyEvent = dlsym(h, "IOHIDServiceClientCopyEvent"),
              let symGetFloat = dlsym(h, "IOHIDEventGetFloatValue") else {
            self.handle = nil
            self.client = nil
            self.copyServicesFn = nil
            self.copyPropFn = nil
            self.copyEventFn = nil
            self.getFloatFn = nil
            return
        }

        let create = unsafeBitCast(symCreate, to: CreateFn.self)
        let setMatching = unsafeBitCast(symSetMatching, to: SetMatchingFn.self)

        self.handle = h
        self.copyServicesFn = unsafeBitCast(symCopyServices, to: CopyServicesFn.self)
        self.copyPropFn = unsafeBitCast(symCopyProp, to: CopyPropFn.self)
        self.copyEventFn = unsafeBitCast(symCopyEvent, to: CopyEventFn.self)
        self.getFloatFn = unsafeBitCast(symGetFloat, to: GetFloatFn.self)

        if let rawClient = create(kCFAllocatorDefault) {
            let obj = rawClient.takeRetainedValue()
            let matching: NSDictionary = [
                "PrimaryUsagePage": 0xff00,
                "PrimaryUsage": 5
            ]
            setMatching(obj, matching)
            self.client = obj
        } else {
            self.client = nil
        }
    }

    deinit {
        if let handle {
            dlclose(handle)
        }
    }

    func readSensors() -> [ThermalSensorReading] {
        guard let client,
              let copyServicesFn,
              let copyPropFn,
              let copyEventFn,
              let getFloatFn,
              let rawServices = copyServicesFn(client) else {
            return []
        }

        let cfArray = rawServices.takeRetainedValue()
        let services = cfArray as [AnyObject]

        var readings: [ThermalSensorReading] = []
        readings.reserveCapacity(services.count)
        var seenCount: [String: Int] = [:]

        for service in services {
            let name: String
            if let rawName = copyPropFn(service, "Product" as CFString)?.takeRetainedValue() as? String,
               !rawName.isEmpty {
                name = rawName
            } else {
                continue
            }

            // kIOHIDEventTypeTemperature = 15, field = 15 << 16
            guard let event = copyEventFn(service, 15, 0, 0)?.takeRetainedValue() else {
                continue
            }
            let celsius = getFloatFn(event, 15 << 16)
            // 过滤掉无效/未接入的异常读数
            guard celsius.isFinite, celsius >= 10.0, celsius <= 125.0 else {
                continue
            }

            let count = seenCount[name, default: 0] + 1
            seenCount[name] = count
            let uniqueID = count == 1 ? name : "\(name)#\(count)"

            readings.append(
                ThermalSensorReading(
                    id: uniqueID,
                    name: name,
                    category: Self.classify(sensorName: name),
                    celsius: celsius
                )
            )
        }

        return readings.sorted { $0.celsius > $1.celsius }
    }

    private static func classify(sensorName: String) -> ThermalSensorCategory {
        let lower = sensorName.lowercased()
        if lower.contains("nand") || lower.contains("ssd") {
            return .storage
        }
        if lower.contains("battery") || lower.contains("gas gauge") {
            return .battery
        }
        if lower.contains("gpu") || lower.contains("pmu2 tdie") {
            return .gpu
        }
        if lower.contains("tdie") || lower.contains("eacc") || lower.contains("pacc")
            || lower.contains("soc") || lower.contains("cpu") {
            return .cpuSoC
        }
        return .system
    }
}

/// 纯原生 C / Mach / IOKit 高性能系统指标采集器（全部在后台 actor 执行，单次采集 < 1ms）。
public actor NativeMetricsSampler {
    private struct CoreTicks {
        var user: UInt32
        var system: UInt32
        var idle: UInt32
        var nice: UInt32
    }

    private struct ProcessIdentity {
        let key: String
        let name: String
        let appBundlePath: String?
    }

    private var previousCoreTicks: [CoreTicks] = []
    private var previousNetBytes: (inBytes: UInt64, outBytes: UInt64, time: ContinuousClock.Instant)?
    private var previousProcCPUTime: [pid_t: UInt64] = [:]
    private var previousProcSampleInstant: ContinuousClock.Instant?
    private var processIdentityCache: [pid_t: ProcessIdentity] = [:]
    private let timebaseNanosPerTick: Double
    private let thermalReader = IOHIDThermalReader()
    private let smcReader = AppleSMCReader()

    // 磁盘空间变化较慢，每 10 次采样刷新一次以减少文件系统元数据读取
    private var diskSampleCounter = 0
    private var cachedDisk: DiskSnapshot = .empty

    public init() {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        if info.denom > 0 {
            self.timebaseNanosPerTick = Double(info.numer) / Double(info.denom)
        } else {
            self.timebaseNanosPerTick = 1.0
        }
    }

    /// 执行一次全量原生采集。
    public func sample() -> SystemMetricsSnapshot {
        let cpu = sampleCPU()
        let memory = sampleMemory()
        let thermal = sampleThermal()
        let network = sampleNetwork()
        let disk = sampleDiskThrottled()
        let battery = sampleBattery()
        let (topCPU, topMem) = sampleTopApps(limit: 8)

        return SystemMetricsSnapshot(
            cpu: cpu,
            memory: memory,
            thermal: thermal,
            network: network,
            disk: disk,
            battery: battery,
            topCPUApps: topCPU,
            topMemoryApps: topMem,
            timestamp: Date()
        )
    }

    // MARK: - CPU (Mach host_processor_info)

    private func sampleCPU() -> CPUSnapshot {
        var numCPUs: natural_t = 0
        var cpuInfoPtr: processor_info_array_t?
        var numCPUInfo: mach_msg_type_number_t = 0

        let result = host_processor_info(
            mach_host_self(),
            PROCESSOR_CPU_LOAD_INFO,
            &numCPUs,
            &cpuInfoPtr,
            &numCPUInfo
        )

        var loadAvg = [Double](repeating: 0, count: 3)
        _ = getloadavg(&loadAvg, 3)

        guard result == KERN_SUCCESS, let ptr = cpuInfoPtr else {
            return CPUSnapshot(
                totalUsage: 0, userUsage: 0, systemUsage: 0, idleUsage: 1,
                perCoreUsage: [], coreCount: ProcessInfo.processInfo.processorCount,
                loadAvg1m: loadAvg[0], loadAvg5m: loadAvg[1], loadAvg15m: loadAvg[2]
            )
        }

        defer {
            let byteCount = vm_size_t(numCPUInfo) * vm_size_t(MemoryLayout<integer_t>.stride)
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: ptr), byteCount)
        }

        let coreCount = Int(numCPUs)
        let stride = Int(CPU_STATE_MAX)
        var currentTicks: [CoreTicks] = []
        currentTicks.reserveCapacity(coreCount)

        for i in 0..<coreCount {
            let base = i * stride
            currentTicks.append(
                CoreTicks(
                    user: UInt32(bitPattern: ptr[base + Int(CPU_STATE_USER)]),
                    system: UInt32(bitPattern: ptr[base + Int(CPU_STATE_SYSTEM)]),
                    idle: UInt32(bitPattern: ptr[base + Int(CPU_STATE_IDLE)]),
                    nice: UInt32(bitPattern: ptr[base + Int(CPU_STATE_NICE)])
                )
            )
        }

        defer { previousCoreTicks = currentTicks }

        guard previousCoreTicks.count == coreCount else {
            return CPUSnapshot(
                totalUsage: 0, userUsage: 0, systemUsage: 0, idleUsage: 1,
                perCoreUsage: Array(repeating: 0, count: coreCount),
                coreCount: coreCount,
                loadAvg1m: loadAvg[0], loadAvg5m: loadAvg[1], loadAvg15m: loadAvg[2]
            )
        }

        var sumUser: Double = 0
        var sumSystem: Double = 0
        var sumIdle: Double = 0
        var perCore: [Double] = []
        perCore.reserveCapacity(coreCount)

        for i in 0..<coreCount {
            let cur = currentTicks[i]
            let prev = previousCoreTicks[i]
            let dUser = Double(cur.user &- prev.user) + Double(cur.nice &- prev.nice)
            let dSys = Double(cur.system &- prev.system)
            let dIdle = Double(cur.idle &- prev.idle)
            let dTotal = dUser + dSys + dIdle

            sumUser += dUser
            sumSystem += dSys
            sumIdle += dIdle

            if dTotal > 0 {
                perCore.append(min(1.0, max(0.0, (dUser + dSys) / dTotal)))
            } else {
                perCore.append(0)
            }
        }

        let grandTotal = sumUser + sumSystem + sumIdle
        let userRatio = grandTotal > 0 ? sumUser / grandTotal : 0
        let sysRatio = grandTotal > 0 ? sumSystem / grandTotal : 0
        let idleRatio = grandTotal > 0 ? sumIdle / grandTotal : 1
        let totalUsage = min(1.0, max(0.0, userRatio + sysRatio))

        return CPUSnapshot(
            totalUsage: totalUsage,
            userUsage: userRatio,
            systemUsage: sysRatio,
            idleUsage: idleRatio,
            perCoreUsage: perCore,
            coreCount: coreCount,
            loadAvg1m: loadAvg[0],
            loadAvg5m: loadAvg[1],
            loadAvg15m: loadAvg[2]
        )
    }

    // MARK: - Memory (Mach host_statistics64 + sysctl vm.swapusage)

    private func sampleMemory() -> MemorySnapshot {
        let totalBytes = ProcessInfo.processInfo.physicalMemory
        var pageSize: vm_size_t = 0
        host_page_size(mach_host_self(), &pageSize)
        let page = UInt64(pageSize)

        var vmStats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let kr = withUnsafeMutablePointer(to: &vmStats) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics64(mach_host_self(), HOST_VM_INFO64, intPtr, &count)
            }
        }

        guard kr == KERN_SUCCESS else {
            return .empty
        }

        let internalPages = UInt64(vmStats.internal_page_count)
        let purgeablePages = UInt64(vmStats.purgeable_count)
        let wiredPages = UInt64(vmStats.wire_count)
        let compressedPages = UInt64(vmStats.compressor_page_count)
        let externalPages = UInt64(vmStats.external_page_count)

        let appBytes = (internalPages > purgeablePages ? (internalPages - purgeablePages) : 0) * page
        let wiredBytes = wiredPages * page
        let compressedBytes = compressedPages * page
        let cachedBytes = (externalPages + purgeablePages) * page
        let usedBytes = min(totalBytes, appBytes + wiredBytes + compressedBytes)
        let availableBytes = totalBytes >= usedBytes ? (totalBytes - usedBytes) : 0

        // Swap usage via sysctl vm.swapusage
        var swapUsage = xsw_usage()
        var swapSize = MemoryLayout<xsw_usage>.stride
        let swapOK = sysctlbyname("vm.swapusage", &swapUsage, &swapSize, nil, 0) == 0
        let swapUsed = swapOK ? swapUsage.xsu_used : 0
        let swapTotal = swapOK ? swapUsage.xsu_total : 0

        // 综合内存占比与压缩/Swap 计算压力等级
        let usedRatio = totalBytes > 0 ? Double(usedBytes) / Double(totalBytes) : 0
        let compressedRatio = totalBytes > 0 ? Double(compressedBytes) / Double(totalBytes) : 0
        let pressure: MemoryPressureLevel
        if usedRatio >= 0.90 || (usedRatio >= 0.82 && compressedRatio >= 0.25) {
            pressure = .critical
        } else if usedRatio >= 0.76 || compressedRatio >= 0.20 || swapUsed >= 4 * 1024 * 1024 * 1024 {
            pressure = .warning
        } else {
            pressure = .nominal
        }

        return MemorySnapshot(
            totalBytes: totalBytes,
            usedBytes: usedBytes,
            appBytes: appBytes,
            wiredBytes: wiredBytes,
            compressedBytes: compressedBytes,
            cachedFilesBytes: cachedBytes,
            availableBytes: availableBytes,
            swapUsedBytes: swapUsed,
            swapTotalBytes: swapTotal,
            pressure: pressure
        )
    }

    // MARK: - Thermal & Fans (IOKit HID on Apple Silicon + AppleSMC on Intel / Fans)

    private func sampleThermal() -> ThermalSnapshot {
        var sensors = thermalReader.readSensors()
        // Intel Mac 上 IOHID 0xff00/5 通常无返回，自动回退到原生 AppleSMC 温度键
        if sensors.isEmpty {
            sensors = smcReader.readThermalSensors()
        }
        let fans = smcReader.readFans()
        let thermalState = ProcessInfo.processInfo.thermalState

        let socSensors = sensors.filter { $0.category == .cpuSoC }
        let gpuSensors = sensors.filter { $0.category == .gpu }
        let ssdSensors = sensors.filter { $0.category == .storage }

        let primary: Double?
        if !socSensors.isEmpty {
            primary = socSensors.reduce(0.0) { $0 + $1.celsius } / Double(socSensors.count)
        } else if !sensors.isEmpty {
            primary = sensors.reduce(0.0) { $0 + $1.celsius } / Double(sensors.count)
        } else {
            primary = nil
        }

        let peak = socSensors.first?.celsius ?? sensors.first?.celsius
        let gpu = gpuSensors.isEmpty ? nil : (gpuSensors.reduce(0.0) { $0 + $1.celsius } / Double(gpuSensors.count))
        let ssd = ssdSensors.isEmpty ? nil : (ssdSensors.reduce(0.0) { $0 + $1.celsius } / Double(ssdSensors.count))

        return ThermalSnapshot(
            primaryCelsius: primary,
            peakCelsius: peak,
            gpuCelsius: gpu,
            ssdCelsius: ssd,
            thermalState: thermalState,
            sensors: sensors,
            fans: fans
        )
    }

    // MARK: - Network (getifaddrs AF_LINK)

    private func sampleNetwork() -> NetworkSnapshot {
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let firstAddr = ifaddrPtr else {
            return .empty
        }
        defer { freeifaddrs(ifaddrPtr) }

        var totalIn: UInt64 = 0
        var totalOut: UInt64 = 0

        var cursor: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = cursor {
            let flags = Int32(current.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isRunning = (flags & IFF_RUNNING) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0

            if isUp && isRunning && !isLoopback,
               let addr = current.pointee.ifa_addr,
               addr.pointee.sa_family == UInt8(AF_LINK),
               let namePtr = current.pointee.ifa_name,
               let dataPtr = current.pointee.ifa_data {
                let name = String(cString: namePtr)
                // 仅统计主物理/Wi-Fi/以太网接口（en* / bridge* / pdp_ip*），排除重复计数的虚拟隧道接口
                if name.hasPrefix("en") || name.hasPrefix("pdp_ip") {
                    let ifData = dataPtr.assumingMemoryBound(to: if_data.self).pointee
                    totalIn &+= UInt64(ifData.ifi_ibytes)
                    totalOut &+= UInt64(ifData.ifi_obytes)
                }
            }
            cursor = current.pointee.ifa_next
        }

        let now = ContinuousClock.now
        defer { previousNetBytes = (totalIn, totalOut, now) }

        guard let prev = previousNetBytes else {
            return .empty
        }
        let elapsed = prev.time.duration(to: now)
        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        guard seconds > 0.05 else {
            return .empty
        }

        let dIn = totalIn >= prev.inBytes ? Double(totalIn - prev.inBytes) : 0
        let dOut = totalOut >= prev.outBytes ? Double(totalOut - prev.outBytes) : 0
        return NetworkSnapshot(
            downloadBytesPerSec: dIn / seconds,
            uploadBytesPerSec: dOut / seconds
        )
    }

    // MARK: - Disk & Battery

    private func sampleDiskThrottled() -> DiskSnapshot {
        defer { diskSampleCounter = (diskSampleCounter + 1) % 10 }
        if diskSampleCounter == 0 || cachedDisk.totalBytes == 0 {
            let rootURL = URL(fileURLWithPath: "/")
            if let values = try? rootURL.resourceValues(forKeys: [
                .volumeTotalCapacityKey,
                .volumeAvailableCapacityForImportantUsageKey,
                .volumeAvailableCapacityKey
            ]) {
                let total = UInt64(max(0, values.volumeTotalCapacity ?? 0))
                let avail: UInt64
                if let important = values.volumeAvailableCapacityForImportantUsage, important > 0 {
                    avail = UInt64(important)
                } else {
                    avail = UInt64(max(0, values.volumeAvailableCapacity ?? 0))
                }
                cachedDisk = DiskSnapshot(totalBytes: total, availableBytes: avail)
            }
        }
        return cachedDisk
    }

    private func sampleBattery() -> BatterySnapshot {
        var hasBattery = false
        var percent: Int?
        var isCharging = false
        var isPluggedIn = true

        if let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] {
            for ps in list {
                guard let desc = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any] else {
                    continue
                }
                let type = desc[kIOPSTypeKey as String] as? String
                if type == kIOPSInternalBatteryType as String {
                    hasBattery = true
                    let current = desc[kIOPSCurrentCapacityKey as String] as? Int ?? 0
                    let maxCap = desc[kIOPSMaxCapacityKey as String] as? Int ?? 100
                    percent = maxCap > 0 ? min(100, max(0, (current * 100) / maxCap)) : nil
                    isCharging = (desc[kIOPSIsChargingKey as String] as? Bool) ?? false
                    let powerState = desc[kIOPSPowerSourceStateKey as String] as? String
                    isPluggedIn = (powerState == kIOPSACPowerValue as String)
                    break
                }
            }
        }

        // 从 IORegistry AppleSmartBattery 读取健康度、循环次数、实时瓦数与电池温度
        let details = readSmartBatteryRegistry()
        if !hasBattery {
            // 台式机上 AppleSmartBattery 的容量与电压全为 0，仅当真实存在容量时才认为有电池
            guard details.designCapacity > 0 || details.rawMaxCapacity > 0 else {
                return .empty
            }
            hasBattery = true
            isCharging = details.isCharging
            isPluggedIn = details.externalConnected
        }

        var healthPercent: Int?
        if details.designCapacity > 0 {
            let effectiveMax = details.rawMaxCapacity > 0 ? details.rawMaxCapacity : details.nominalMaxCapacity
            if effectiveMax > 0 {
                healthPercent = min(100, max(1, Int((Double(effectiveMax) / Double(details.designCapacity) * 100.0).rounded())))
            }
        }

        var powerWatts: Double?
        if details.voltageMV > 0 {
            let ampMA = details.instantAmperageMA != 0 ? details.instantAmperageMA : details.amperageMA
            let watts = (Double(details.voltageMV) * Double(ampMA)) / 1_000_000.0
            if watts.isFinite, abs(watts) < 250 {
                powerWatts = watts
            }
        }

        let tempC: Double?
        if details.temperatureCentikelvin > 20_000 && details.temperatureCentikelvin < 40_000 {
            tempC = Double(details.temperatureCentikelvin) / 100.0 - 273.15
        } else {
            tempC = nil
        }

        return BatterySnapshot(
            hasBattery: true,
            percent: percent,
            isCharging: isCharging,
            isPluggedIn: isPluggedIn,
            healthPercent: healthPercent,
            cycleCount: details.cycleCount > 0 ? details.cycleCount : nil,
            powerWatts: powerWatts,
            temperatureCelsius: tempC
        )
    }

    private struct SmartBatteryDetails {
        var cycleCount: Int = 0
        var designCapacity: Int = 0
        var rawMaxCapacity: Int = 0
        var nominalMaxCapacity: Int = 0
        var voltageMV: Int = 0
        var instantAmperageMA: Int = 0
        var amperageMA: Int = 0
        var temperatureCentikelvin: Int = 0
        var isCharging: Bool = false
        var externalConnected: Bool = true
    }

    private func readSmartBatteryRegistry() -> SmartBatteryDetails {
        let matching = IOServiceMatching("AppleSmartBattery")
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == kIOReturnSuccess else {
            return SmartBatteryDetails()
        }
        defer { IOObjectRelease(iterator) }

        let service = IOIteratorNext(iterator)
        guard service != 0 else { return SmartBatteryDetails() }
        defer { IOObjectRelease(service) }

        var propsRef: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &propsRef, kCFAllocatorDefault, 0) == kIOReturnSuccess,
              let dict = propsRef?.takeRetainedValue() as? [String: Any] else {
            return SmartBatteryDetails()
        }

        func intVal(_ key: String) -> Int {
            if let v = dict[key] as? Int { return v }
            if let v = dict[key] as? Int64 { return Int(v) }
            if let v = dict[key] as? UInt64 { return Int(bitPattern: UInt(truncatingIfNeeded: v)) }
            if let n = dict[key] as? NSNumber { return n.intValue }
            return 0
        }

        return SmartBatteryDetails(
            cycleCount: intVal("CycleCount"),
            designCapacity: intVal("DesignCapacity"),
            rawMaxCapacity: intVal("AppleRawMaxCapacity"),
            nominalMaxCapacity: intVal("NominalChargeCapacity"),
            voltageMV: intVal("Voltage"),
            instantAmperageMA: intVal("InstantAmperage"),
            amperageMA: intVal("Amperage"),
            temperatureCentikelvin: intVal("Temperature"),
            isCharging: (dict["IsCharging"] as? Bool) ?? false,
            externalConnected: (dict["ExternalConnected"] as? Bool) ?? true
        )
    }

    // MARK: - Top CPU & Top Memory Applications (libproc, zero subprocesses)

    private func sampleTopApps(limit: Int) -> (topCPU: [AppUsageItem], topMemory: [AppUsageItem]) {
        var pids = [pid_t](repeating: 0, count: 4096)
        let bytes = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
        let count = Int(bytes) / MemoryLayout<pid_t>.stride
        guard count > 0 else { return ([], []) }

        let now = ContinuousClock.now
        let elapsedSeconds: Double?
        if let prev = previousProcSampleInstant {
            let dur = prev.duration(to: now)
            let secs = Double(dur.components.seconds) + Double(dur.components.attoseconds) / 1e18
            elapsedSeconds = secs > 0.05 ? secs : nil
        } else {
            elapsedSeconds = nil
        }

        struct Accumulator {
            var name: String
            var appBundlePath: String?
            var cpuPercent: Double
            var memoryBytes: UInt64
            var processCount: Int
            var pids: [pid_t]
        }

        var nextCPUTime: [pid_t: UInt64] = [:]
        nextCPUTime.reserveCapacity(count)
        var alivePIDs = Set<pid_t>()
        alivePIDs.reserveCapacity(count)
        var groups: [String: Accumulator] = [:]

        for i in 0..<count {
            let pid = pids[i]
            guard pid > 0 else { continue }
            alivePIDs.insert(pid)

            var rusage = rusage_info_v4()
            let kr = withUnsafeMutablePointer(to: &rusage) { ptr in
                ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rptr in
                    proc_pid_rusage(pid, RUSAGE_INFO_V4, rptr)
                }
            }
            guard kr == 0 else { continue }

            let totalTicks = rusage.ri_user_time &+ rusage.ri_system_time
            nextCPUTime[pid] = totalTicks

            let cpuPercent: Double
            if let elapsed = elapsedSeconds,
               let prevTicks = previousProcCPUTime[pid],
               totalTicks >= prevTicks {
                let deltaNanos = Double(totalTicks - prevTicks) * timebaseNanosPerTick
                cpuPercent = (deltaNanos / (elapsed * 1_000_000_000.0)) * 100.0
            } else {
                cpuPercent = 0
            }

            let mem = rusage.ri_phys_footprint
            guard mem > 0 || cpuPercent > 0.1 else { continue }

            let identity = resolveProcessIdentity(pid: pid)
            if var existing = groups[identity.key] {
                existing.cpuPercent += cpuPercent
                existing.memoryBytes &+= mem
                existing.processCount += 1
                existing.pids.append(pid)
                groups[identity.key] = existing
            } else {
                groups[identity.key] = Accumulator(
                    name: identity.name,
                    appBundlePath: identity.appBundlePath,
                    cpuPercent: cpuPercent,
                    memoryBytes: mem,
                    processCount: 1,
                    pids: [pid]
                )
            }
        }

        previousProcCPUTime = nextCPUTime
        previousProcSampleInstant = now

        // 清理已退出进程的身份缓存
        if processIdentityCache.count > alivePIDs.count + 128 {
            processIdentityCache = processIdentityCache.filter { alivePIDs.contains($0.key) }
        }

        let items = groups.map { key, acc in
            AppUsageItem(
                id: key,
                name: acc.name,
                appBundlePath: acc.appBundlePath,
                cpuPercent: acc.cpuPercent,
                memoryBytes: acc.memoryBytes,
                processCount: acc.processCount,
                pids: acc.pids
            )
        }

        let topCPU = items
            .filter { $0.cpuPercent >= 0.1 }
            .sorted { $0.cpuPercent > $1.cpuPercent }
            .prefix(limit)
        let topMemory = items
            .sorted { $0.memoryBytes > $1.memoryBytes }
            .prefix(limit)

        return (Array(topCPU), Array(topMemory))
    }

    /// 根据进程可执行文件路径将多进程 Helper/Renderer 自动归属到最外层 `.app` 应用。
    private func resolveProcessIdentity(pid: pid_t) -> ProcessIdentity {
        if let cached = processIdentityCache[pid] {
            return cached
        }

        var pathBuf = [UInt8](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let pathLen = proc_pidpath(pid, &pathBuf, UInt32(pathBuf.count))
        if pathLen > 0 {
            let fullPath = Self.decodeNullTerminatedUTF8(pathBuf)
            if let appBundle = Self.extractTopLevelAppBundlePath(from: fullPath) {
                let appName = URL(fileURLWithPath: appBundle).deletingPathExtension().lastPathComponent
                let id = ProcessIdentity(key: appBundle, name: appName, appBundlePath: appBundle)
                processIdentityCache[pid] = id
                return id
            }
            let execName = URL(fileURLWithPath: fullPath).lastPathComponent
            if !execName.isEmpty {
                let id = ProcessIdentity(key: "proc:\(execName)", name: execName, appBundlePath: nil)
                processIdentityCache[pid] = id
                return id
            }
        }

        var nameBuf = [UInt8](repeating: 0, count: 256)
        proc_name(pid, &nameBuf, UInt32(nameBuf.count))
        let fallback = Self.decodeNullTerminatedUTF8(nameBuf)
        let display = fallback.isEmpty ? "PID \(pid)" : fallback
        let id = ProcessIdentity(key: "proc:\(display)", name: display, appBundlePath: nil)
        processIdentityCache[pid] = id
        return id
    }

    private static func decodeNullTerminatedUTF8(_ buffer: [UInt8]) -> String {
        let end = buffer.firstIndex(of: 0) ?? buffer.count
        return String(decoding: buffer[..<end], as: UTF8.self)
    }

    private static func extractTopLevelAppBundlePath(from executablePath: String) -> String? {
        // 找到路径中第一个 `.app/`，从而把 `Google Chrome.app/Contents/Frameworks/.../Helper.app/...` 归属到最外层 `Google Chrome.app`
        guard let range = executablePath.range(of: ".app/") else { return nil }
        return String(executablePath[..<range.lowerBound]) + ".app"
    }
}
