import Foundation
import Testing
@testable import ColabCore
@testable import SystemMonitorCore
@testable import ToolboxCore

@Suite("MacToolbox Core & ColabCore Tests")
struct ColabCoreTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MacToolboxTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - ProcessHost Tests

    @Test("ProcessHost injects proxy environment and captures output")
    func processHostInjectsProxyAndCapturesOutput() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let prefStore = ToolboxPreferencesStore(directory: tempDir)
        var prefs = ToolboxPreferences()
        prefs.proxy = ProxyConfiguration(
            enabled: true,
            httpProxy: "http://127.0.0.1:7897",
            httpsProxy: "http://127.0.0.1:7897",
            noProxy: "localhost"
        )
        prefStore.save(prefs)

        let host = ProcessHost(preferencesStore: prefStore)
        let output = try await host.run(
            executable: "/bin/sh",
            arguments: ["-c", "printf '%s|%s' \"$HTTP_PROXY\" \"$NO_PROXY\""],
            timeout: .seconds(5)
        )

        #expect(output.isSuccess)
        #expect(output.stdout == "http://127.0.0.1:7897|localhost")
    }

    @Test("ProcessHost enforces timeout and kills runaway child process")
    func processHostEnforcesTimeout() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let prefStore = ToolboxPreferencesStore(directory: tempDir)
        let host = ProcessHost(preferencesStore: prefStore)

        var gotTimeout = false
        do {
            _ = try await host.run(
                executable: "/bin/sleep",
                arguments: ["5"],
                timeout: .milliseconds(200)
            )
        } catch let error as ProcessHostError {
            if case .timedOut = error {
                gotTimeout = true
            }
        }
        #expect(gotTimeout)
    }

    @Test("ProcessHost truncates oversized output safely")
    func processHostTruncatesLargeOutput() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let prefStore = ToolboxPreferencesStore(directory: tempDir)
        let host = ProcessHost(preferencesStore: prefStore)

        let output = try await host.run(
            executable: "/bin/sh",
            arguments: ["-c", "head -c 2048 /dev/zero | tr '\\0' 'A'"],
            timeout: .seconds(5),
            maxOutputBytes: 128
        )
        #expect(output.isSuccess)
        #expect(output.stdout.contains("[output truncated]"))
        #expect(output.stdout.count < 300)
    }

    // MARK: - Parser Tests

    @Test("CLI parser parses JSON/text usage and never fakes 0 on unknown")
    func parseUsageJSONAndTextAndUnknown() {
        let jsonUsage = ColabCLIParser.parseUsage(from: #"{"balance": 75.25, "burn_rate": 4.82}"#)
        #expect(jsonUsage.balance == 75.25)
        #expect(jsonUsage.burnRatePerHour == 4.82)

        let officialUsage = """
        Current balance: 84.50 compute units
        Usage rate: 1.96/hr
        Active assignments: 1
        """
        let textUsage = ColabCLIParser.parseUsage(from: officialUsage)
        #expect(textUsage.balance == 84.5)
        #expect(textUsage.burnRatePerHour == 1.96)

        // 未知输出绝不伪造为 0
        let unknown = ColabCLIParser.parseUsage(from: "temporary backend maintenance")
        #expect(unknown.balance == nil)
        #expect(!unknown.isKnownAndFresh)
    }

    @Test("CLI parser parses official google-colab-cli 0.8+ sessions and empty state")
    func parseSessionsTextWithExternalMarker() {
        let emptyOut = "[colab] No active sessions found on server."
        #expect(ColabCLIParser.parseSessions(from: emptyOut, managedMetadata: [:]).isEmpty)

        let official = """
        [train-1] m-s-abc123 | Hardware: A100 | Shape: HIGH_RAM | Variant: GPU
        [?] m-s-ext999 | Hardware: T4 | Shape: STANDARD | Variant: GPU
        """
        let meta = [
            "train-1": ManagedSessionRecord(
                name: "train-1",
                accelerator: .a100,
                highRAM: true,
                startedAt: Date().addingTimeInterval(-1800),
                autoStopAt: Date().addingTimeInterval(3600),
                watchdogActive: true
            )
        ]

        let sessions = ColabCLIParser.parseSessions(from: official, managedMetadata: meta)
        #expect(sessions.count == 2)
        #expect(sessions[0].name == "train-1")
        #expect(sessions[0].id == "m-s-abc123")
        #expect(sessions[0].accelerator == .a100)
        #expect(sessions[0].highRAM)
        #expect(sessions[0].managedByApp)
        #expect(sessions[0].watchdogActive)

        #expect(sessions[1].name == "m-s-ext999")
        #expect(sessions[1].accelerator == .t4)
        #expect(!sessions[1].highRAM)
        #expect(!sessions[1].managedByApp)
    }

    // MARK: - CostGuardEngine Tests

    @Test("CostGuard stays idle with zero sessions")
    func costGuardIdleWhenNoSessions() {
        let status = CostGuardEngine.evaluate(
            sessions: [],
            usage: .unknown(reason: "offline"),
            policy: CostGuardPolicy()
        )
        #expect(status == .idle)
    }

    @Test("CostGuard reports cannotVerify when usage is unknown")
    func costGuardCannotVerifyWhenUsageUnknown() {
        let runtime = ColabRuntime(id: "1", name: "exp", accelerator: .t4, managedByApp: true, watchdogActive: true)
        let status = CostGuardEngine.evaluate(
            sessions: [runtime],
            usage: .unknown(reason: "timeout"),
            policy: CostGuardPolicy(balanceFloor: 10)
        )
        let isCannotVerify: Bool = {
            if case .cannotVerify = status { return true }
            return false
        }()
        #expect(isCannotVerify)
    }

    @Test("CostGuard triggers on balance floor and spend cap")
    func costGuardTriggersOnBalanceFloorAndSpendCap() {
        let runtime = ColabRuntime(
            id: "1",
            name: "exp",
            accelerator: .a100,
            estimatedSpent: 5.0,
            managedByApp: true,
            watchdogActive: true
        )
        let lowStatus = CostGuardEngine.evaluate(
            sessions: [runtime],
            usage: .known(balance: 8.5, burnRatePerHour: 11.77, updatedAt: Date()),
            policy: CostGuardPolicy(balanceFloor: 10.0, spendCap: 30.0, autoStopOnTrigger: true)
        )
        let lowTriggered: Bool = {
            if case .triggered(_, let autoStop) = lowStatus { return autoStop }
            return false
        }()
        #expect(lowTriggered)

        let expensiveRuntime = ColabRuntime(
            id: "2",
            name: "exp2",
            accelerator: .a100,
            estimatedSpent: 26.0,
            managedByApp: true,
            watchdogActive: true
        )
        let capStatus = CostGuardEngine.evaluate(
            sessions: [expensiveRuntime],
            usage: .known(balance: 90.0, burnRatePerHour: 11.77, updatedAt: Date()),
            policy: CostGuardPolicy(balanceFloor: 10.0, spendCap: 25.0, autoStopOnTrigger: true)
        )
        let capTriggered: Bool = {
            if case .triggered = capStatus { return true }
            return false
        }()
        #expect(capTriggered)
    }

    // MARK: - Fake CLI End-to-End Test for RealColabBackend (Zero Billing)

    @Test("RealColabBackend end-to-end lifecycle against temporary fake CLI")
    func realColabBackendAgainstFakeCLI() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let stateFile = tempDir.appendingPathComponent("fake-sessions.txt")
        let fakeCLI = tempDir.appendingPathComponent("fake-colab")
        let script = """
        #!/bin/sh
        STATE_FILE="\(stateFile.path)"
        touch "$STATE_FILE"
        case "$1" in
          version|--version)
            echo "Version: 0.8.1-fake"
            exit 0
            ;;
          whoami)
            echo "Auth provider: oauth2"
            echo "Email:         fake.tester@example.com"
            exit 0
            ;;
          usage)
            echo "Current balance: 64.50 compute units"
            echo "Usage rate: 1.96/hr"
            echo "Active assignments: 1"
            exit 0
            ;;
          sessions)
            if [ ! -s "$STATE_FILE" ]; then
              echo "[colab] No active sessions found on server."
            else
              cat "$STATE_FILE"
            fi
            exit 0
            ;;
          new)
            NAME=""
            GPU="CPU"
            while [ $# -gt 0 ]; do
              if [ "$1" = "-s" ]; then shift; NAME="$1"; fi
              if [ "$1" = "--gpu" ]; then shift; GPU="$1"; fi
              shift
            done
            echo "[$NAME] m-s-fake1 | Hardware: $GPU | Shape: STANDARD | Variant: GPU" >> "$STATE_FILE"
            echo "[colab] Session READY."
            exit 0
            ;;
          ssh)
            exit 0
            ;;
          url)
            echo "https://colab.research.google.com/notebooks/empty.ipynb?dbu=%2Ftun%2Fm%2Fm-s-fake1"
            exit 0
            ;;
          stop)
            NAME=""
            while [ $# -gt 0 ]; do
              if [ "$1" = "-s" ]; then shift; NAME="$1"; fi
              shift
            done
            grep -v "^\\[$NAME\\] " "$STATE_FILE" > "${STATE_FILE}.tmp" || true
            mv "${STATE_FILE}.tmp" "$STATE_FILE"
            exit 0
            ;;
          *)
            echo "unknown cmd" >&2
            exit 1
            ;;
        esac
        """
        try script.write(to: fakeCLI, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeCLI.path)

        let prefStore = ToolboxPreferencesStore(directory: tempDir)
        let host = ProcessHost(preferencesStore: prefStore)
        let colabSettingsStore = ColabSettingsStore(directory: tempDir)
        var settings = ColabSettings()
        settings.customCLIPath = fakeCLI.path
        colabSettingsStore.save(settings)

        let backend = RealColabBackend(
            processHost: host,
            settingsStore: colabSettingsStore,
            metadataDirectory: tempDir,
            skipKeychainPrecheck: true
        )

        let env = await backend.checkEnvironment()
        #expect(env.state == .ready(accountEmail: "fake.tester@example.com"))
        #expect(env.cliVersion == "Version: 0.8.1-fake")

        let usage = await backend.fetchUsage()
        #expect(usage.balance == 64.5)

        let started = try await backend.startSession(
            StartSessionRequest(name: "unit-t4", accelerator: .t4, highRAM: false, autoStopMinutes: 60)
        )
        #expect(started.name == "unit-t4")
        #expect(started.watchdogActive)

        let listed = try await backend.fetchSessions()
        #expect(listed.count == 1)
        #expect(listed[0].name == "unit-t4")
        #expect(listed[0].managedByApp)

        let sessionURL = try await backend.fetchSessionURL(name: "unit-t4")
        #expect(sessionURL.host == "colab.research.google.com")

        try await backend.stopSession(name: "unit-t4")
        let afterStop = try await backend.fetchSessions()
        #expect(afterStop.isEmpty)
    }

    // MARK: - TerminalLauncher & Legacy Settings Compatibility Tests

    @Test("TerminalLauncher generates valid zsh script with single-quote escaping and proxy exports")
    func terminalLauncherScriptSyntaxAndEscaping() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let script = TerminalLauncher.scriptContents(
            executable: "/Users/demo/.local/bin/colab",
            arguments: ["whoami", "arg'with'quotes"],
            title: "MacToolbox · 登录 'Google' Colab",
            environment: [
                "HTTP_PROXY": "http://127.0.0.1:7890",
                "HTTPS_PROXY": "http://127.0.0.1:7890"
            ],
            path: "/opt/homebrew/bin:/usr/bin:/bin"
        )

        #expect(script.hasPrefix("#!/bin/zsh\n"))
        #expect(script.contains("export HTTP_PROXY='http://127.0.0.1:7890'"))
        #expect(script.contains("export HTTPS_PROXY='http://127.0.0.1:7890'"))
        #expect(script.contains("'arg'\\''with'\\''quotes'"))

        let scriptFile = tempDir.appendingPathComponent("check-login.command")
        try script.write(to: scriptFile, atomically: true, encoding: .utf8)

        let prefStore = ToolboxPreferencesStore(directory: tempDir)
        let host = ProcessHost(preferencesStore: prefStore)
        let check = try await host.run(
            executable: "/bin/zsh",
            arguments: ["-n", scriptFile.path],
            timeout: .seconds(5)
        )
        #expect(check.isSuccess)
    }

    @Test("ColabSettings decodes legacy JSON containing removed mock fields")
    func colabSettingsDecodesLegacyJSON() throws {
        let legacyJSON = """
        {
          "backendMode": "real",
          "mockScenario": "active_mixed",
          "customCLIPath": "/usr/local/bin/colab",
          "defaultAccelerator": "A100",
          "defaultHighRAM": true,
          "guardPolicy": {
            "activePollIntervalSeconds": 60,
            "autoStopOnTrigger": true,
            "balanceFloor": 12.5,
            "defaultAutoStopMinutes": 180,
            "spendCap": 30.0
          }
        }
        """
        let data = try #require(legacyJSON.data(using: .utf8))
        let decoded = try JSONDecoder().decode(ColabSettings.self, from: data)
        #expect(decoded.customCLIPath == "/usr/local/bin/colab")
        #expect(decoded.defaultAccelerator == .a100)
        #expect(decoded.defaultHighRAM)
        #expect(decoded.guardPolicy.activePollIntervalSeconds == 60)
        #expect(decoded.guardPolicy.balanceFloor == 12.5)
        #expect(decoded.guardPolicy.defaultAutoStopMinutes == 180)
        #expect(decoded.guardPolicy.spendCap == 30.0)
    }

    @Test("ColabScript renders MinerU 4.x vLLM placeholders and produces valid Python remote wrapper")
    func colabScriptRenderingAndPythonWrapper() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let mineruFull = try #require(ColabScript.builtIns.first(where: { $0.id == "builtin-mineru-full-parse" }))
        let rendered = mineruFull.renderedCommand(
            sessionName: "colab-a100-1",
            inputPath: "/content/drive/MyDrive/scans/book.pdf",
            outputPath: "/content/drive/MyDrive/scans_out"
        )
        #expect(rendered.contains("/content/drive/MyDrive/scans/book.pdf"))
        #expect(rendered.contains("/content/drive/MyDrive/scans_out"))
        #expect(rendered.contains("MINERU_MODEL_VLM_ENGINE=vllm"))
        #expect(rendered.contains("mineru-kit parse"))

        let pySource = ColabScript.makeRemoteExecPythonWrapper(shellScript: rendered)
        let pyFile = tempDir.appendingPathComponent("wrapper.py")
        try pySource.write(to: pyFile, atomically: true, encoding: .utf8)

        let prefStore = ToolboxPreferencesStore(directory: tempDir)
        let host = ProcessHost(preferencesStore: prefStore)
        let pyCheck = try await host.run(
            executable: "/usr/bin/python3",
            arguments: ["-m", "py_compile", pyFile.path],
            timeout: .seconds(5)
        )
        #expect(pyCheck.isSuccess)

        let store = ColabScriptStore(directory: tempDir)
        var list = store.load()
        #expect(list.filter(\.isPinned).count == 2)
        #expect(list.filter { !$0.isPinned && $0.category == ColabScript.mineruCategory }.count == 5)
        list.append(ColabScript(name: "Test Custom", summary: "desc", command: "echo hi", category: "语音克隆"))
        store.save(list)

        let reloaded = ColabScriptStore(directory: tempDir).load()
        #expect(reloaded.contains(where: { $0.name == "Test Custom" && $0.category == "语音克隆" && !$0.isPinned }))

        // 兼容旧版未含 category/isPinned 字段的脚本 JSON
        let legacyScriptJSON = """
        {
          "id": "builtin-drive-mount",
          "name": "挂载 Google Drive 网盘",
          "summary": "mount",
          "icon": "externaldrive",
          "tintName": "blue",
          "kind": "cliSubcommand",
          "command": "drivemount -s {{SESSION}} /content/drive",
          "isBuiltIn": true
        }
        """
        let decodedLegacy = try JSONDecoder().decode(ColabScript.self, from: Data(legacyScriptJSON.utf8))
        #expect(decodedLegacy.isPinned)
        #expect(decodedLegacy.category == "基础环境")
    }

    @Test("MarkdownUnpacker extracts Base64 images and generates NotebookLM clean text version")
    func markdownUnpackerExtractsImagesAndCleanText() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // 1x1 透明 PNG 的标准 Base64
        let tinyPNG = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII="
        let mdContent = """
        # 测试电子书

        第一段正文内容。

        ![图1](data:image/png;base64,\(tinyPNG))

        <img src="data:image/jpeg;base64,\(tinyPNG)" alt="图2" />

        第二段包含公式 $E = mc^2$。
        """
        let srcURL = tempDir.appendingPathComponent("SampleBook.md")
        try mdContent.write(to: srcURL, atomically: true, encoding: .utf8)

        let result = try MarkdownUnpacker.unpack(sourceURL: srcURL)
        #expect(result.extractedImageCount == 2)
        #expect(FileManager.default.fileExists(atPath: result.readingDirectoryURL.appendingPathComponent("images/img_001.png").path))
        #expect(FileManager.default.fileExists(atPath: result.readingDirectoryURL.appendingPathComponent("images/img_002.jpg").path))

        let readingText = try String(contentsOf: result.readingMarkdownURL, encoding: .utf8)
        #expect(readingText.contains("images/img_001.png"))
        #expect(readingText.contains("images/img_002.jpg"))
        #expect(!readingText.contains("data:image/"))

        let nbText = try String(contentsOf: result.notebookLMURL, encoding: .utf8)
        #expect(nbText.contains("测试电子书"))
        #expect(nbText.contains("$E = mc^2$"))
        #expect(!nbText.contains("data:image/"))
        #expect(!nbText.contains("![图1]"))
    }

    @Test("ColabCLIHistoryImporter parses colab-cli jsonl logs and ColabHistoryStore deduplicates")
    func colabHistoryImportAndDedup() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let cliHistDir = tempDir.appendingPathComponent("cli-history", isDirectory: true)
        try FileManager.default.createDirectory(at: cliHistDir, withIntermediateDirectories: true)

        let jsonl = """
        {"timestamp":"2026-12-15T07:07:47.639432+00:00","event_type":"session_created","endpoint":"m-s-1","variant":"GPU","accelerator":"A100","machine_shape":"HIGH_RAM"}
        {"timestamp":"2026-12-15T07:15:10.708743+00:00","event_type":"drive_auth_success"}
        {"timestamp":"2026-12-15T07:58:01.823873+00:00","event_type":"execution","code":"print(1)"}
        {"timestamp":"2026-12-15T08:00:20.748818+00:00","event_type":"session_terminated","reason":"user_requested"}
        """
        try jsonl.write(
            to: cliHistDir.appendingPathComponent("colab-a100-demo.jsonl"),
            atomically: true,
            encoding: .utf8
        )

        let store = ColabHistoryStore(directory: tempDir, cliHistoryDirectory: cliHistDir)
        let entries = store.load()
        #expect(entries.count == 1)
        let first = try #require(entries.first)
        #expect(first.sessionName == "colab-a100-demo")
        #expect(first.accelerator == .a100)
        #expect(first.highRAM)
        #expect(first.mountedDrive)
        #expect(first.executionCount == 1)
        #expect(first.durationSeconds > 3100 && first.durationSeconds < 3200)
        #expect(first.estimatedSpentCU > 10.0 && first.estimatedSpentCU < 11.0)

        // 重复同步不会产生重复条目
        let afterResync = store.syncFromCLILogs()
        #expect(afterResync.count == 1)
    }

    @Test("MinerURemoteScripts generates syntactically valid Python for all stages including embedded PDF worker")
    func mineruRemoteScriptsValidPythonAndConfigPersistence() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let prefStore = ToolboxPreferencesStore(directory: tempDir)
        let host = ProcessHost(preferencesStore: prefStore)

        let scripts: [(String, String)] = [
            ("verify_gpu.py", MinerURemoteScripts.verifyGPU()),
            ("check_drive.py", MinerURemoteScripts.checkDriveMounted()),
            ("discover.py", MinerURemoteScripts.discoverInputPDFs(driveInputPath: "/content/drive/MyDrive/in's")),
            ("install.py", MinerURemoteScripts.installDependencies(exportSearchablePDF: true)),
            ("smoke.py", MinerURemoteScripts.runSmokeTest(inputPDF: "/content/drive/MyDrive/book.pdf")),
            ("job.py", MinerURemoteScripts.startBookConversionJob(
                inputPDF: "/content/drive/MyDrive/book.pdf",
                driveOutputDir: "/content/drive/MyDrive/out",
                exportSearchablePDF: true,
                keepRawMarkdown: false
            )),
            ("poll.py", MinerURemoteScripts.pollJobStatus())
        ]

        for (name, code) in scripts {
            let fileURL = tempDir.appendingPathComponent(name)
            try code.write(to: fileURL, atomically: true, encoding: .utf8)
            let check = try await host.run(
                executable: "/usr/bin/python3",
                arguments: ["-m", "py_compile", fileURL.path],
                timeout: .seconds(5)
            )
            #expect(check.isSuccess, "py_compile failed for \(name): \(check.stderr)")
        }

        // 进一步提取 job.py 内部嵌入的 worker_code 并验证其 Python 语法（含 Chromium PDF 导出逻辑）
        let jobFile = tempDir.appendingPathComponent("job.py")
        let extractAndCompile = """
        import ast, sys
        tree = ast.parse(open(sys.argv[1], encoding="utf-8").read())
        worker = None
        for node in tree.body:
            if isinstance(node, ast.Assign):
                for t in node.targets:
                    if isinstance(t, ast.Name) and t.id == "worker_code":
                        worker = ast.literal_eval(node.value)
        assert worker is not None, "worker_code not found"
        ast.parse(worker)
        print("WORKER_AST_OK")
        """
        let workerCheck = try await host.run(
            executable: "/usr/bin/python3",
            arguments: ["-c", extractAndCompile, jobFile.path],
            timeout: .seconds(5)
        )
        #expect(workerCheck.isSuccess, "Embedded worker_code syntax error: \(workerCheck.stderr)")
        #expect(workerCheck.stdout.contains("WORKER_AST_OK"))

        // 验证配置持久化
        let cfgStore = MinerUAutomationConfigStore(directory: tempDir)
        var cfg = cfgStore.load()
        cfg.driveInputPath = "/content/drive/MyDrive/scans"
        cfg.exportSearchablePDF = true
        cfg.autoStopOnFailure = true
        cfgStore.save(cfg)

        let reloaded = MinerUAutomationConfigStore(directory: tempDir).load()
        #expect(reloaded.driveInputPath == "/content/drive/MyDrive/scans")
        #expect(reloaded.exportSearchablePDF)
        #expect(reloaded.autoStopOnFailure)
    }

    // MARK: - SystemMonitorCore Native Sampling Tests

    @Test("NativeMetricsSampler reads real macOS CPU, memory, disk and thermal sensors safely")
    func nativeMetricsSamplerReadsHardwareSafely() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let sampler = NativeMetricsSampler()
        // 连续两次采样以计算 CPU / 网络差分，并验证零崩溃与合理边界
        _ = await sampler.sample()
        try await Task.sleep(for: .milliseconds(120))
        let snap = await sampler.sample()

        #expect(snap.cpu.coreCount > 0)
        #expect(snap.cpu.perCoreUsage.count == snap.cpu.coreCount)
        #expect(snap.cpu.totalUsage >= 0.0 && snap.cpu.totalUsage <= 1.0)

        #expect(snap.memory.totalBytes > 0)
        #expect(snap.memory.usedBytes > 0)
        #expect(snap.memory.usedBytes <= snap.memory.totalBytes)
        #expect(snap.memory.usedRatio > 0.0 && snap.memory.usedRatio <= 1.0)

        #expect(snap.disk.totalBytes > 0)
        #expect(snap.disk.availableBytes <= snap.disk.totalBytes)

        if let temp = snap.thermal.primaryCelsius {
            #expect(temp >= 10.0 && temp <= 125.0)
        }

        // 验证原生 libproc 进程聚合排行
        #expect(!snap.topMemoryApps.isEmpty)
        #expect(snap.topMemoryApps.count <= 8)
        #expect((snap.topMemoryApps.first?.memoryBytes ?? 0) > 0)

        // 验证默认配置：顶部不显示温度、显示网速
        let defaultSettings = SystemMonitorSettings()
        #expect(defaultSettings.showCPU)
        #expect(defaultSettings.showMemory)
        #expect(!defaultSettings.showTemperature)
        #expect(defaultSettings.showNetwork)

        // 验证 v1 旧配置自动迁移为关闭温度、开启网速
        let legacyV1JSON = """
        {"showInMenuBar":true,"menuBarStyle":"compactTwoLine","showCPU":true,"showMemory":true,"showTemperature":true,"showNetwork":false,"refreshIntervalSeconds":2}
        """
        let migrated = try JSONDecoder().decode(SystemMonitorSettings.self, from: Data(legacyV1JSON.utf8))
        #expect(!migrated.showTemperature)
        #expect(migrated.showNetwork)

        // 验证系统监控设置持久化
        let settingsStore = SystemMonitorSettingsStore(directory: tempDir)
        var settings = settingsStore.load()
        settings.menuBarStyle = .singleLine
        settings.showTemperature = true
        settings.refreshIntervalSeconds = 1.0
        settingsStore.save(settings)

        let reloaded = SystemMonitorSettingsStore(directory: tempDir).load()
        #expect(reloaded.menuBarStyle == .singleLine)
        #expect(reloaded.showTemperature)
        #expect(reloaded.refreshIntervalSeconds == 1.0)
    }

    @Test("AirDropDiscoverableMode parses values and reads host state without mutation")
    func airDropModeParsingAndReadOnlyProbe() {
        #expect(AirDropDiscoverableMode.parse(from: "Everyone") == .everyone)
        #expect(AirDropDiscoverableMode.parse(from: "Contacts Only") == .contactsOnly)
        #expect(AirDropDiscoverableMode.parse(from: "Off") == .off)
        #expect(AirDropDiscoverableMode.parse(from: nil) == .off)
        #expect(AirDropDiscoverableMode.everyone.isEnabled)
        #expect(!AirDropDiscoverableMode.off.isEnabled)

        // 只读检查本机当前状态不崩溃、不修改任何系统设置
        let current = AirDropService.readCurrentMode()
        #expect(AirDropDiscoverableMode.allCases.contains(current))
    }

    @Test("AppleSMCReader decodes Intel sp78 temperature, fpe2 fan RPM, and flt values accurately")
    func appleSMCDecodingAndProcessProtection() async {
        // sp78: 0x41 0x80 => 65.5 °C (Intel CPU 温度经典格式)
        let sp78 = AppleSMCReader.fourCharCode("sp78")!
        let temp = AppleSMCReader.decodeSMCValue(typeCode: sp78, bytes: [0x41, 0x80])
        #expect(temp == 65.5)

        // fpe2: 2400 RPM => 2400 * 4 = 9600 = 0x2580 (Intel 风扇 RPM 格式)
        let fpe2 = AppleSMCReader.fourCharCode("fpe2")!
        let rpm = AppleSMCReader.decodeSMCValue(typeCode: fpe2, bytes: [0x25, 0x80])
        #expect(rpm == 2400.0)

        // flt : 32-bit little-endian float 48.25
        let flt = AppleSMCReader.fourCharCode("flt ")!
        let bits = Float(48.25).bitPattern
        let fltBytes: [UInt8] = [
            UInt8(bits & 0xFF),
            UInt8((bits >> 8) & 0xFF),
            UInt8((bits >> 16) & 0xFF),
            UInt8((bits >> 24) & 0xFF)
        ]
        let fltVal = AppleSMCReader.decodeSMCValue(typeCode: flt, bytes: fltBytes)
        #expect(fltVal == 48.25)

        // ui8 : fan count = 2
        let ui8 = AppleSMCReader.fourCharCode("ui8 ")!
        #expect(AppleSMCReader.decodeSMCValue(typeCode: ui8, bytes: [2]) == 2.0)

        // 进程保护校验：Finder / WindowServer / MacToolbox 自身受保护
        let finder = AppUsageItem(id: "finder", name: "Finder", appBundlePath: nil, cpuPercent: 1, memoryBytes: 100, processCount: 1, pids: [99999])
        let selfItem = AppUsageItem(id: "self", name: "Any", appBundlePath: nil, cpuPercent: 1, memoryBytes: 100, processCount: 1, pids: [ProcessInfo.processInfo.processIdentifier])
        let chrome = AppUsageItem(id: "chrome", name: "Google Chrome", appBundlePath: "/Applications/Google Chrome.app", cpuPercent: 10, memoryBytes: 100, processCount: 3, pids: [88888])

        let isFinderProtected = await MainActor.run { ProcessTerminator.isProtected(finder) }
        let isSelfProtected = await MainActor.run { ProcessTerminator.isProtected(selfItem) }
        let isChromeProtected = await MainActor.run { ProcessTerminator.isProtected(chrome) }
        #expect(isFinderProtected)
        #expect(isSelfProtected)
        #expect(!isChromeProtected)
    }
}
