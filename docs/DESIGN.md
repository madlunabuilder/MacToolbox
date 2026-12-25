# MacToolbox 设计与安全规范

## 1. 产品定位
MacToolbox 是一个面向 macOS 的高性能菜单栏工具箱应用，采用模块化架构：
- **底座（`ToolboxCore` + `MacToolbox`）**：负责菜单栏常驻、按需主窗口、模块注册、统一子进程执行（`ProcessHost`）、终端脚本启动器（`TerminalLauncher`）、代理配置、系统通知与偏好存储。
- **业务模块**：每个小工具实现 `ToolboxModule` 协议并作为独立 SwiftPM Target 挂载。未启用模块零状态初始化、零后台轮询。
- **首个内置模块（`ColabCore` + `ColabModule`）**：Google Colab CLI 图形化管理与费用守护。

## 2. 性能原则
1. **零重型依赖**：仅依赖 Apple 原生系统框架（SwiftUI、AppKit、Observation、OSLog、UserNotifications）。
2. **主线程零 I/O**：所有子进程调用、CLI 解析与守护逻辑全部运行在后台 Swift `actor` 上。
3. **细粒度刷新**：状态容器使用 `@Observable`；倒计时使用原生 `Text(date, style: .timer)`，禁止每秒触发全树重绘。
4. **自适应轮询**：有活跃 Runtime 时才按周期检查用量和费用守护；无活跃 Runtime 时自动暂停后台轮询，对 App Nap 友好。
5. **按需主窗口**：关闭主窗口即释放视图树，继续驻留菜单栏。

## 3. 安全与计费红线（Colab 模块）
1. **真实操作计费与测试隔离**：真实 `colab` 操作会计费；自动化测试只使用临时 Fake CLI，绝不调用真实 `colab`。
2. **统一进程通道**：全应用只有 `ToolboxCore.ProcessHost` 允许创建 `Foundation.Process`，强制执行超时、输出上限与取消终止机制。
3. **未知不伪造为零**：计算单元余额或消耗速率获取失败/过期时，明确标记为“未知/已过期”，绝不显示为 `0`，费用守护也会明确提示无法校验。
4. **敏感信息保护**：绝不将 OAuth Token、凭据或密钥写入配置文件或日志；日志仅记录脱敏后的命令与状态。
