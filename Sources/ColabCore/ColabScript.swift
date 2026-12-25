import Foundation

/// 远端脚本执行方式。
public enum ColabScriptKind: String, Codable, Sendable, CaseIterable {
    /// 直接调用 `colab` CLI 子命令（`command` 中使用空白分隔参数，支持 `{{SESSION}}` 占位符）。
    case cliSubcommand
    /// 在远端 Colab VM 上通过 `colab exec -s <session> -f <wrapper.py>` 执行 Bash 脚本（支持 `{{INPUT_PATH}}` / `{{OUTPUT_PATH}}`）。
    case remoteShell
}

/// 可针对选中 Colab 会话一键运行的脚本条目（支持固定环境工具与按场景分组的工作流脚本）。
public struct ColabScript: Identifiable, Codable, Sendable, Equatable {
    public let id: String
    public var name: String
    public var summary: String
    public var icon: String
    public var tintName: String
    public var kind: ColabScriptKind
    public var command: String
    /// 所属场景分类（如 "PDF 转换 · MinerU"、"语音克隆"）。固定工具属于 "基础环境"。
    public var category: String
    /// true 表示固定在脚本工作台最上方的常驻环境操作（如挂载网盘、检查 GPU）。
    public var isPinned: Bool
    /// 若非空，表示该脚本接受输入/输出路径参数（如 MinerU PDF 转换）。
    public var defaultInputPath: String?
    public var defaultOutputPath: String?
    public var isBuiltIn: Bool

    public init(
        id: String = UUID().uuidString,
        name: String,
        summary: String,
        icon: String = "terminal.fill",
        tintName: String = "blue",
        kind: ColabScriptKind = .remoteShell,
        command: String,
        category: String = "自定义",
        isPinned: Bool = false,
        defaultInputPath: String? = nil,
        defaultOutputPath: String? = nil,
        isBuiltIn: Bool = false
    ) {
        self.id = id
        self.name = name
        self.summary = summary
        self.icon = icon
        self.tintName = tintName
        self.kind = kind
        self.command = command
        self.category = category
        self.isPinned = isPinned
        self.defaultInputPath = defaultInputPath
        self.defaultOutputPath = defaultOutputPath
        self.isBuiltIn = isBuiltIn
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, summary, icon, tintName, kind, command
        case category, isPinned, defaultInputPath, defaultOutputPath, isBuiltIn
    }

    /// 兼容旧版 colab-scripts.json（缺失 category / isPinned 时自动推断）。
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let id = try c.decode(String.self, forKey: .id)
        self.id = id
        self.name = try c.decode(String.self, forKey: .name)
        self.summary = try c.decode(String.self, forKey: .summary)
        self.icon = try c.decode(String.self, forKey: .icon)
        self.tintName = try c.decode(String.self, forKey: .tintName)
        self.kind = try c.decode(ColabScriptKind.self, forKey: .kind)
        self.command = try c.decode(String.self, forKey: .command)
        self.defaultInputPath = try c.decodeIfPresent(String.self, forKey: .defaultInputPath)
        self.defaultOutputPath = try c.decodeIfPresent(String.self, forKey: .defaultOutputPath)
        self.isBuiltIn = try c.decodeIfPresent(Bool.self, forKey: .isBuiltIn) ?? false

        if let decodedPinned = try c.decodeIfPresent(Bool.self, forKey: .isPinned) {
            self.isPinned = decodedPinned
        } else {
            self.isPinned = (id == "builtin-drive-mount" || id == "builtin-gpu-disk-check")
        }

        if let decodedCategory = try c.decodeIfPresent(String.self, forKey: .category), !decodedCategory.isEmpty {
            self.category = decodedCategory
        } else if id == "builtin-drive-mount" || id == "builtin-gpu-disk-check" {
            self.category = "基础环境"
        } else if id.contains("mineru") {
            self.category = "PDF 转换 · MinerU"
        } else {
            self.category = "自定义"
        }
    }

    public var acceptsPaths: Bool {
        defaultInputPath != nil || defaultOutputPath != nil
    }

    /// 将多行 Bash 脚本包装为通过 `colab exec -f` 运行的 Python 执行器（Base64 传输避免任何引号转义问题）。
    public static func makeRemoteExecPythonWrapper(shellScript: String) -> String {
        let b64 = Data(shellScript.utf8).base64EncodedString()
        return """
        import base64, subprocess, sys
        script = base64.b64decode("\(b64)").decode("utf-8")
        proc = subprocess.run(["bash", "-c", script])
        if proc.returncode != 0:
            sys.exit(proc.returncode)
        """
    }

    /// 渲染脚本内容（替换路径等占位符）。
    public func renderedCommand(sessionName: String, inputPath: String? = nil, outputPath: String? = nil) -> String {
        let resolvedIn = (inputPath?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? defaultInputPath ?? ""
        let resolvedOut = (outputPath?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? defaultOutputPath ?? ""
        return command
            .replacingOccurrences(of: "{{SESSION}}", with: sessionName)
            .replacingOccurrences(of: "{{INPUT_PATH}}", with: resolvedIn)
            .replacingOccurrences(of: "{{OUTPUT_PATH}}", with: resolvedOut)
    }

    public static let mineruCategory = "PDF 转换 · MinerU"

    /// 内置脚本列表：2 个固定基础环境工具 + 实战验证的 MinerU 4.x (vLLM) 五步影印 PDF 工作流。
    public static let builtIns: [ColabScript] = [
        // MARK: 固定基础环境工具（永远置顶显示）
        ColabScript(
            id: "builtin-drive-mount",
            name: "挂载 Google Drive",
            summary: "挂载到 /content/drive/MyDrive（授权账号需与 colab whoami 一致）",
            icon: "externaldrive.badge.icloud",
            tintName: "blue",
            kind: .cliSubcommand,
            command: "drivemount -s {{SESSION}} /content/drive",
            category: "基础环境",
            isPinned: true,
            isBuiltIn: true
        ),
        ColabScript(
            id: "builtin-gpu-disk-check",
            name: "检查 GPU 与网盘",
            summary: "核实真实显卡显存（避免掉回 CPU）及网盘挂载状态",
            icon: "cpu.fill",
            tintName: "green",
            kind: .remoteShell,
            command: """
            echo "=== 1. 核实真实 GPU ==="
            nvidia-smi || echo "⚠️ 无 GPU（当前为 CPU 运行时）"
            echo
            echo "=== 2. 磁盘与 Google Drive 挂载 ==="
            df -h /content /content/drive 2>/dev/null || df -h /content
            if [ -d "/content/drive/MyDrive" ]; then
              echo "✅ Google Drive 已挂载：/content/drive/MyDrive"
            else
              echo "ℹ️ Google Drive 尚未挂载"
            fi
            """,
            category: "基础环境",
            isPinned: true,
            isBuiltIn: true
        ),

        // MARK: 场景工作流 — PDF 转换 · MinerU 4.x (vLLM)
        ColabScript(
            id: "builtin-install-mineru",
            name: "1. 安装 MinerU 4.x (vLLM) 并下载权重",
            summary: "安装 mineru[full]>=4.0,<5 与 pypdf，下载并校验 vLLM 权重到 Colab 本地高速盘（严禁写网盘）",
            icon: "arrow.down.circle.fill",
            tintName: "purple",
            kind: .remoteShell,
            command: """
            set -e
            echo "=== 1. 检查真实 GPU（推荐 A100 或 L4）==="
            nvidia-smi --query-gpu=name,memory.total --format=csv,noheader
            echo
            echo "=== 2. 安装 mineru[full]>=4.0,<5 与 pypdf ==="
            pip install -U "mineru[full]>=4.0,<5" pypdf
            echo
            echo "=== 3. 下载并校验 vLLM 模型权重到 Colab 本地盘 ==="
            mineru-kit models download --tier standard --small-backend torch --vlm-engine vllm --source huggingface
            mineru-kit models verify --tier standard --small-backend torch --vlm-engine vllm
            echo
            echo "=== 4. 确认生效引擎为 vllm ==="
            mineru-kit models show --small-backend torch --vlm-engine vllm
            echo
            echo "✅ MinerU 4.x (vLLM) 就绪！建议先运行「2. 10 页样本冒烟测试」确认速度与排版质量。"
            """,
            category: mineruCategory,
            isPinned: false,
            isBuiltIn: true
        ),
        ColabScript(
            id: "builtin-mineru-sample-10p",
            name: "2. 10 页样本冒烟测试（推荐）",
            summary: "自动从输入 PDF 的 1/3 处截取 10 页用 vLLM 试跑，预览前 30 行正文确认速度与识别质量",
            icon: "doc.viewfinder",
            tintName: "blue",
            kind: .remoteShell,
            command: """
            set -e
            INPUT_PDF='{{INPUT_PATH}}'
            if [ ! -f "$INPUT_PDF" ]; then
              echo "❌ 找不到输入 PDF 文件：$INPUT_PDF"
              echo "请先挂载 Google Drive，并在上方「目标文件设置」填入完整的 .pdf 路径（建议文件名不含空格和 + 号）。"
              exit 1
            fi

            echo "=== 1. 从全书 1/3 处截取 10 页样本 ==="
            python3 - "$INPUT_PDF" << 'PYEOF'
            import sys
            from pypdf import PdfReader, PdfWriter
            src = sys.argv[1]
            dst = "/content/sample_10p.pdf"
            r = PdfReader(src)
            w = PdfWriter()
            mid = len(r.pages) // 3
            for p in range(mid, min(mid + 10, len(r.pages))):
                w.add_page(r.pages[p])
            with open(dst, "wb") as f:
                w.write(f)
            print(f"Total pages: {len(r.pages)}, sampled: {len(w.pages)} (from page {mid + 1})")
            PYEOF

            echo
            echo "=== 2. 使用 vLLM 引擎解析 10 页样本 ==="
            MINERU_MODEL_SMALL_BACKEND=torch MINERU_MODEL_VLM_ENGINE=vllm \
              mineru-kit parse /content/sample_10p.pdf \
              -o /content/sample_out.md \
              --tier standard

            echo
            echo "=== 3. 正文前 30 行抽样（已过滤图片行）==="
            grep -vE '^\\s*$|^\\s*!\\[' /content/sample_out.md | head -n 30
            echo
            echo "✅ 若 VLM 速度正常且文字/公式清晰，即可运行「3. 后台全书转换并落盘网盘」。"
            """,
            category: mineruCategory,
            isPinned: false,
            defaultInputPath: "/content/drive/MyDrive/mineru_in/book.pdf",
            defaultOutputPath: "/content/drive/MyDrive/mineru_out",
            isBuiltIn: true
        ),
        ColabScript(
            id: "builtin-mineru-full-parse",
            name: "3. 后台全书转换并落盘网盘",
            summary: "nohup 后台先写入本地高速盘 /content/out，全部完成后自动拷贝回网盘并 sync（防断连）",
            icon: "doc.text.viewfinder",
            tintName: "orange",
            kind: .remoteShell,
            command: """
            set -e
            INPUT_PDF='{{INPUT_PATH}}'
            OUTPUT_DIR='{{OUTPUT_PATH}}'

            if [ ! -f "$INPUT_PDF" ]; then
              echo "❌ 找不到输入 PDF 文件：$INPUT_PDF"
              exit 1
            fi
            if [[ "$OUTPUT_DIR" == /content/drive/* ]] && [ ! -d "/content/drive/MyDrive" ]; then
              echo "❌ 尚未挂载 Google Drive，请先点击上方「挂载 Google Drive」。"
              exit 1
            fi

            BOOK_NAME="$(basename "$INPUT_PDF" .pdf)"
            mkdir -p /content/out "$OUTPUT_DIR"

            cat > /content/run_mineru_job.sh << JOBEOF
            #!/bin/bash
            set -e
            echo "=== [$(date '+%H:%M:%S')] 开始解析: $BOOK_NAME ==="
            MINERU_MODEL_SMALL_BACKEND=torch MINERU_MODEL_VLM_ENGINE=vllm \
              mineru-kit parse "$INPUT_PDF" \
              -o "/content/out/${BOOK_NAME}.md" \
              --tier standard
            cp -f "/content/out/${BOOK_NAME}.md" "${OUTPUT_DIR}/${BOOK_NAME}.md"
            sync
            echo "=== ALL DONE AND SAVED TO DRIVE: ${OUTPUT_DIR}/${BOOK_NAME}.md ==="
            JOBEOF
            chmod +x /content/run_mineru_job.sh

            nohup /content/run_mineru_job.sh > /content/parse.log 2>&1 < /dev/null &
            PID=$!
            echo "$PID" > /content/parse.pid
            echo "✅ 已在后台启动全书转换任务（PID: $PID）"
            echo "输入文件：$INPUT_PDF"
            echo "输出目标：${OUTPUT_DIR}/${BOOK_NAME}.md"
            echo "日志文件：/content/parse.log"
            echo
            echo "提示：你可以关闭此窗口，随时点击「4. 监控转换进度」安全查看实时日志（不占用 SSH 连接）。"
            sleep 3
            tail -n 20 /content/parse.log 2>/dev/null || true
            """,
            category: mineruCategory,
            isPinned: false,
            defaultInputPath: "/content/drive/MyDrive/mineru_in/book.pdf",
            defaultOutputPath: "/content/drive/MyDrive/mineru_out",
            isBuiltIn: true
        ),
        ColabScript(
            id: "builtin-mineru-monitor",
            name: "4. 监控转换进度（零 429 冲突）",
            summary: "通过 colab exec 通道查看后台进程状态、GPU 利用率与 /content/parse.log 最新 40 行",
            icon: "gauge.with.dots.needle.67percent",
            tintName: "green",
            kind: .remoteShell,
            command: """
            echo "=== 后台任务状态 ==="
            if [ -f /content/parse.pid ] && ps -p "$(cat /content/parse.pid)" >/dev/null 2>&1; then
              echo "🟢 正在运行 (PID: $(cat /content/parse.pid))"
            else
              echo "⚪️ 后台任务已结束或尚未启动"
            fi
            echo
            echo "=== GPU 利用率 ==="
            nvidia-smi --query-gpu=name,utilization.gpu,memory.used,memory.total --format=csv,noheader 2>/dev/null || true
            echo
            echo "=== /content/parse.log 最新 40 行 ==="
            tail -n 40 /content/parse.log 2>/dev/null || echo "（尚无日志文件）"
            """,
            category: mineruCategory,
            isPinned: false,
            isBuiltIn: true
        ),
        ColabScript(
            id: "builtin-mineru-verify-output",
            name: "5. 停机前 5 秒正文验货",
            summary: "sync 刷新网盘缓存，统计输出体积、插图数与纯文本大小，并抽样正文；验完请立刻停止实例",
            icon: "checkmark.shield.fill",
            tintName: "blue",
            kind: .remoteShell,
            command: """
            set -e
            INPUT_PDF='{{INPUT_PATH}}'
            OUTPUT_DIR='{{OUTPUT_PATH}}'
            BOOK_NAME="$(basename "$INPUT_PDF" .pdf)"
            TARGET_MD="${OUTPUT_DIR}/${BOOK_NAME}.md"

            sync
            if [ ! -f "$TARGET_MD" ]; then
              echo "❌ 网盘中尚未找到输出文件：$TARGET_MD"
              echo "提示：请先运行「4. 监控转换进度」确认是否已打印 ALL DONE。"
              exit 1
            fi

            ls -lh "$TARGET_MD"
            python3 - "$TARGET_MD" << 'PYEOF'
            import re, sys
            p = sys.argv[1]
            text = open(p, encoding="utf-8").read()
            pat = r"data:image/[a-zA-Z0-9.+-]+;base64,[A-Za-z0-9+/=]+"
            imgs = re.findall(pat, text)
            clean = re.sub(pat, "[BASE64_IMG]", text)
            print(f"Total: {len(text)/1e6:.2f} MB | Images: {len(imgs)} | Pure text: {len(clean)/1e6:.2f} MB")
            mid = len(clean) // 2
            print("--- Middle Sample (500 chars) ---\\n" + clean[mid:mid+500])
            PYEOF
            echo
            echo "⚠️ 验货无误后，请立刻回到 MacToolbox 点击「停止」销毁 GPU 实例止损！"
            echo "随后从 Google Drive 下载 ${BOOK_NAME}.md 到本机，使用下方「本地解包」生成 NotebookLM 版与独立插图阅读版。"
            """,
            category: mineruCategory,
            isPinned: false,
            defaultInputPath: "/content/drive/MyDrive/mineru_in/book.pdf",
            defaultOutputPath: "/content/drive/MyDrive/mineru_out",
            isBuiltIn: true
        )
    ]
}

/// 脚本列表本地持久化（~/Library/Application Support/MacToolbox/colab-scripts.json）。
public final class ColabScriptStore: @unchecked Sendable {
    private let fileURL: URL
    private let lock = NSLock()
    private var cached: [ColabScript]

    public init(directory: URL? = nil) {
        let baseDir: URL
        if let directory {
            baseDir = directory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
            baseDir = appSupport.appendingPathComponent("MacToolbox", isDirectory: true)
        }
        self.fileURL = baseDir.appendingPathComponent("colab-scripts.json", isDirectory: false)
        self.cached = Self.loadMerged(from: self.fileURL)
    }

    public func load() -> [ColabScript] {
        lock.withLock { cached }
    }

    public func save(_ scripts: [ColabScript]) {
        lock.withLock { cached = scripts }
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(scripts)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            // Non-fatal; in-memory state remains valid.
        }
    }

    private static func loadMerged(from url: URL) -> [ColabScript] {
        guard let data = try? Data(contentsOf: url),
              let saved = try? JSONDecoder().decode([ColabScript].self, from: data),
              !saved.isEmpty else {
            return ColabScript.builtIns
        }

        // 内置脚本始终升级为最新定义，但保留用户改过的输入/输出路径；同时完整保留所有用户自定义脚本。
        let savedByID = Dictionary(uniqueKeysWithValues: saved.map { ($0.id, $0) })
        let upgradedBuiltIns = ColabScript.builtIns.map { builtIn -> ColabScript in
            var copy = builtIn
            if let old = savedByID[builtIn.id] {
                if builtIn.defaultInputPath != nil, let oldIn = old.defaultInputPath, !oldIn.isEmpty {
                    copy.defaultInputPath = oldIn
                }
                if builtIn.defaultOutputPath != nil, let oldOut = old.defaultOutputPath, !oldOut.isEmpty {
                    copy.defaultOutputPath = oldOut
                }
            }
            return copy
        }
        let customScripts = saved.filter { !$0.isBuiltIn }
        return upgradedBuiltIns + customScripts
    }
}
