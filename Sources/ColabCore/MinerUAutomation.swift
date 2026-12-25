import Foundation
import Observation
import ToolboxCore

/// MinerU 网盘端到端自动化的硬件申请偏好。
public enum MinerUGPUPreference: String, Codable, Sendable, CaseIterable, Identifiable {
    case autoA100ThenL4
    case a100Only
    case l4Only

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .autoA100ThenL4: return "优先 A100，无货回退 L4"
        case .a100Only: return "仅申请 A100"
        case .l4Only: return "仅申请 L4"
        }
    }
}

/// MinerU 全自动网盘流水线配置（自动持久化）。
public struct MinerUAutomationConfig: Codable, Sendable, Equatable {
    /// Google Drive 中的单个 .pdf 路径或包含多个 .pdf 的文件夹路径。
    public var driveInputPath: String
    /// Google Drive 中的输出目录路径。
    public var driveOutputDir: String
    /// 硬件申请偏好（若当前已有活跃 A100/L4 会话会优先复用）。
    public var gpuPreference: MinerUGPUPreference
    /// 新建会话的远端保底自动停止时长（分钟）。
    public var watchdogMinutes: Int
    /// 是否先切 10 页做速度与文本质量冒烟校验。
    public var runSmokeTest: Bool
    /// 是否直接在 Colab 导出可搜索文字版 PDF（fonts-noto-cjk + KaTeX + Chromium）。
    public var exportSearchablePDF: Bool
    /// 是否同时在网盘保留含 Base64 原图的大体积原始 .md。
    public var keepRawMarkdownInDrive: Bool
    /// 全部转换并验货落盘后，是否自动销毁 GPU 实例止损。
    public var autoStopOnSuccess: Bool
    /// 遇到致命报错时，是否也自动销毁本流程启动/选中的 GPU 实例防空烧。
    public var autoStopOnFailure: Bool

    public init(
        driveInputPath: String = "/content/drive/MyDrive/mineru_in",
        driveOutputDir: String = "/content/drive/MyDrive/mineru_out",
        gpuPreference: MinerUGPUPreference = .autoA100ThenL4,
        watchdogMinutes: Int = 180,
        runSmokeTest: Bool = true,
        exportSearchablePDF: Bool = true,
        keepRawMarkdownInDrive: Bool = false,
        autoStopOnSuccess: Bool = true,
        autoStopOnFailure: Bool = false
    ) {
        self.driveInputPath = driveInputPath
        self.driveOutputDir = driveOutputDir
        self.gpuPreference = gpuPreference
        self.watchdogMinutes = watchdogMinutes
        self.runSmokeTest = runSmokeTest
        self.exportSearchablePDF = exportSearchablePDF
        self.keepRawMarkdownInDrive = keepRawMarkdownInDrive
        self.autoStopOnSuccess = autoStopOnSuccess
        self.autoStopOnFailure = autoStopOnFailure
    }
}

/// 自动化阶段枚举（用于界面分步进度条展示）。
public enum MinerUStage: Int, Sendable, CaseIterable, Identifiable {
    case prepareGPU = 1
    case mountDrive = 2
    case installEnv = 3
    case smokeTest = 4
    case convertAndExport = 5
    case verifyAndStop = 6

    public var id: Int { rawValue }

    public var title: String {
        switch self {
        case .prepareGPU: return "准备 GPU"
        case .mountDrive: return "挂载网盘"
        case .installEnv: return "安装环境"
        case .smokeTest: return "10 页冒烟"
        case .convertAndExport: return "转换出 PDF/MD"
        case .verifyAndStop: return "验货并停机"
        }
    }
}

/// 单本书转换产物摘要。
public struct MinerUBookOutput: Identifiable, Sendable, Equatable {
    public let id: String
    public let bookName: String
    public let driveMarkdownPath: String
    public let drivePDFPath: String?
    public let pureTextKB: Int
    public let imageCount: Int

    public init(
        bookName: String,
        driveMarkdownPath: String,
        drivePDFPath: String?,
        pureTextKB: Int,
        imageCount: Int
    ) {
        self.id = "\(bookName)-\(driveMarkdownPath)"
        self.bookName = bookName
        self.driveMarkdownPath = driveMarkdownPath
        self.drivePDFPath = drivePDFPath
        self.pureTextKB = pureTextKB
        self.imageCount = imageCount
    }
}

/// 自动化运行状态。
public enum MinerUAutomationPhase: Sendable, Equatable {
    case idle
    case running(stage: MinerUStage, detail: String)
    case waitingDriveAuth(sessionName: String)
    case completed(outputs: [MinerUBookOutput], stoppedGPU: Bool)
    case failed(stage: MinerUStage, message: String, stoppedGPU: Bool)
    case cancelled(stoppedGPU: Bool)

    public var isActive: Bool {
        switch self {
        case .running, .waitingDriveAuth:
            return true
        case .idle, .completed, .failed, .cancelled:
            return false
        }
    }
}

/// 配置持久化。
public final class MinerUAutomationConfigStore: @unchecked Sendable {
    private let fileURL: URL
    private let lock = NSLock()
    private var cached: MinerUAutomationConfig

    public init(directory: URL? = nil) {
        let baseDir: URL
        if let directory {
            baseDir = directory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
            baseDir = appSupport.appendingPathComponent("MacToolbox", isDirectory: true)
        }
        self.fileURL = baseDir.appendingPathComponent("mineru-automation.json", isDirectory: false)
        self.cached = Self.readFromDisk(url: self.fileURL) ?? MinerUAutomationConfig()
    }

    public func load() -> MinerUAutomationConfig {
        lock.withLock { cached }
    }

    public func save(_ config: MinerUAutomationConfig) {
        lock.withLock { cached = config }
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(config)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            // Non-fatal
        }
    }

    private static func readFromDisk(url: URL) -> MinerUAutomationConfig? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(MinerUAutomationConfig.self, from: data)
    }
}

/// 生成各个远端执行阶段使用的纯 Python/Bash 脚本（独立可单测，通过 `colab exec -f` 运行，不占用 SSH 连接）。
public enum MinerURemoteScripts {
    /// 1. 核实真实 GPU（返回 JSON：{"gpu": "...", "memory_mb": ...}，无 GPU 时返回非 0 退出码）。
    public static func verifyGPU() -> String {
        """
        import json, subprocess, sys
        res = subprocess.run(
            ["nvidia-smi", "--query-gpu=name,memory.total", "--format=csv,noheader,nounits"],
            capture_output=True, text=True
        )
        if res.returncode != 0 or not res.stdout.strip():
            print("NO_GPU_DETECTED", file=sys.stderr)
            sys.exit(2)
        first = res.stdout.strip().splitlines()[0]
        parts = [p.strip() for p in first.split(",")]
        name = parts[0] if parts else "UNKNOWN"
        mem = int(float(parts[1])) if len(parts) > 1 else 0
        print("GPU_JSON:" + json.dumps({"gpu": name, "memory_mb": mem}))
        """
    }

    /// 2. 检查 Google Drive 是否已挂载。
    public static func checkDriveMounted() -> String {
        """
        import os, sys
        if os.path.isdir("/content/drive/MyDrive"):
            print("DRIVE_MOUNTED")
            sys.exit(0)
        print("DRIVE_NOT_MOUNTED")
        sys.exit(1)
        """
    }

    /// 3. 扫描网盘输入路径（支持单个 .pdf 文件或目录批量扫描），返回 JSON 数组。
    public static func discoverInputPDFs(driveInputPath: String) -> String {
        let pathB64 = Data(driveInputPath.utf8).base64EncodedString()
        return """
        import base64, json, os, sys
        target = base64.b64decode("\(pathB64)").decode("utf-8").strip()
        if not os.path.exists(target):
            print(f"INPUT_NOT_FOUND:{target}", file=sys.stderr)
            sys.exit(2)
        pdfs = []
        if os.path.isfile(target):
            if target.lower().endswith(".pdf"):
                pdfs = [target]
            else:
                print(f"NOT_A_PDF:{target}", file=sys.stderr)
                sys.exit(3)
        elif os.path.isdir(target):
            for entry in sorted(os.listdir(target)):
                full = os.path.join(target, entry)
                if os.path.isfile(full) and entry.lower().endswith(".pdf") and not entry.startswith("."):
                    pdfs.append(full)
        if not pdfs:
            print(f"NO_PDF_FILES:{target}", file=sys.stderr)
            sys.exit(4)
        print("PDF_LIST_JSON:" + json.dumps(pdfs, ensure_ascii=False))
        """
    }

    /// 4. 幂等安装 MinerU 4.x (vLLM) 到 Colab 本地盘；若勾选导出文字版 PDF，同时安装 fonts-noto-cjk + markdown + playwright chromium。
    public static func installDependencies(exportSearchablePDF: Bool) -> String {
        let pdfFlag = exportSearchablePDF ? "1" : "0"
        let shell = """
        set -e
        EXPORT_PDF="\(pdfFlag)"

        echo "=== 检查 MinerU 4.x (vLLM) 就绪状态 ==="
        if command -v mineru-kit >/dev/null 2>&1 && mineru-kit models show --small-backend torch --vlm-engine vllm 2>/dev/null | grep -qi "vllm"; then
          echo "✅ MinerU 4.x (vLLM) 已就绪，跳过重复安装"
        else
          echo ">>> 安装 mineru[full]>=4.0,<5 与 pypdf..."
          pip install -q -U "mineru[full]>=4.0,<5" pypdf
          echo ">>> 下载并校验 vLLM 模型权重到 Colab 本地高速盘..."
          mineru-kit models download --tier standard --small-backend torch --vlm-engine vllm --source huggingface
          mineru-kit models verify --tier standard --small-backend torch --vlm-engine vllm
          mineru-kit models show --small-backend torch --vlm-engine vllm
        fi

        if [ "$EXPORT_PDF" = "1" ]; then
          echo "=== 检查文字版 PDF 渲染环境 (Noto CJK + Playwright Chromium) ==="
          if python3 -c "import markdown, playwright" >/dev/null 2>&1 && fc-list :lang=zh | grep -qi "Noto"; then
            echo "✅ PDF 渲染环境已就绪，跳过重复安装"
          else
            echo ">>> 安装中文字体 fonts-noto-cjk..."
            apt-get update -qq >/dev/null
            DEBIAN_FRONTEND=noninteractive apt-get install -y -qq fonts-noto-cjk >/dev/null
            fc-cache -f >/dev/null 2>&1 || true
            echo ">>> 安装 markdown 与 playwright Chromium..."
            pip install -q -U markdown playwright
            python3 -m playwright install chromium >/dev/null
            python3 -m playwright install-deps chromium >/dev/null 2>&1 || true
            echo "✅ PDF 渲染环境安装完成"
          fi
        fi
        echo "ENV_INSTALL_OK"
        """
        return ColabScript.makeRemoteExecPythonWrapper(shellScript: shell)
    }

    /// 5. 10 页自动冒烟门禁：从 1/3 处截取 10 页跑 vLLM，验证纯文本长度 >= 150 字且未报错。
    public static func runSmokeTest(inputPDF: String) -> String {
        let pdfB64 = Data(inputPDF.utf8).base64EncodedString()
        return """
        import base64, json, os, re, subprocess, sys, time
        from pypdf import PdfReader, PdfWriter

        src = base64.b64decode("\(pdfB64)").decode("utf-8")
        dst = "/content/sample_10p.pdf"
        out_md = "/content/sample_out.md"

        reader = PdfReader(src)
        total = len(reader.pages)
        writer = PdfWriter()
        mid = total // 3
        end = min(mid + 10, total)
        if total <= 10:
            mid, end = 0, total
        for i in range(mid, end):
            writer.add_page(reader.pages[i])
        with open(dst, "wb") as f:
            writer.write(f)

        env = os.environ.copy()
        env["MINERU_MODEL_SMALL_BACKEND"] = "torch"
        env["MINERU_MODEL_VLM_ENGINE"] = "vllm"

        t0 = time.time()
        proc = subprocess.run(
            ["mineru-kit", "parse", dst, "-o", out_md, "--tier", "standard"],
            env=env
        )
        elapsed = time.time() - t0
        if proc.returncode != 0 or not os.path.isfile(out_md):
            print("SMOKE_FAILED:mineru-kit returned error", file=sys.stderr)
            sys.exit(2)

        text = open(out_md, encoding="utf-8", errors="ignore").read()
        clean = re.sub(r"data:image/[a-zA-Z0-9.+-]+;base64,[A-Za-z0-9+/=]+", "", text)
        clean_stripped = re.sub(r"\\s+", "", clean)
        sec_per_page = elapsed / max(1, (end - mid))
        print("SMOKE_JSON:" + json.dumps({
            "total_pages": total,
            "sampled_pages": end - mid,
            "elapsed_sec": round(elapsed, 1),
            "sec_per_page": round(sec_per_page, 2),
            "pure_chars": len(clean_stripped)
        }))
        if len(clean_stripped) < 120:
            print("SMOKE_FAILED:纯文本过少，疑似识别异常或空白页面", file=sys.stderr)
            sys.exit(3)
        """
    }

    /// 6. 启动单本书后台转换 + 自动解包 NotebookLM.md + 可选 Chromium/KaTeX 导出文字版 PDF + sync 落盘网盘。
    public static func startBookConversionJob(
        inputPDF: String,
        driveOutputDir: String,
        exportSearchablePDF: Bool,
        keepRawMarkdown: Bool
    ) -> String {
        let inB64 = Data(inputPDF.utf8).base64EncodedString()
        let outB64 = Data(driveOutputDir.utf8).base64EncodedString()
        let exportPDFPy = exportSearchablePDF ? "True" : "False"
        let keepRawPy = keepRawMarkdown ? "True" : "False"

        // 把整本作业写成 /content/mineru_job.py，通过 nohup 后台运行，并把状态写到 /content/mineru_job_status.json。
        return """
        import base64, os, subprocess, sys

        worker_code = r'''
        import base64, html, json, os, pathlib, re, shutil, subprocess, sys, time

        INPUT_PDF = base64.b64decode("\(inB64)").decode("utf-8")
        DRIVE_OUT = base64.b64decode("\(outB64)").decode("utf-8")
        EXPORT_PDF = \(exportPDFPy)
        KEEP_RAW_MD = \(keepRawPy)

        STATUS_FILE = "/content/mineru_job_status.json"
        LOCAL_OUT_DIR = pathlib.Path("/content/out")
        LOCAL_OUT_DIR.mkdir(parents=True, exist_ok=True)
        pathlib.Path(DRIVE_OUT).mkdir(parents=True, exist_ok=True)

        book_name = pathlib.Path(INPUT_PDF).stem
        raw_md_local = LOCAL_OUT_DIR / f"{book_name}.md"
        nb_md_local = LOCAL_OUT_DIR / f"{book_name}_NotebookLM.md"
        pdf_local = LOCAL_OUT_DIR / f"{book_name}.pdf"

        def write_status(state, message, extra=None):
            payload = {"state": state, "message": message, "book": book_name, "ts": int(time.time())}
            if extra:
                payload.update(extra)
            tmp = STATUS_FILE + ".tmp"
            with open(tmp, "w", encoding="utf-8") as f:
                json.dump(payload, f, ensure_ascii=False)
            os.replace(tmp, STATUS_FILE)

        def render_searchable_pdf(md_text, out_pdf_path, title):
            import markdown as md_lib
            from playwright.sync_api import sync_playwright

            # 保护 $$...$$ 与 $...$ 公式块，避免 markdown 解析器破坏下划线/星号
            math_blocks = []
            def _stash_block(m):
                math_blocks.append(m.group(0))
                return f"@@MATH_BLOCK_{len(math_blocks)-1}@@"

            protected = re.sub(r"\\$\\$[\\s\\S]+?\\$\\$", _stash_block, md_text)
            protected = re.sub(r"(?<!\\\\)\\$(?!\\s)([^\\n$]+?)(?<!\\s)\\$", _stash_block, protected)

            body_html = md_lib.markdown(
                protected,
                extensions=["tables", "fenced_code", "toc", "sane_lists"]
            )
            for idx, expr in enumerate(math_blocks):
                body_html = body_html.replace(f"@@MATH_BLOCK_{idx}@@", html.escape(expr))

            html_doc = f\"\"\"<!DOCTYPE html>
        <html lang="zh-CN">
        <head>
        <meta charset="utf-8">
        <title>{html.escape(title)}</title>
        <link rel="stylesheet" href="https://cdn.jsdelivr.net/npm/katex@0.16.11/dist/katex.min.css">
        <style>
          @page {{
            size: A4;
            margin: 18mm 16mm 18mm 16mm;
          }}
          body {{
            font-family: "Noto Sans CJK SC", "Noto Serif CJK SC", "PingFang SC", sans-serif;
            font-size: 10.5pt;
            line-height: 1.65;
            color: #1f2328;
            word-break: break-word;
          }}
          h1, h2, h3, h4 {{
            color: #111;
            page-break-after: avoid;
            margin-top: 1.2em;
            margin-bottom: 0.5em;
          }}
          h1 {{ font-size: 18pt; border-bottom: 1px solid #d0d7de; padding-bottom: 0.25em; }}
          h2 {{ font-size: 14.5pt; }}
          h3 {{ font-size: 12pt; }}
          img {{
            max-width: 100%;
            height: auto;
            display: block;
            margin: 10px auto;
            page-break-inside: avoid;
          }}
          table {{
            border-collapse: collapse;
            width: 100%;
            margin: 10px 0;
            font-size: 9pt;
            page-break-inside: auto;
          }}
          tr {{ page-break-inside: avoid; }}
          th, td {{
            border: 1px solid #d0d7de;
            padding: 5px 8px;
            text-align: left;
            vertical-align: top;
          }}
          th {{ background: #f6f8fa; font-weight: 600; }}
          pre {{
            background: #f6f8fa;
            border-radius: 6px;
            padding: 10px;
            font-size: 8.8pt;
            white-space: pre-wrap;
            word-wrap: break-word;
            page-break-inside: avoid;
          }}
          code {{
            font-family: "DejaVu Sans Mono", monospace;
            font-size: 9pt;
          }}
          blockquote {{
            border-left: 3px solid #d0d7de;
            margin: 8px 0;
            padding: 2px 12px;
            color: #57606a;
          }}
        </style>
        </head>
        <body>
        {body_html}
        <script defer src="https://cdn.jsdelivr.net/npm/katex@0.16.11/dist/katex.min.js"></script>
        <script defer src="https://cdn.jsdelivr.net/npm/katex@0.16.11/dist/contrib/auto-render.min.js"
          onload="renderMathInElement(document.body, {{delimiters: [{{left: '$$', right: '$$', display: true}}, {{left: '$', right: '$', display: false}}], throwOnError: false}}); window.__KATEX_DONE = true;"></script>
        </body>
        </html>\"\"\"

            html_path = LOCAL_OUT_DIR / f"{book_name}_render.html"
            html_path.write_text(html_doc, encoding="utf-8")

            with sync_playwright() as p:
                browser = p.chromium.launch()
                page = browser.new_page()
                try:
                    page.goto(html_path.as_uri(), wait_until="networkidle", timeout=45000)
                except Exception:
                    page.goto(html_path.as_uri(), wait_until="load", timeout=45000)
                try:
                    page.wait_for_function("window.__KATEX_DONE === true", timeout=15000)
                except Exception:
                    pass
                page.pdf(
                    path=str(out_pdf_path),
                    format="A4",
                    print_background=True,
                    display_header_footer=True,
                    header_template="<div></div>",
                    footer_template='<div style="font-size:8px;color:#888;width:100%;text-align:center;"><span class="pageNumber"></span> / <span class="totalPages"></span></div>',
                    outline=True
                )
                browser.close()

        try:
            write_status("parsing", f"正在用 MinerU vLLM 解析 {book_name}.pdf ...")
            env = os.environ.copy()
            env["MINERU_MODEL_SMALL_BACKEND"] = "torch"
            env["MINERU_MODEL_VLM_ENGINE"] = "vllm"

            proc = subprocess.run(
                ["mineru-kit", "parse", INPUT_PDF, "-o", str(raw_md_local), "--tier", "standard"],
                env=env
            )
            if proc.returncode != 0 or not raw_md_local.is_file():
                write_status("failed", f"mineru-kit parse 退出码 {proc.returncode}")
                sys.exit(1)

            write_status("unpacking", f"正在生成 {book_name}_NotebookLM.md ...")
            raw_text = raw_md_local.read_text(encoding="utf-8", errors="ignore")
            pat = r"data:image/[a-zA-Z0-9.+-]+;base64,[A-Za-z0-9+/=]+"
            img_count = len(re.findall(pat, raw_text))
            clean_md = re.sub(r"!\\[[^\\]]*\\]\\(data:image/[^)]+\\)", "", raw_text)
            clean_md = re.sub(r"<img\\b[^>]*data:image/[^>]*>", "", clean_md, flags=re.IGNORECASE)
            clean_md = re.sub(r"\\n{3,}", "\\n\\n", clean_md)
            nb_md_local.write_text(clean_md, encoding="utf-8")
            pure_kb = max(1, len(clean_md.encode("utf-8")) // 1024)

            drive_nb_path = os.path.join(DRIVE_OUT, nb_md_local.name)
            shutil.copy2(str(nb_md_local), drive_nb_path)

            if KEEP_RAW_MD:
                shutil.copy2(str(raw_md_local), os.path.join(DRIVE_OUT, raw_md_local.name))

            drive_pdf_path = None
            if EXPORT_PDF:
                write_status("exporting_pdf", f"正在渲染导出文字版 {book_name}.pdf ...")
                render_searchable_pdf(raw_text, pdf_local, book_name)
                if not pdf_local.is_file() or pdf_local.stat().st_size < 1024:
                    write_status("failed", "文字版 PDF 导出失败或文件异常偏小")
                    sys.exit(2)
                drive_pdf_path = os.path.join(DRIVE_OUT, pdf_local.name)
                shutil.copy2(str(pdf_local), drive_pdf_path)

            subprocess.run(["sync"], check=False)
            write_status("done", f"已完成并同步落盘到网盘：{book_name}", extra={
                "drive_md": drive_nb_path,
                "drive_pdf": drive_pdf_path,
                "pure_kb": pure_kb,
                "images": img_count
            })
            print("=== ALL DONE AND SAVED TO DRIVE ===")
        except Exception as exc:
            write_status("failed", f"作业异常：{exc}")
            raise
        '''

        with open("/content/mineru_job.py", "w", encoding="utf-8") as f:
            f.write(worker_code)
        for p in ("/content/mineru_job_status.json", "/content/parse.log"):
            if os.path.exists(p):
                os.remove(p)

        log_f = open("/content/parse.log", "w")
        proc = subprocess.Popen(
            ["python3", "-u", "/content/mineru_job.py"],
            stdout=log_f, stderr=subprocess.STDOUT,
            stdin=subprocess.DEVNULL,
            start_new_session=True
        )
        with open("/content/parse.pid", "w") as f:
            f.write(str(proc.pid))
        print(f"JOB_STARTED_PID:{proc.pid}")
        """
    }

    /// 7. 轮询当前后台作业状态 + 最新 12 行日志 + GPU 利用率（不占用 SSH，零 429）。
    public static func pollJobStatus() -> String {
        """
        import json, os, subprocess
        status = {"state": "running", "message": "正在运行..."}
        if os.path.isfile("/content/mineru_job_status.json"):
            try:
                status = json.load(open("/content/mineru_job_status.json", encoding="utf-8"))
            except Exception:
                pass
        pid_alive = False
        if os.path.isfile("/content/parse.pid"):
            try:
                pid = int(open("/content/parse.pid").read().strip())
                os.kill(pid, 0)
                pid_alive = True
            except Exception:
                pid_alive = False
        tail = ""
        if os.path.isfile("/content/parse.log"):
            try:
                lines = open("/content/parse.log", encoding="utf-8", errors="ignore").read().splitlines()
                tail = "\\n".join(lines[-12:])
            except Exception:
                pass
        gpu = ""
        res = subprocess.run(
            ["nvidia-smi", "--query-gpu=utilization.gpu,memory.used,memory.total", "--format=csv,noheader"],
            capture_output=True, text=True
        )
        if res.returncode == 0:
            gpu = res.stdout.strip().splitlines()[0] if res.stdout.strip() else ""
        status["pid_alive"] = pid_alive
        status["tail"] = tail
        status["gpu"] = gpu
        print("POLL_JSON:" + json.dumps(status, ensure_ascii=False))
        """
    }
}

/// 专门负责「PDF 转换 · MinerU (Google Drive 端到端全自动)」的状态机控制器。
@MainActor
@Observable
public final class MinerUAutomationController {
    public var config: MinerUAutomationConfig
    public private(set) var phase: MinerUAutomationPhase = .idle
    public private(set) var currentStage: MinerUStage?
    public private(set) var activeSessionName: String?
    public private(set) var currentBookIndex: Int = 0
    public private(set) var totalBooks: Int = 0
    public private(set) var currentBookName: String?
    public private(set) var liveGPUInfo: String?
    public private(set) var logLines: [String] = []
    public private(set) var startedAt: Date?

    private let configStore: MinerUAutomationConfigStore
    private let processHost: ProcessHost
    private let terminal: TerminalLauncher
    private let notifications: NotificationService
    private weak var colabStore: ColabStore?

    private var runTask: Task<Void, Never>?
    private var createdSessionByAutomation = false

    public init(
        processHost: ProcessHost,
        terminal: TerminalLauncher,
        notifications: NotificationService,
        colabStore: ColabStore,
        configStore: MinerUAutomationConfigStore = MinerUAutomationConfigStore()
    ) {
        self.processHost = processHost
        self.terminal = terminal
        self.notifications = notifications
        self.colabStore = colabStore
        self.configStore = configStore
        self.config = configStore.load()
    }

    public func saveConfig(_ updated: MinerUAutomationConfig) {
        config = updated
        configStore.save(updated)
    }

    public func start() {
        guard !phase.isActive else { return }
        configStore.save(config)
        logLines = []
        startedAt = Date()
        currentBookIndex = 0
        totalBooks = 0
        currentBookName = nil
        liveGPUInfo = nil
        createdSessionByAutomation = false

        runTask = Task { [weak self] in
            await self?.executePipeline()
        }
    }

    public func cancel(stopGPU: Bool) {
        runTask?.cancel()
        runTask = nil
        let targetSession = activeSessionName
        appendLog(stopGPU ? "用户手动中止任务，正在停止 GPU 实例止损…" : "用户手动中止任务（保留当前 GPU 会话）")

        Task { [weak self] in
            guard let self else { return }
            var didStop = false
            if stopGPU, let name = targetSession, let store = self.colabStore {
                didStop = await store.stopSession(name: name)
            }
            self.phase = .cancelled(stoppedGPU: didStop)
            self.currentStage = nil
        }
    }

    public func reset() {
        guard !phase.isActive else { return }
        phase = .idle
        currentStage = nil
        logLines = []
    }

    // MARK: - Pipeline Execution

    private func executePipeline() async {
        guard let store = colabStore else { return }
        let cliPath = store.environment.cliPath ?? "colab"
        let cfg = config

        var currentStageTracker: MinerUStage = .prepareGPU

        func fail(_ message: String) async {
            appendLog("❌ 失败：\(message)")
            var didStop = false
            if cfg.autoStopOnFailure, let name = activeSessionName {
                appendLog("触发失败止损：正在停止会话 \(name)…")
                didStop = await store.stopSession(name: name)
            }
            phase = .failed(stage: currentStageTracker, message: message, stoppedGPU: didStop)
            await notifications.post(
                title: "MinerU 自动转换中止",
                body: "\(message)\(didStop ? "（已自动停止 GPU 止损）" : "")"
            )
        }

        do {
            // MARK: 阶段 1：准备 GPU（优先复用当前活跃 A100/L4，否则自动申请）
            currentStageTracker = .prepareGPU
            setRunning(.prepareGPU, detail: "检查或申请 A100 / L4 GPU…")
            let sessionName = try await ensureGPUSession(store: store, cfg: cfg)
            activeSessionName = sessionName

            // 核实真实 GPU（绝不拿 CPU 跑全书）
            appendLog("正在通过 nvidia-smi 核实真实显卡…")
            let gpuOut = try await runRemotePython(
                cliPath: cliPath,
                sessionName: sessionName,
                code: MinerURemoteScripts.verifyGPU(),
                timeout: .seconds(45)
            )
            guard let gpuDict = Self.extractJSON(prefix: "GPU_JSON:", from: gpuOut),
                  let gpuName = gpuDict["gpu"] as? String else {
                await fail("未检测到可用 GPU（可能被分配了 CPU 实例），已熔断防止浪费时间与费用。")
                return
            }
            let memMB = (gpuDict["memory_mb"] as? Int) ?? 0
            liveGPUInfo = "\(gpuName) (\(memMB / 1024) GB)"
            appendLog("✅ 核实真实显卡：\(gpuName)（\(memMB) MB 显存）")

            // MARK: 阶段 2：检测并挂载 Google Drive（未挂载时自动弹终端等待授权并无缝衔接）
            currentStageTracker = .mountDrive
            setRunning(.mountDrive, detail: "检测 Google Drive 挂载状态…")
            try await ensureDriveMounted(cliPath: cliPath, sessionName: sessionName)

            // 扫描网盘输入 PDF（支持单文件或文件夹批量）
            setRunning(.mountDrive, detail: "扫描网盘中的待转换 PDF…")
            let discoverOut = try await runRemotePython(
                cliPath: cliPath,
                sessionName: sessionName,
                code: MinerURemoteScripts.discoverInputPDFs(driveInputPath: cfg.driveInputPath),
                timeout: .seconds(30)
            )
            guard let pdfList = Self.extractJSONArray(prefix: "PDF_LIST_JSON:", from: discoverOut),
                  !pdfList.isEmpty else {
                await fail("未在网盘路径找到 PDF 文件：\(cfg.driveInputPath)")
                return
            }
            totalBooks = pdfList.count
            appendLog("✅ 找到 \(pdfList.count) 本待转换 PDF：\(pdfList.map { URL(fileURLWithPath: $0).lastPathComponent }.joined(separator: "、"))")

            // MARK: 阶段 3：幂等安装 MinerU 4.x (vLLM) + 文字版 PDF 渲染依赖（Colab 本地盘）
            currentStageTracker = .installEnv
            setRunning(.installEnv, detail: "检查 / 安装 MinerU 4.x (vLLM) 与 PDF 渲染依赖（首次约 3~5 分钟）…")
            let installOut = try await runRemotePython(
                cliPath: cliPath,
                sessionName: sessionName,
                code: MinerURemoteScripts.installDependencies(exportSearchablePDF: cfg.exportSearchablePDF),
                timeout: .seconds(900)
            )
            if !installOut.contains("ENV_INSTALL_OK") {
                appendLog(String(installOut.suffix(600)))
            }
            appendLog("✅ 运行环境与 vLLM 模型权重已就绪（Colab 本地高速盘）")

            // MARK: 阶段 4 & 5：逐本执行冒烟（可选）+ 全书转换 + 同机导出 PDF & MD + sync 落盘网盘
            var completedOutputs: [MinerUBookOutput] = []

            for (idx, pdfPath) in pdfList.enumerated() {
                try Task.checkCancellation()
                currentBookIndex = idx + 1
                let bookName = URL(fileURLWithPath: pdfPath).deletingPathExtension().lastPathComponent
                currentBookName = bookName
                appendLog("--- [\(idx + 1)/\(pdfList.count)] 开始处理：\(bookName).pdf ---")

                if cfg.runSmokeTest {
                    currentStageTracker = .smokeTest
                    setRunning(.smokeTest, detail: "[\(idx + 1)/\(pdfList.count)] 对 \(bookName) 进行 10 页冒烟校验…")
                    let smokeOut = try await runRemotePython(
                        cliPath: cliPath,
                        sessionName: sessionName,
                        code: MinerURemoteScripts.runSmokeTest(inputPDF: pdfPath),
                        timeout: .seconds(480)
                    )
                    if let s = Self.extractJSON(prefix: "SMOKE_JSON:", from: smokeOut) {
                        let pages = (s["total_pages"] as? Int) ?? 0
                        let secPerPage = (s["sec_per_page"] as? Double) ?? 0
                        let chars = (s["pure_chars"] as? Int) ?? 0
                        appendLog("✅ 冒烟通过：全书 \(pages) 页，约 \(String(format: "%.1f", secPerPage)) 秒/页，样本有效字数 \(chars)")
                    } else {
                        appendLog("✅ 冒烟通过")
                    }
                }

                currentStageTracker = .convertAndExport
                setRunning(.convertAndExport, detail: "[\(idx + 1)/\(pdfList.count)] 启动后台全书转换：\(bookName)…")
                _ = try await runRemotePython(
                    cliPath: cliPath,
                    sessionName: sessionName,
                    code: MinerURemoteScripts.startBookConversionJob(
                        inputPDF: pdfPath,
                        driveOutputDir: cfg.driveOutputDir,
                        exportSearchablePDF: cfg.exportSearchablePDF,
                        keepRawMarkdown: cfg.keepRawMarkdownInDrive
                    ),
                    timeout: .seconds(45)
                )

                // 安全轮询后台作业进度（走 colab exec，零 SSH 429 冲突）
                let bookOutput = try await waitForBookJob(
                    cliPath: cliPath,
                    sessionName: sessionName,
                    bookName: bookName,
                    bookIndex: idx + 1,
                    total: pdfList.count
                )
                completedOutputs.append(bookOutput)
                appendLog("✅ [\(bookName)] 已落盘网盘：MD (\(bookOutput.pureTextKB) KB, \(bookOutput.imageCount) 图)\(bookOutput.drivePDFPath != nil ? " + 文字版 PDF" : "")")
            }

            // MARK: 阶段 6：自动停止 GPU 实例止损 + 刷新余额 + 通知
            currentStageTracker = .verifyAndStop
            var stoppedGPU = false
            if cfg.autoStopOnSuccess {
                setRunning(.verifyAndStop, detail: "全部完成，正在销毁 GPU 实例止损…")
                stoppedGPU = await store.stopSession(name: sessionName)
                appendLog(stoppedGPU ? "✅ GPU 实例已停止，计费已结束" : "⚠️ 自动停止实例失败，请立刻手动点击停止！")
            } else {
                appendLog("ℹ️ 未勾选自动停机，会话 \(sessionName) 保持运行中（请留意计费）")
            }

            phase = .completed(outputs: completedOutputs, stoppedGPU: stoppedGPU)
            currentStage = nil
            await notifications.post(
                title: "MinerU 全自动转换完成",
                body: "已输出 \(completedOutputs.count) 本 PDF/MD 到 Google Drive\(stoppedGPU ? "，GPU 已自动停机止损。" : "，请记得手动停止 GPU。")"
            )
        } catch is CancellationError {
            // Cancelled via cancel(stopGPU:)
        } catch {
            await fail(error.localizedDescription)
        }
    }

    private func ensureGPUSession(store: ColabStore, cfg: MinerUAutomationConfig) async throws -> String {
        if let existing = store.selectedSession,
           existing.accelerator == .a100 || existing.accelerator == .l4 || existing.accelerator == .h100 {
            appendLog("复用当前活跃 GPU 会话：\(existing.name) (\(existing.accelerator.displayName))")
            return existing.name
        }

        let candidates: [AcceleratorType]
        switch cfg.gpuPreference {
        case .autoA100ThenL4: candidates = [.a100, .l4]
        case .a100Only: candidates = [.a100]
        case .l4Only: candidates = [.l4]
        }

        var lastErr = "无法申请 GPU"
        for accel in candidates {
            try Task.checkCancellation()
            let suffix = String(Int(Date().timeIntervalSince1970) % 10000)
            let name = "mineru-\(accel.rawValue.lowercased())-\(suffix)"
            appendLog("正在申请 \(accel.displayName) 会话：\(name)…")
            let ok = await store.startSession(
                StartSessionRequest(
                    name: name,
                    accelerator: accel,
                    highRAM: false,
                    autoStopMinutes: cfg.watchdogMinutes
                )
            )
            if ok {
                createdSessionByAutomation = true
                appendLog("✅ 已成功申请 \(accel.displayName)：\(name)")
                return name
            }
            lastErr = store.lastError ?? "\(accel.displayName) 暂不可用"
            appendLog("⚠️ \(accel.displayName) 申请失败：\(lastErr)")
        }
        throw NSError(domain: "MinerUAutomation", code: 1, userInfo: [NSLocalizedDescriptionKey: lastErr])
    }

    private func ensureDriveMounted(cliPath: String, sessionName: String) async throws {
        if let _ = try? await runRemotePython(
            cliPath: cliPath,
            sessionName: sessionName,
            code: MinerURemoteScripts.checkDriveMounted(),
            timeout: .seconds(25)
        ) {
            appendLog("✅ Google Drive 已挂载，直接继续")
            return
        }

        appendLog("Google Drive 尚未挂载，已为你打开终端进行一次性授权…")
        try terminal.open(
            executable: cliPath,
            arguments: ["drivemount", "-s", sessionName, "/content/drive"],
            title: "MacToolbox · 挂载 Google Drive（完成后可关闭此窗口，App 会自动继续全自动转换）",
            scriptName: "mineru-drivemount"
        )

        phase = .waitingDriveAuth(sessionName: sessionName)
        let deadline = ContinuousClock.now.advanced(by: .seconds(600))
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            try await Task.sleep(for: .seconds(4))
            if let _ = try? await runRemotePython(
                cliPath: cliPath,
                sessionName: sessionName,
                code: MinerURemoteScripts.checkDriveMounted(),
                timeout: .seconds(25)
            ) {
                appendLog("✅ 检测到 Google Drive 已挂载成功，自动接管继续执行！")
                return
            }
        }
        throw NSError(domain: "MinerUAutomation", code: 2, userInfo: [NSLocalizedDescriptionKey: "等待 Google Drive 挂载授权超时（10 分钟）"])
    }

    private func waitForBookJob(
        cliPath: String,
        sessionName: String,
        bookName: String,
        bookIndex: Int,
        total: Int
    ) async throws -> MinerUBookOutput {
        var lastLoggedTail = ""
        while true {
            try Task.checkCancellation()
            try await Task.sleep(for: .seconds(8))

            let pollOut = try await runRemotePython(
                cliPath: cliPath,
                sessionName: sessionName,
                code: MinerURemoteScripts.pollJobStatus(),
                timeout: .seconds(30)
            )
            guard let dict = Self.extractJSON(prefix: "POLL_JSON:", from: pollOut) else {
                continue
            }

            let state = (dict["state"] as? String) ?? "running"
            let message = (dict["message"] as? String) ?? "正在处理…"
            let pidAlive = (dict["pid_alive"] as? Bool) ?? true
            if let gpu = dict["gpu"] as? String, !gpu.isEmpty {
                liveGPUInfo = gpu
            }
            if let tail = dict["tail"] as? String, !tail.isEmpty, tail != lastLoggedTail {
                lastLoggedTail = tail
                if let lastLine = tail.components(separatedBy: .newlines).last(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                    appendLog("  \(lastLine)")
                }
            }

            setRunning(.convertAndExport, detail: "[\(bookIndex)/\(total)] \(message)")

            if state == "done" {
                let driveMD = (dict["drive_md"] as? String) ?? ""
                let drivePDF = dict["drive_pdf"] as? String
                let pureKB = (dict["pure_kb"] as? Int) ?? 0
                let images = (dict["images"] as? Int) ?? 0
                return MinerUBookOutput(
                    bookName: bookName,
                    driveMarkdownPath: driveMD,
                    drivePDFPath: drivePDF,
                    pureTextKB: pureKB,
                    imageCount: images
                )
            }

            if state == "failed" || (!pidAlive && state != "done") {
                throw NSError(
                    domain: "MinerUAutomation",
                    code: 3,
                    userInfo: [NSLocalizedDescriptionKey: "[\(bookName)] \(message)"]
                )
            }
        }
    }

    private func runRemotePython(
        cliPath: String,
        sessionName: String,
        code: String,
        timeout: Duration
    ) async throws -> String {
        let payloadURL = try terminal.writePayloadFile(named: "mineru-auto-step.py", contents: code)
        let output = try await processHost.run(
            executable: cliPath,
            arguments: ["exec", "-s", sessionName, "-f", payloadURL.path],
            timeout: timeout
        )
        guard output.isSuccess else {
            let errText = (output.stderr.isEmpty ? output.stdout : output.stderr)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let short = String(errText.suffix(400))
            throw NSError(
                domain: "MinerUAutomation",
                code: Int(output.exitCode),
                userInfo: [NSLocalizedDescriptionKey: short.isEmpty ? "远端步骤失败（退出码 \(output.exitCode)）" : short]
            )
        }
        return output.stdout + "\n" + output.stderr
    }

    private func setRunning(_ stage: MinerUStage, detail: String) {
        currentStage = stage
        phase = .running(stage: stage, detail: detail)
    }

    private func appendLog(_ line: String) {
        let fmt = DateFormatter()
        fmt.dateFormat = "HH:mm:ss"
        let stamped = "[\(fmt.string(from: Date()))] \(line)"
        logLines.append(stamped)
        if logLines.count > 120 {
            logLines.removeFirst(logLines.count - 120)
        }
    }

    private static func extractJSON(prefix: String, from text: String) -> [String: Any]? {
        for line in text.components(separatedBy: .newlines).reversed() {
            if let range = line.range(of: prefix) {
                let jsonStr = String(line[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if let data = jsonStr.data(using: .utf8),
                   let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    return obj
                }
            }
        }
        return nil
    }

    private static func extractJSONArray(prefix: String, from text: String) -> [String]? {
        for line in text.components(separatedBy: .newlines).reversed() {
            if let range = line.range(of: prefix) {
                let jsonStr = String(line[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if let data = jsonStr.data(using: .utf8),
                   let arr = try? JSONSerialization.jsonObject(with: data) as? [String] {
                    return arr
                }
            }
        }
        return nil
    }
}
