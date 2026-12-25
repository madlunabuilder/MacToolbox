# MacToolbox

纯原生 **macOS + SwiftUI** 高性能菜单栏工具箱，采用零重型依赖的可插拔模块化架构。

## 内置模块

### 1. 系统监控（`SystemMonitorCore` + `SystemMonitorModule`）
- **顶部状态栏 2x Retina 仪表**：CoreGraphics 绘制双行紧凑仪表（**CPU · 内存 · 实时上传/下载网速**，支持单行文字与逐项自定义开关），有活跃 Colab 会话时右侧自动附带 `⚡` 徽章。
- **Apple Silicon + Intel 双架构原生采集**：基于 Mach（`host_processor_info` / `host_statistics64`）、`libproc`（`proc_pid_rusage`）、IOKit HID（Apple Silicon）+ **`AppleSMC`（Intel CPU/GPU 温度与物理风扇 RPM 转速）**、**`AppleSmartBattery`（电池健康度、循环次数、实时充放电功率 W）** 与 `getifaddrs` 直读，零子进程。
- **Top 占用软件排行与一键退出**：自动将多进程 Helper / Renderer 归属到主 `.app` 并展示原生应用图标，实时列出 CPU 与物理内存占用最高的软件，支持优雅退出 / 二次确认强制退出（自动保护系统关键进程与 MacToolbox 自身）。
- **硬盘空间 & 隔空投送开关**：一屏查看总体/已用/剩余硬盘空间；菜单栏弹窗与主窗口均内置 **隔空投送（AirDrop）** 一键开关（开启默认切至「所有人」，可随时切「仅限联系人」）。

### 2. Google Colab 管理（`ColabCore` + `ColabModule`）
- **原生对接 `google-colab-cli`**：通过免权限终端脚本一键完成登录并自动轮询检测；支持全局 HTTP/HTTPS/NO_PROXY 代理透传。
- **会话与双层费用守护**：实时展示算力余额（未知绝不伪造为 0）、消耗速率、活跃会话（一键进浏览器 / SSH 终端）、使用历史自动归档（自动导入 `~/.config/colab-cli/history/*.jsonl`），以及远端 watchdog + 本地余额下限/花费上限保护；无会话时自动零轮询待机。
- **脚本工作台 & MinerU 影印 PDF 全自动流水线**：
  - 顶部固定目标会话下拉 + 挂载 Google Drive / 检查 GPU 快捷卡；下方按场景胶囊隔离不同工作流并支持添加自定义脚本。
  - 内置 **MinerU 4.x (vLLM) 网盘端到端全自动转换**：自动申请或复用 A100/L4 → 挂载网盘自动接管 → Colab 本地盘安装模型 → 10 页冒烟校验 → 全书转换并直接导出 **文字版 PDF + NotebookLM 纯文本 MD** 回网盘 → 自动停机止损与系统通知；同时内置纯 Swift 原生本地 `.md` 解包器（零算力费）。

## 环境要求与开发

- macOS 14.0+（Swift 6 / CommandLineTools 即可编译，无需完整 Xcode）

```bash
# 运行单元测试（使用临时 Fake CLI，零真实计费；仅装 CommandLineTools 时自动加载测试宏插件）
./Scripts/test.sh

# 开发调试运行
swift run MacToolbox

# Release 编译打包 Universal Binary（arm64 + x86_64）并安装到 /Applications 且固定到 Dock
# 同时生成 dist/MacToolbox-Universal.zip 供分发到其他 Intel / Apple Silicon Mac
./Scripts/install-to-applications.sh
```

## 扩展新的小工具模块
1. 在 `Sources/` 下新建模块 Target（并在 `Package.swift` 中声明），实现 `ToolboxCore.ToolboxModule` 协议。
2. 在 `Sources/MacToolbox/MacToolboxApp.swift` 的 `init()` 中调用 `reg.register(YourNewModule(...))`。
3. 顶部菜单栏切换栏、主窗口侧边栏与「通用设置 › 模块」启停开关会自动生效；停用的模块不会执行 `start()`，保持零后台开销。
