# Changelog

本项目遵循 [Semantic Versioning](https://semver.org/)；每个版本通过 `vX.Y.Z` tag 与 GitHub Release 发布。

## [v0.1.4] - 2026-12-24

模型 Provider 调用失败时，Core 会向 Host 返回可读且脱敏的错误提示与结构化分类，而不是笼统的 `provider request failed`。

### Added

- `turn/completed` 的 `error` 与 `session/compact` 的 `error.data` 新增 `category`、`status` 和可选 `providerCode`，保留 `retryable` 与可读的 `message`；MBP v1 Schema 与 Provider 错误样例同步声明这些可选字段。
- 统一从 OpenAI Chat Completions、OpenAI Responses 与 Anthropic 的 HTTP 错误正文、SSE 错误事件（含纯文本 `data:`）以及 HTTP 200 中携带的错误体提取服务商提示。

### Fixed

- 余额或额度不足（如 `insufficient_quota`、`insufficient_user_quota`、HTTP 402 或“余额不足”提示）不再按临时限流自动重试；普通 429 限流与 5xx 仍按退避策略重试。
- 对进入 UI 与会话日志的服务商错误进行凭据脱敏、长度限制与 HTML／畸形正文过滤，避免泄露 API Key 或敏感请求头。
- 模型调用失败通过 `turn/completed(stopReason="error")` 正常结束回合并持久化，前端可通过 `session/events` 回放，同一会话仍可继续调用与压缩。

## [v0.1.3] - 2026-12-23

支持 Windows 下直接启动 `.cmd` / `.bat` MCP server，并同步 MBP 的可选 `mcpServer.cwd` 声明。

### Added

- Windows stdio MCP 启动层按显式路径、相对路径与 `PATH` / `PATHEXT` 解析 `.cmd` / `.bat`，通过 `cmd.exe /d /s /c` 与单次环境变量展开传递含空格、`&`、引号、`%` 与尾随反斜杠的参数，并保持 workspace 工作目录。
- MBP v1 Schema 的 `mcpServer` 显式声明可选非空 `cwd`。

### Fixed

- 修复 Windows 上 Core 直接 spawn `.cmd` / `.bat` MCP server 失败的问题；`.exe` / `.com` 与非 Windows 命令保持原启动方式。
- 含 CR/LF/NUL 的命令或参数不会被批处理包装，避免命令行注入。

## [v0.1.2] - 2026-12-22

统一所有出站 HTTP 请求的客户端标识为 `Moder/<version>`，并集中管理构建版本信息。

### Changed

- 模型 Provider 请求、MCP HTTP 请求与 `fetch_url` 网页抓取默认发送 `User-Agent: Moder/<version>`（例如 `Moder/0.1.2`），在 Magpie 等代理分析工具中显示为 `Moder`。
- Provider 配置与 MCP 配置中的自定义 `User-Agent` header 仍可覆盖默认值。
- 将 `build_version`、`build_commit`、`build_platform`、`build_time` 迁移到共享 `platform` 包（`platform/build_info.generated.mbt`），版本输出与 User-Agent 共用同一份构建信息；版本校验脚本与测试同步更新。

## [v0.1.1] - 2026-12-22

新增原生 OpenAI Responses API 适配、分层 PromptPlan 与 Windows verbatim 路径兼容，并重构 GitHub Pages 文档站点。

### Added

- 新增 `openai-responses` Provider：支持 `/responses` 流式协议、扁平函数工具 schema、`instructions`/`input` 映射、文本/推理/拒答/函数调用增量解析与 usage 统计。
- 支持 Responses 推理项回传：解析 `response.output_item.done` 与 `encrypted_content`，在 `store=false` 的工具循环中携带加密推理内容。
- 新增 `context.PromptPlan` 分层提示词模型：默认精准英文核心块（身份、规划、工具、工程、沟通）+ 强制安全与信任不变式 + Host/Workspace/Skills 上下文块，支持空块跳过与重复 ID 忽略。
- `turn/start.systemContext.systemPrompt` 支持外部系统提示词替换核心层；回合级注入优先于自定义 `agentProfile.systemPrompt`，安全不变式与补充上下文保持注入。
- 新增 `scripts/live-responses-test.mjs` 真实 Responses API 兼容性测试脚本，以及 PromptPlan、Responses 工具循环与 Windows 路径测试。

### Changed

- MBP v1 Schema 与 golden fixtures 同步支持 `openai-responses` Provider kind 与 `systemContext.systemPrompt`。
- 默认系统提示词升级为精准英文并模块化；工具循环的所有请求复用同一份编译后的 `instructions`。
- Responses API 请求仅通过 `instructions` 发送系统提示词，`input` 不重复注入 system/developer 消息。
- GitHub Pages 文档站点重构为响应式布局并内嵌本地字体资源；README、CI 与发布说明同步更新。

### Fixed

- 修复传入 `\\?\C:\...`、`\\?\UNC\...` 等 Windows verbatim 路径时回合立即失败的问题：路径统一归一化，超长路径与保留设备名自动使用扩展路径访问，设备/卷命名空间返回明确参数错误。
- 工具执行异常转换为结构化工具失败结果，避免未捕获异常中止回合；`serve --stdio` 的失败日志补充 `session` 与 `turn` 标识。
- 兼容 Windows 路径大小写与非标准盘符边界，并统一文件系统、Hooks、MCP、附件、会话锁与检查点路径的 OS 路径转换。

## [v0.1.0] - 2026-12-22

首个公开版本，提供可独立构建、发布与集成的 Moder Agent 内核。

### Added

- MoonBit Agent 内核：回合执行、上下文装配与压缩、工具循环、目标调度、后台任务、标题生成与子 Agent 任务。
- MBP v1 stdio NDJSON 协议服务端，覆盖 31 个方法与反向请求、15 个通知/取消事件与 18 个错误码。
- 工具与权限系统：内置文件、搜索、shell、待办、抓取与 Skill 工具，支持 Host 反向工具和交互审批。
- MCP stdio/HTTP 客户端、Skills 自动发现、Hooks 生命周期与审计。
- 事件溯源会话存储、JSONL 事件日志、会话分叉、文件检查点/回滚、附件校验与会话根目录锁。
- MBP v1 JSON Schema 与 11 份 golden fixtures。

### Build & Release

- GitHub Actions 三平台原生构建：`win32-x64`、`linux-x64`、`darwin-arm64`。
- 发布脚本生成平台清单、SHA-256 摘要与自检 `.tar.gz` 归档；构建路径改为解析 `moon build --output-json`。
- `v*` tag 自动创建 GitHub Release 并附加三平台归档与 `SHA256SUMS`。
- GitHub Pages 静态文档站点与项目 README、发布流程说明。

[v0.1.0]: https://github.com/fishlikewater/moder-core/releases/tag/v0.1.0
[v0.1.1]: https://github.com/fishlikewater/moder-core/releases/tag/v0.1.1
[v0.1.2]: https://github.com/fishlikewater/moder-core/releases/tag/v0.1.2
[v0.1.3]: https://github.com/fishlikewater/moder-core/releases/tag/v0.1.3
[v0.1.4]: https://github.com/fishlikewater/moder-core/releases/tag/v0.1.4
