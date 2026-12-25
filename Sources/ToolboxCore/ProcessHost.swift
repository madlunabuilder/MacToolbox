import Foundation

/// 子进程执行结果。
public struct ProcessOutput: Sendable, Equatable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String
    public let duration: Duration

    public var isSuccess: Bool { exitCode == 0 }

    public init(exitCode: Int32, stdout: String, stderr: String, duration: Duration) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
        self.duration = duration
    }
}

/// ProcessHost 错误定义。
public enum ProcessHostError: Error, LocalizedError, Sendable {
    case executableNotFound(String)
    case launchFailed(String)
    case timedOut(command: String, timeoutSeconds: Double)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .executableNotFound(let path):
            return "未找到可执行文件：\(path)"
        case .launchFailed(let message):
            return "启动进程失败：\(message)"
        case .timedOut(let command, let seconds):
            return "命令执行超时（\(Int(seconds))s）：\(command)"
        case .cancelled:
            return "命令执行已取消"
        }
    }
}

/// 线程安全的有限字节缓冲器，防止子进程输出异常撑爆内存。
private final class BoundedDataBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private let limit: Int
    private var data = Data()
    private var truncated = false

    init(limit: Int) {
        self.limit = limit
    }

    func append(_ chunk: Data) {
        guard !chunk.isEmpty else { return }
        lock.withLock {
            let remaining = limit - data.count
            if remaining > 0 {
                data.append(chunk.prefix(remaining))
            }
            if chunk.count > remaining {
                truncated = true
            }
        }
    }

    func string() -> String {
        lock.withLock {
            var text = String(decoding: data, as: UTF8.self)
            if truncated {
                text.append("\n...[output truncated]...")
            }
            return text
        }
    }
}

/// 封装单个 Foundation.Process 的生命周期与并发安全状态。
private final class ProcessExecutionBox: @unchecked Sendable {
    let process: Process
    let stdoutPipe = Pipe()
    let stderrPipe = Pipe()
    let stdoutBuffer: BoundedDataBuffer
    let stderrBuffer: BoundedDataBuffer

    private let lock = NSLock()
    private var continuation: CheckedContinuation<Int32, Never>?
    private var finishedExitCode: Int32?
    private var didTimeout = false
    private var didCancel = false
    private var pipesClosed = false

    init(
        executablePath: String,
        arguments: [String],
        environment: [String: String],
        workingDirectory: URL?,
        maxOutputBytes: Int
    ) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executablePath)
        proc.arguments = arguments
        proc.environment = environment
        if let workingDirectory {
            proc.currentDirectoryURL = workingDirectory
        }
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe
        proc.standardInput = FileHandle.nullDevice

        self.process = proc
        self.stdoutBuffer = BoundedDataBuffer(limit: maxOutputBytes)
        self.stderrBuffer = BoundedDataBuffer(limit: maxOutputBytes)

        let outBuf = self.stdoutBuffer
        let errBuf = self.stderrBuffer
        stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
            } else {
                outBuf.append(chunk)
            }
        }
        stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
            } else {
                errBuf.append(chunk)
            }
        }

        proc.terminationHandler = { [weak self] terminated in
            self?.handleTermination(exitCode: terminated.terminationStatus)
        }
    }

    func launch() throws {
        do {
            try process.run()
        } catch {
            cleanupPipes()
            throw ProcessHostError.launchFailed(error.localizedDescription)
        }
    }

    func waitForExit() async -> Int32 {
        await withCheckedContinuation { cont in
            let immediateCode: Int32? = lock.withLock {
                if let code = finishedExitCode {
                    return code
                }
                continuation = cont
                return nil
            }
            if let immediateCode {
                cont.resume(returning: immediateCode)
            }
        }
    }

    func triggerTimeoutIfRunning() {
        let shouldTerminate: Bool = lock.withLock {
            guard finishedExitCode == nil else { return false }
            didTimeout = true
            return true
        }
        if shouldTerminate {
            terminateProcess()
        }
    }

    func triggerCancel() {
        let shouldTerminate: Bool = lock.withLock {
            guard finishedExitCode == nil else { return false }
            didCancel = true
            return true
        }
        if shouldTerminate {
            terminateProcess()
        }
    }

    func flags() -> (timedOut: Bool, cancelled: Bool) {
        lock.withLock { (didTimeout, didCancel) }
    }

    private func handleTermination(exitCode: Int32) {
        cleanupPipes()
        let cont: CheckedContinuation<Int32, Never>? = lock.withLock {
            finishedExitCode = exitCode
            let c = continuation
            continuation = nil
            return c
        }
        cont?.resume(returning: exitCode)
    }

    private func cleanupPipes() {
        let shouldClose = lock.withLock { () -> Bool in
            guard !pipesClosed else { return false }
            pipesClosed = true
            return true
        }
        guard shouldClose else { return }

        stdoutPipe.fileHandleForReading.readabilityHandler = nil
        stderrPipe.fileHandleForReading.readabilityHandler = nil

        if let remOut = try? stdoutPipe.fileHandleForReading.readToEnd(), !remOut.isEmpty {
            stdoutBuffer.append(remOut)
        }
        if let remErr = try? stderrPipe.fileHandleForReading.readToEnd(), !remErr.isEmpty {
            stderrBuffer.append(remErr)
        }
        try? stdoutPipe.fileHandleForReading.close()
        try? stderrPipe.fileHandleForReading.close()
    }

    private func terminateProcess() {
        guard process.isRunning else { return }
        let pid = process.processIdentifier
        process.terminate()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self, self.process.isRunning else { return }
            kill(pid, SIGKILL)
        }
    }
}

/// 统一子进程执行器（遵循安全设计规范：全应用唯一允许创建 Foundation.Process 的入口）。
/// 特性：
/// - 全部运行在非主线程
/// - 自动补全 macOS GUI 启动缺失的常用 PATH（Homebrew / pipx / uv / ~/.local/bin）
/// - 自动注入全局代理配置
/// - 支持超时与 Task 取消时自动终止子进程，避免僵尸进程
public actor ProcessHost {
    public static let defaultMaxOutputBytes = 1024 * 1024 // 1 MB per stream

    private let preferencesStore: ToolboxPreferencesStore

    public init(preferencesStore: ToolboxPreferencesStore) {
        self.preferencesStore = preferencesStore
    }

    /// 构造包含常见开发者工具目录的增强 PATH，解决双击 .app 启动时 PATH 过短的问题。
    public nonisolated static func augmentedSearchPaths(basePath: String? = ProcessInfo.processInfo.environment["PATH"]) -> [String] {
        let home = NSHomeDirectory()
        let common = [
            "/opt/homebrew/bin",
            "/opt/homebrew/sbin",
            "/usr/local/bin",
            "\(home)/.local/bin",
            "\(home)/.cargo/bin",
            "\(home)/Library/Python/3.13/bin",
            "\(home)/Library/Python/3.12/bin",
            "\(home)/Library/Python/3.11/bin",
            "/usr/bin",
            "/bin",
            "/usr/sbin",
            "/sbin"
        ]
        var result: [String] = []
        var seen = Set<String>()

        let existing = (basePath ?? "").split(separator: ":").map(String.init)
        for path in existing + common where !path.isEmpty {
            if seen.insert(path).inserted {
                result.append(path)
            }
        }
        return result
    }

    /// 在增强 PATH 或绝对路径中查找可执行文件。
    public nonisolated static func resolveExecutable(_ nameOrPath: String, extraCandidates: [String] = []) -> String? {
        let fm = FileManager.default
        let trimmed = nameOrPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if trimmed.contains("/") {
            let expanded = NSString(string: trimmed).expandingTildeInPath
            return fm.isExecutableFile(atPath: expanded) ? expanded : nil
        }

        for dir in augmentedSearchPaths() {
            let full = (dir as NSString).appendingPathComponent(trimmed)
            if fm.isExecutableFile(atPath: full) {
                return full
            }
        }
        for candidate in extraCandidates {
            let expanded = NSString(string: candidate).expandingTildeInPath
            if fm.isExecutableFile(atPath: expanded) {
                return expanded
            }
        }
        return nil
    }

    /// 执行外部命令（异步、可取消、带超时与输出上限）。
    public func run(
        executable: String,
        arguments: [String] = [],
        additionalEnvironment: [String: String] = [:],
        workingDirectory: URL? = nil,
        timeout: Duration = .seconds(30),
        maxOutputBytes: Int = ProcessHost.defaultMaxOutputBytes
    ) async throws -> ProcessOutput {
        guard let resolvedPath = Self.resolveExecutable(executable) else {
            throw ProcessHostError.executableNotFound(executable)
        }

        let proxyEnv = preferencesStore.load().proxy.environmentOverlay()
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = Self.augmentedSearchPaths(basePath: env["PATH"]).joined(separator: ":")
        for (k, v) in proxyEnv {
            env[k] = v
        }
        for (k, v) in additionalEnvironment {
            env[k] = v
        }

        let clock = ContinuousClock()
        let startInstant = clock.now

        let box = ProcessExecutionBox(
            executablePath: resolvedPath,
            arguments: arguments,
            environment: env,
            workingDirectory: workingDirectory,
            maxOutputBytes: maxOutputBytes
        )
        try box.launch()

        let timeoutSeconds = Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1e18
        let timeoutTask = Task.detached(priority: .utility) {
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled else { return }
            box.triggerTimeoutIfRunning()
        }

        let exitCode = await withTaskCancellationHandler {
            await box.waitForExit()
        } onCancel: {
            box.triggerCancel()
        }

        timeoutTask.cancel()

        let (timedOut, cancelled) = box.flags()
        if timedOut {
            let cmdDisplay = ([URL(fileURLWithPath: resolvedPath).lastPathComponent] + arguments).joined(separator: " ")
            throw ProcessHostError.timedOut(command: cmdDisplay, timeoutSeconds: timeoutSeconds)
        }
        if cancelled || Task.isCancelled {
            throw ProcessHostError.cancelled
        }

        let duration = startInstant.duration(to: clock.now)
        return ProcessOutput(
            exitCode: exitCode,
            stdout: box.stdoutBuffer.string(),
            stderr: box.stderrBuffer.string(),
            duration: duration
        )
    }
}
