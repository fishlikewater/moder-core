# moder-core

[![Build](https://github.com/fishlikewater/moder-core/actions/workflows/build.yml/badge.svg?branch=main)](https://github.com/fishlikewater/moder-core/actions/workflows/build.yml)
[![Release](https://img.shields.io/github/v/release/fishlikewater/moder-core?display_name=tag&sort=semver)](https://github.com/fishlikewater/moder-core/releases)
[![Docs](https://img.shields.io/badge/docs-GitHub%20Pages-0f766e)](https://fishlikewater.github.io/moder-core/)
[![License](https://img.shields.io/badge/license-Apache--2.0-blue.svg)](LICENSE)

`moder-core` 是 Moder 的 Agent 内核，用 [MoonBit](https://www.moonbitlang.com/) 编写并编译为原生 CLI。Host 通过 MBP v1（stdio 上的逐行 NDJSON）与它通信，模型调用、工具循环、会话与权限边界都在 Core 进程内完成。

[文档站点](https://fishlikewater.github.io/moder-core/) · [Releases](https://github.com/fishlikewater/moder-core/releases) · [MBP Schema](schema/mbp-v1.schema.json) · [Golden Fixtures](fixtures/mbp/README.md) · [CHANGELOG](CHANGELOG.md) · [Issues](https://github.com/fishlikewater/moder-core/issues)

当前版本 `v0.1.11`（2026-12-31），Apache-2.0，官方归档覆盖 Windows x64、Linux x64 与 macOS arm64。

## 包含什么

- **Agent 回合**：Anthropic、OpenAI Chat Completions、OpenAI Responses；支持图片输入、上下文预算、流式调用、工具循环、重试/编辑/打断、上下文压缩、目标调度、后台任务与子 Agent。
- **模型错误处理**：余额不足、认证失败、限流等模型服务错误返回脱敏的可读提示与结构化 `category`／`status`／`providerCode`，余额不足不自动重试。
- **图片生成**：[MBP 异步媒体任务](#图片生成与媒体任务)和 `image_generate` 工具共用图片服务与 Adapter Registry；生成文件保存在会话目录 artifacts，协议只返回图片元数据。
- **工具与权限**：12 个内置工具、Host 反向工具、workspace 路径约束、权限模式、交互审批和高风险命令检测。
- **扩展与会话**：MCP（stdio / HTTP）、Skills、Hooks；JSONL 事件日志、会话分叉、检查点/回滚与会话根锁。
- **协议与发布**：MBP v1 Schema 与 12 份 golden fixtures；三平台原生归档，附带 `manifest.json` 和 SHA-256。
- **实现约定**：`PromptPlan` 分层装配系统提示词；Responses 使用 `instructions`；出站 HTTP 默认 `User-Agent: Moder/<version>`。

## 快速开始

预构建包不依赖 Node.js 或 MoonBit。

| 平台 | 架构 | 下载 |
| --- | --- | --- |
| Windows | x64 | [`moder-core-0.1.11-win32-x64.tar.gz`](https://github.com/fishlikewater/moder-core/releases/download/v0.1.11/moder-core-0.1.11-win32-x64.tar.gz) |
| Linux | x64 | [`moder-core-0.1.11-linux-x64.tar.gz`](https://github.com/fishlikewater/moder-core/releases/download/v0.1.11/moder-core-0.1.11-linux-x64.tar.gz) |
| macOS | arm64 | [`moder-core-0.1.11-darwin-arm64.tar.gz`](https://github.com/fishlikewater/moder-core/releases/download/v0.1.11/moder-core-0.1.11-darwin-arm64.tar.gz) |

**Windows（PowerShell）**

```powershell
New-Item -ItemType Directory -Force moder-core-win32-x64 | Out-Null
tar -xzf moder-core-0.1.11-win32-x64.tar.gz -C moder-core-win32-x64
.\moder-core-win32-x64\moder-core.exe version
.\moder-core-win32-x64\moder-core.exe doctor
```

**Linux**

```bash
mkdir -p moder-core-linux-x64
tar -xzf moder-core-0.1.11-linux-x64.tar.gz -C moder-core-linux-x64
./moder-core-linux-x64/moder-core version
./moder-core-linux-x64/moder-core doctor
```

**macOS**

```bash
mkdir -p moder-core-darwin-arm64
tar -xzf moder-core-0.1.11-darwin-arm64.tar.gz -C moder-core-darwin-arm64
./moder-core-darwin-arm64/moder-core version
./moder-core-darwin-arm64/moder-core doctor
```

**校验并启动**

每个 Release 附带 `SHA256SUMS`；归档内的 `manifest.json` 记录二进制与契约摘要。

```bash
# Linux
sha256sum -c SHA256SUMS

# macOS
shasum -a 256 -c SHA256SUMS
```

```powershell
Get-FileHash .\moder-core-0.1.11-win32-x64.tar.gz -Algorithm SHA256
```

```text
moder-core serve --stdio
```

## CLI

| 命令 | 说明 |
| --- | --- |
| `moder-core serve --stdio` | 在 stdin/stdout 上提供 MBP v1 服务，stderr 输出诊断日志 |
| `moder-core version` | 输出版本 |
| `moder-core doctor` | 输出 JSON 格式的版本、构建信息与会话目录 |
| `moder-core doctor --offline` | 输出不联网、不读凭证、不执行命令的脱敏诊断摘要 |
| `moder-core capabilities --json` | 离线输出协议能力、方法和事件清单 |
| `moder-core schema --json` | 离线输出 Schema/catalog 摘要、摘要哈希和错误码 |

### TypeScript Host SDK

`sdk/typescript/` 提供由 Schema/catalog 生成的严格类型 Node.js Host 封装，支持 stdio
分帧、反向请求、事件订阅、取消和断线恢复。`initialize()` 默认只发送旧 Core 必须理解的
稳定字段；需要发送 `workspace`、`capabilities`、`config` 或 `agentProfile` 等可选字段时，
显式传入 `{ sendOptional: true }`，避免把未协商字段发给旧 Core。SDK 不会自动重发有副作用的请求；连接在
`turn/start`、工具审批、媒体提交或 Goal 更新期间断开时返回 `OutcomeUnknownError`，
Host 应使用幂等键或查询接口确认结果后再决定下一步。安全查询超时时返回
`RequestTimeoutError`，副作用请求超时同样返回 `OutcomeUnknownError`；两者都只清理本地 pending，
不会隐式重发请求。重连时旧 Core 子进程的迟到退出或数据事件不会覆盖新连接。

```powershell
cd sdk/typescript
npm ci
npm run typecheck
npm test
```

`npm test` 自动运行真实 Core + 本地环回 `openai-compatible` 模型示例
`sdk/typescript/examples/quickstart.ts`：配置 Provider、创建会话、执行 `turn/start`，
并对 `message/delta`、`message/completed`、`turn/completed` 与环回模型请求作断言。
示例优先读取 `MODER_CORE`，否则查找仓库已构建的 `dist/<platform>/moder-core`；
在 SDK 目录执行 `node dist/examples/quickstart.js` 可单独运行。CI 使用
`MODER_REQUIRE_NATIVE_SMOKE=1`，缺少真实二进制时测试失败而不是跳过。详见
`sdk/typescript/README.md`。

SDK 类型文件 `src/types.generated.ts`、开发者参考和 `schema/mbp-catalog.json` 都由
`node scripts/generate-mbp.mjs --check` 校验，不能单独手工修改。

## MBP v1 协议

MBP v1 使用 stdin/stdout 上的 UTF-8 NDJSON 帧，单帧上限 8 MiB，`initialize` 必须为首帧。Host 可发起常规请求，Core 可通过 `host/tool/*` 与 `host/interaction/request` 反向调用 Host，并支持 `request/cancel`。

当前源码契约覆盖 49 个方法与反向请求、20 个通知/取消、20 个错误码和 12 份 golden fixtures。完整说明见[文档站点](https://fishlikewater.github.io/moder-core/#protocol)、[开发者中心](docs/developers.html)、[JSON Schema](schema/mbp-v1.schema.json) 与 [fixtures/mbp/](fixtures/mbp/README.md)。

### 开发者中心与协议参考

开发者中心由 `scripts/generate-mbp.mjs` 从 Schema 和 golden fixtures 生成，不维护第二份手写协议清单：

```powershell
node scripts/generate-mbp.mjs
node scripts/generate-mbp.mjs --check
```

打开 [`docs/developers.html`](docs/developers.html) 可以离线检索能力地图、方法、事件、错误码、fixtures，并运行无密钥的握手、回合通知、结构化错误、取消恢复和能力降级场景。页面只读取生成的本地 reference，不联网、不读取 API Key、不执行 Core；实时平台、Provider、模型和权限可用性仍需在握手后查询 `capabilities/list` / `capabilities/get`。SDK、Playground 和三平台 smoke 的跨层合同见 [MBP SDK/Playground contract](docs/mbp-sdk-playground.md)。

### Host 接入：先看能力，再发请求

启动 `moder-core serve --stdio`，依次发送以下两帧，每行一个 JSON，等第一帧成功再发第二帧。探测不需要模型或 API Key。

```jsonl
{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"mbp/1"}}
{"jsonrpc":"2.0","id":2,"method":"server/info","params":{}}
```

首帧的 `result.capabilities` 已足够判断 Core 的可选能力，`server/info` 只用于复查。Host 在首帧 `params.capabilities` 声明的是自己能响应的反向调用，不是 Core 的能力清单。需要工作区或 Host 交互时，原始 MBP Host 可从首次握手带上相应配置；TypeScript SDK 则显式使用 `initialize(params, { sendOptional: true })`，见[握手示例](fixtures/mbp/initialize.json)。

| 要接入什么 | 先检查什么 | 调用与结果 | 请求样例 |
| --- | --- | --- | --- |
| 最小对话 | 需要增量显示时查 `streaming` | `config/providers/set` → `session/create` → `turn/start`。`accepted` 只是受理，按 `turnId` 等待 `turn/completed` | [配置](fixtures/mbp/config.json) · [会话](fixtures/mbp/session.json) · [回合](fixtures/mbp/turn.json) · [事件](fixtures/mbp/events.json) |
| 目标管理 | 查 `runtimeInfo.runBudget`、`goalUpdate`、`goalComplete`；基础 Goal 方法不假设有独立开关 | `goal/set`、`goal/pause`、`goal/resume`、`goal/update`、`goal/complete`、`goal/clear`；监听 `goal/updated`，重连查 `session/get` | [目标](fixtures/mbp/goal.json) |
| 图片生成 | `media` 仅表示有媒体接口；配置模型后用 `media/capabilities` 确认操作、参数和限制 | `media/generate` → 按 `jobId` 查 `media/status` 或等待 `media/completed` | [媒体](fixtures/mbp/media.json) |
| 执行隔离 | 检查 `executionPolicy`、`runtimeInfo.shellLimits`、`sandboxInfo.available` 及 `processLimitMode` | `workspace/configure`；读取 `executionEnforcement` 区分实际强制的边界；隔离是必需条件时，不可用就停止，不改为普通执行 | [工作区](fixtures/mbp/config.json) |
| Host 工具与审批 | 只有实现了对应反向请求才声明 `pluginTools`、`hostInteractions` | 持续读取 stdout，按 Core 发来的请求 id 回应 `host/tool/*` 或 `host/interaction/request` | [反向调用](fixtures/mbp/reverse-requests.json) |

**能力缺失时**，不要按版本号猜测支持，也不要在操作有副作用时靠试调用探测。可选功能可以隐藏；必需条件无法满足时明确提示原因。Schema 描述帧格式，不等同于本次运行的平台、权限或上游模型承诺。

**协议演进规则**

- 请求、响应和取消帧的 `id` 接受整数或非空字符串；空字符串和非整数数字返回 `-32600`。Core 发起的 `host/*` 反向请求仍使用 `m-<n>`，便于与 Host 的响应关联。
- `initialize.capabilities` 与 `server/info.capabilities` 按“新增可选键、忽略未知键”演进；Host 不应因不认识的 capability 拒绝初始化。现有 `initialize` 响应字段保持不变。
- `event` 与通知的 Schema 对已知方法继续校验负载，同时允许未来新增方法通过；旧 Host 应按方法名忽略未知事件，而不是把整个会话判定为损坏。

**异步压缩与事件持久化**

`session/compact` 会在独立后台任务中调用模型，期间 Core 仍可持续处理其他请求并输出事件；该会话在压缩完成前会拒绝新的 `turn/start` 或并发 `session/compact`（`-32002`）。请求结果（成功或结构化错误）仍按原请求 `id` 返回。Host 可用 `request/cancel` 发送相同的请求 `id` 取消进行中的压缩。

`session/get` 从最新的 `usage/updated` 或 `summary` 读取 `context` 预算快照，并以快照归属 `snapshotModel` 对照当前会话模型和配置重新投影窗口、输出预留与计数档位；同归属窗口变化会重算剩余量，模型或档位变化使旧快照失效为 `stale`，不沿用旧模型预算。压缩后保留 `snapshotModel` 而清空实测锚点 `measurementModel`，因此切换同档位模型也不能复用压缩后的纯估算。会话缓存避免重复全量解析，索引只在结构性变化或修复时刷新；图片物化按路径、mtime 与大小做有界内存缓存，不写入会话事件。

### 通用 Harness Runtime

- **上下文治理**：`context/pressure` 表示 Core 已接近模型窗口。已配置窗口时 Core 会先估算，再自动压缩一次；压缩后仍超限返回 `context_overflow`。没有 `contextWindow` 时只报告 `source=unknown`，不伪造精确剩余量。`contextBudget` 在保留旧字段的同时，用 `windowSource`、`measurementSource`、`snapshotModel`、`estimatedPromptTokens`、`incrementalTokens`、`calibrationDeltaTokens`、`nextRequestBudgetTokens` 与 `accountingComplete` 区分已知窗口、上次完整 Provider 实测、锚点后的增量估算和下次可用预算；缺失/不完整 usage 或模型/档位切换会把旧快照标为 `stale`，缓存命中不扣减逻辑上下文。模型可配置 `tokenCounter`（`generic-v1`/`compact-v1`/`dense-v1`，缺省通用回退），计数为确定性近似而非厂商 tokenizer；`session/compact` 成功结果和 `summary` 事件携带压缩后同一 `context`，节省量按本地同口径计算。图片附件可声明 `detail`，Core 从 PNG/JPEG/GIF/WebP 文件头读取并持久化宽高，按分辨率/detail 估算，无法解析时回退有界字节估算并注明来源；图片附件元数据不重复计入文本历史 token。完整口径与限制见 [E02 Context Engine](docs/e02-context-engine.md)。
- **统一任务查询**：`job/list`、`job/status`、`job/cancel` 覆盖回合、压缩、后台和媒体任务。终态快照持久化到会话目录，Core 重启后仍可查询，`job/status` 不依赖实时通知是否已到达。`job/cancel`、`turn/interrupt` 和 `request/cancel` 接受的取消会保留 `cancelled` 与取消原因；首次终态（含错误与取消原因）不可被后续终态或 `queued`／`running` 更新覆盖。取消只有在终态持久化成功后才确认成功；写入失败会返回 `internal_error`，不会假称已取消。
- 如果 Core 退出时普通任务处于 `queued` 或 `running`，下次启动会将它恢复为 `failed`，并附带 `error=job_recovery_failed` 与 `recovery.code=core_restart`；活动媒体任务则恢复为 `expired`，附带 `code=media_error`、`category=expired`，保留 `providerHandle` 与 `recovery` 信息且不重新提交 Provider。Core 不会把无法恢复的外部进程或供应商请求伪装成仍在运行；同一个 `jobId` 只保留首次接受的终态，后续完成、失败或活动状态都不会覆盖它。
- **工具授权**：有效工具集合按会话 `toolPolicy`、当前 Skill 的 `allowed-tools` 和 denylist 计算，再经过 `ExecutionPolicy`。`yolo` 不绕过进程、网络、输出和时长限制。`parallelReadOnlyTools=true` 只对 yolo 模式下标记为只读的内置工具启用；写工具、MCP、Host 工具保持串行。
- **执行策略配置**：Host 可用 `workspace/configure.executionPolicy` 设置 `filesystem`、`network`、`process`、`environment`、`sandbox` 和资源限制。`sandbox=platform` 下前台与后台 shell 均经过原生启动器；不支持的策略返回 `sandbox_policy_unsupported`，适配器不可用返回 `sandbox_unavailable`，不会降级为普通进程。
- **平台沙箱矩阵**：`capabilities.sandboxInfo` 包含 `available`、`kind`、`reason`，可用时另含 `processLimitMode`。Linux 使用 `bubblewrap` 和 user/PID/network namespace，结合 `ulimit -u` 与 `/proc` 采样监督；`ulimit` 不是独立沙箱的进程配额。Windows 使用独立 AppContainer、工作区 DACL 和 Job Object，进程上限为 `hard`，并通过恢复日志回收遗留授权。macOS 使用 Seatbelt 强制工作区文件和网络边界，进程上限为 `supervised`：采样后终止可追踪进程，不能阻止瞬时超限，也可能遗漏采样间已重归属的后代。剥离环境时 `HOME` 和 `TMPDIR` 指向工作区。探测失败返回 `macos_sandbox_exec_unavailable` 或 `macos_sandbox_probe_failed`。设置 `MODER_SANDBOX_FORCE_UNAVAILABLE=1` 可强制禁用适配器。当前只约束前后台 shell，不覆盖 MCP stdio、hooks 或 Host 工具进程。
- **沙箱测试与 CI**：三平台 CI 均要求真实适配器可用。`platform/sandbox_test.mbt` 验证文件越界、网络拒绝/允许、环境清理、超时、输出限制、进程限制与取消清理；macOS 验证监督式超限而非内核硬封顶。发布校验拒绝包含 `moder_sandbox_test_` 测试辅助符号的正式二进制。
- macOS 使用系统 `sandbox-exec`、`/bin/bash` 和 `libproc` 探测能力。沙箱中的 `sh` 和 `/bin/sh` 使用系统 Bash 的 POSIX 模式；另支持系统 `/bin/bash` 和 `/bin/zsh`。其他 shell 或启动确认失败时拒绝执行。
- macOS 的只读运行时例外包括系统程序、库及必要的系统配置。`dyld` 启动还需要读取根目录 `/` 本身，因此可能看到根目录的一级名称。这不是对子路径的递归授权，不能据此列出用户目录、工作区父目录或读取相邻文件。
- **进度与待办**：工具统一发送 `tool/started`、`tool/progress` 和 `tool/completed`；`todo_write` 发送结构化 `todo/updated`，Host 不需要从自然语言推断执行状态。
- **Provider 请求合同**：见 [turn_start_request_options](fixtures/mbp/turn.json) 和 [Schema](schema/mbp-v1.schema.json) 的 `providerRequestOptions`。模型声明不支持时返回 `provider_capability`，参数不合法或适配器无法表达时返回 `invalid_request`。旧配置缺省或留空模型能力时保持兼容，不代表上游已验证支持。回合已受理的错误从 `turn/completed.error` 读取。

| `requestOptions` | OpenAI Chat 兼容 | OpenAI Responses | Anthropic 适配器 |
| --- | --- | --- | --- |
| `temperature` | `temperature`（0–2） | `temperature`（0–2） | `temperature`（0–1） |
| `topP` | `top_p` | `top_p` | `top_p` |
| `maxOutputTokens` | `max_tokens` | `max_output_tokens` | `max_tokens` |
| `reasoningEffort` | `reasoning_effort` | `reasoning.effort` | 发包前拒绝 |
| `toolChoice` 指定工具 | `tool_choice.function.name` | `tool_choice.name` | `tool_choice.name`（`type: "tool"`） |
| `responseFormat` | `response_format` | `text.format`（展开 `json_schema`） | 发包前拒绝 |
| `promptCache` | `auto` 发送 `prompt_cache_key` | 同左 | 发包前拒绝 |
| `parallelToolCalls` | `parallel_tool_calls` | `parallel_tool_calls` | 发包前拒绝 |

requestOptions.timeouts 可选设置 connectMs、firstContentMs、idleMs、totalMs（正整数毫秒）。totalMs 跨重试和退避计算；取消优先于超时。超时失败使用 category=timeout，并以 providerCode 区分 connect_timeout、first_content_timeout、idle_timeout、total_timeout；已输出正文后不会自动重试。

- 显式输出上限同时用于上下文预留，不得超过已知模型上限。`toolChoice` 支持 `auto`、`none`、`required` 或 `{"name":"工具名"}`；指定工具须在当前工具目录内。兼容 Chat 的嵌套 `function.name`。
- `responseFormat` 支持 `text`、`json_object` 或带 `json_schema` 的定义，只约束单次模型请求，不保证多步 Agent 的最终输出。`promptCache: "disabled"` 不发送 Core 缓存键，不承诺关闭供应商自动缓存。`parallelToolCalls` 控制模型请求，不授予工具权限。
- `usage/updated.usageComplete=false` 表示本次回合可能仍有未收到的服务商用量；失败、取消或超时也会尽力写出已经确认的用量。此时数值是已确认量或兼容性占位，不代表最终消费为 0，Host 不应把它当作完整账单。
- **Provider telemetry**：`usage/updated.providerTelemetry` 记录脱敏的 `requestId`、请求耗时、首 token 延迟和重试次数。Core 不计算价格、余额或账单。
- **MCP 与生命周期**：`mcp/status` 附带协商到的 `tools`、`resources`、`prompts` 等 capability。握手后客户端只调用服务端实际声明的 `tools/list`、`resources/list`、`prompts/list`，因此 resources-only 或 prompts-only 服务器也能连接。协商成功后，Host 可用 `mcp/resources/list`、`mcp/resources/read`、`mcp/prompts/list` 和 `mcp/prompts/get` 调用对应 MCP 方法；同名资源或模板存在多个服务器时必须传入 `server`，未指定且存在歧义返回 `-32602`，未协商能力稳定返回 `-32008 unsupported_capability`，超时、取消和传输断开不会伪造成功。`mcp/resources/read` 与 `mcp/prompts/get` 只返回有界文本和元数据（单段文本最多 64 KiB、完整结果最多 256 KiB、最多 128 项），二进制 `blob`、Base64/data URI、图片或音频提示内容以及签名 URL 会返回明确错误，不会进入 MBP 帧或事件。Hooks 支持 `SessionStart/End`、`TurnStart/End`、工具、后台、子代理、压缩和 `ProviderError` 生命周期名。
- **检查点恢复**：内置 `write_file`/`edit_file` 先在会话检查点持久化原始字节，再通过同目录临时文件和原子替换更新目标。`session/rewindFiles` 返回 `restored`、`failed`、`conflicts` 和 `notRestored:["external_side_effects"]`；可选 `dryRun:true` 只预检并返回 `wouldRestore`，不修改文件或会话。写后外部修改、未知旧版本、损坏备份或清单会按路径报告冲突并保留文件，不会静默覆盖或删除。文件快照可以恢复，外部网络、进程和服务端副作用不会被误报为已回滚。

- **Goal 预算分层**：`session/create.limits` 可设置 Session 模板及父限，`goal/set.limits` 按字段覆盖，未给出的字段继承；`session/get` 的目标结果返回 `effectiveLimits`、`limitSources` 和当前 `budget`。`goal/update` 只在运行中调整绝对上限，不更换目标、不清零消费、不自动恢复；跨越父限或非法值在落盘前拒绝。回合、实际 Provider 请求、Token、活动时长、工具调用与子任务并发共享同一预算，耗尽、Token 未知或连续无进展时暂停并给出 `reason`/`limit`，重启后保留计数。`goal/complete` 显式完成目标，旧 Host 不依赖新字段也可继续使用基础方法。
- **回合幂等与历史版本**：`turn/start`、`turn/edit`、`turn/retry` 的 `idempotencyKey` 在受理落盘时记录摘要与结果，响应丢失或 Core 重启后重发同一请求返回原 `turnId` 和 `replayed:true`；不同请求复用同一键返回 `-32602`，fork 与同名重建互不污染。改写历史会提升 `historyRevision`，`session/events` 对旧游标返回 `resyncRequired:true` 和空页；`session/rewindFiles` 支持 `rewindPreview`，预检不修改文件或会话。
- **首次终态持久化**：回合正常完成、错误和已确认取消共享同一首次终态决定；`turn/completed`、Job 快照与元数据投影失败都不会确认成功或允许迟到的成功覆盖取消。重启后查询与重放恢复同一终态，不重复调用模型、工具或执行外部副作用。
- **执行边界与 Shell 限额**：`workspace/configure` 返回 `executionEnforcement`，明确当前是 `ordinary` 还是 `platform-sandbox`，以及文件、网络、环境、进程、时长、输出限制的实际执行方式。普通模式不宣称 OS 隔离或硬进程配额，并拒绝无法兑现的 `network=allowlist`、`environment=allowlist|stripped`。前后台 shell 统一执行有效时长与 stdout/stderr 合计字节上限；超时、超限、取消或清理失败都会回收可追踪进程树并报告 `timeout`、`output_limit`、`cancelled`、`cleanup_failed` 等明确结果。平台沙箱路径保留 hard/supervised 进程限制并继续 fail-closed，不降级为普通执行。

### 断点续读与中断恢复

`message/delta` 和 `tool/progress` 只实时发送，不写入 `events.jsonl`。`lastSeq` 是实时序号上界，`lastDurableSeq` 是最后一条可回放事件的序号（没有时为 0）。Core 分段预留实时序号，进程重启时跳过未用完的序号。**序号不连续或收到空页，不代表历史丢失。**

Host 用 `session/events` 的 `fromSeq`（含下界，默认 1）读取持久事件。处理完一页后保存 `nextSeq`，仅在 `hasMore=true` 时立即翻页。空页的 `nextSeq` 是 `lastDurableSeq + 1`，不要用实时通知推进持久游标。例如已持久化到 2，又收到两条实时通知，查询 `fromSeq=3` 会得到：

```json
{"events":[],"nextSeq":3,"lastSeq":4,"lastDurableSeq":2,"hasMore":false,"resyncRequired":false}
```

`resyncRequired=true` 表示 `fromSeq` 已超过 `lastSeq + 1`。此时重新 `session/load` 并核对本地历史。`replay.status=repaired` 不一定丢失历史：看 `replay.recovery.historyTruncated` 判断日志是否损坏或缺失。重试或编辑会改写历史，Host 应移除被替换的本地分支，不能靠序号连续性判断。`session/fork` 只复制指定上界以内的持久事件，保留原序号。

当 `capabilities.turnInfo.completionDetails` 为 `true` 时，`turn/completed` 可额外返回 `completionDetails`。旧 Host 继续按 `stopReason` 判断；`length`（输出截断）、`content_filter`、`refusal`、`context_overflow`、`incomplete` 和 `stream_interrupted` 都是 `stopReason=error`，不会执行该步工具。`providerReason` 只返回已知标识，`partial` 表示附带正文，`canContinue` 只用于提示用户另发请求，不能据此自动重放。完整的工具交接是中间步骤，不结束回合。

取消或模型失败时，`turn/completed` 可携带 `partialMessage: {"status":"cancelled","text":"已生成的部分正文"}`，失败时状态为 `failed`。用它**替换**该 `turnId` 当前步骤的流式草稿，不要再次拼接。它不是 `message/completed`，不会作为助手消息发送给模型。没有正文时不返回该字段。

Core 在首段正文到达时写临时检查点，之后每累计 4096 个 UTF-16 单元或距上次写入满 2 秒且有新正文时追加。正常完成后清理。进程意外退出后，Core 只恢复到最后一个完整检查点，未写入的尾部可能丢失。未闭合的运行中回合会补记 `turn/completed`（`stopReason=error`、`error.code=turn_interrupted`），可恢复的正文标为 `interrupted`。`session/load` 的 `replay.recovery` 提供 `interruptedTurnId` 和 `partialMessageAvailable`；具体正文从 `session/events` 读取。不会自动重跑模型或工具。

### 向用户展示模型错误

`turn/start` 成功只表示回合已受理。收到 `turn/completed` 且 `params.stopReason` 为 `error` 时，UI 应将 `params.error.message` 作为纯文本显示，不必解析 stderr。例：

```json
{
  "code": "provider_error",
  "message": "模型服务余额或额度不足，请检查账户额度、充值或更换 API Key。服务商提示（HTTP 429）：本月额度已耗尽",
  "category": "insufficient_quota",
  "providerCode": "insufficient_quota",
  "status": 429,
  "retryable": false
}
```

`category` 可用于选择操作：`insufficient_quota` 提示检查账单，`authentication_error` 提示检查密钥，`rate_limit` 提示稍后再试。是否可重试以 `retryable` 为准，不要仅凭 HTTP 状态判断：额度耗尽也可能返回 429，流内错误可能返回 200，未收到响应时为 0。`providerCode` 仅在服务商提供有效错误码时出现。旧版本缺少扩展字段时直接展示 `message`。

`session/events` 回放相同的 `data.error`；`session/compact` 失败时，JSON-RPC 错误码仍为 `-32005`，说明位于 `error.message`，分类等字段位于 `error.data`。

### 图片输入与上下文窗口

`turn/start.input.attachments` 继续传入工作区内的本地文件。`image/*` 文件会在请求发出前按 Provider 协议转换成图片输入：OpenAI Chat Completions 使用 `image_url`，OpenAI Responses 使用 `input_image`，Anthropic 使用 Base64 `image` block。附件可选声明 `detail`（`auto`/`low`/`high`）；OpenAI 两协议仅在显式 `low`/`high` 时发送实际 `detail`，`auto` 省略以保持旧请求形态，Anthropic 不发送该字段并按 `auto` 记账。Core 从已校验图片头读取 PNG/JPEG/GIF/WebP 宽高并写入附件元数据，解析失败回退字节估算且不生成假尺寸。session event 只保存路径、名称、MIME、可选 `sizeBytes`、由 Core 读取的 `width`/`height` 和显式 `detail`，不会保存图片 Base64。

Core 当前仍执行每个 turn 最多 16 个附件、合计 8 MiB 的本地安全校验；这是传输层保护，不代表所有 Provider 的图片限制或计费规则。下游可以根据具体模型配置更严格地预检。

`usage/updated` 保留累计 `usage` 和当前回合 `turnUsage`，并可附带 `context`。旧 `context.source=core-estimate` 表示 Core 根据系统提示词、工具定义、消息历史和图片预算估算；`provider-usage` 表示存在与当前 Provider/模型绑定的完整实测锚点；`unknown` 表示模型没有配置 `contextWindow` 或账本不完整/已 stale。完整 Provider usage 是唯一实测，后续新增消息只做增量估算并等待下一次实测重锚定；`calibrationDeltaTokens` 记录实测与锚点本地估算的差值。缓存命中只影响成本和延迟，不从逻辑上下文占用中扣除。Core 提供数据和状态，下游 UI 决定展示方式；Core 不向任意服务商假装探测精确上下文上限，也不负责视频生成。

`PromptPlan` 固定按 Core/Override、Invariant、Workspace、Skills、Host 的层序装配，动态 Host/hook 文本只进入末尾 `host_context`；工具定义去重后按名称确定排序，不随发现顺序抖动。`usage/updated.promptPlan` 与 `session/get.promptPlan` 为可选字段，报告六个固定分区、`stablePrefixDigest`、`dynamicDigest`、分协议缓存策略和有序 `changeReasons`。OpenAI Chat/Responses 仅在 `promptCache=auto` 且模型声明 `promptCache` 能力时发送既有 `prompt_cache_key:"moder"`，Anthropic 对任何显式 `promptCache` 仍在发包前以 `unsupported_promptCache` 拒绝并留下真实缓存诊断；诊断不承诺实际命中率或性能收益，`cacheReadTokens`/`cacheWriteTokens` 仍原样来自 Provider usage。完整口径与限制见 [E03 PromptPlan 与缓存前缀工程](docs/e03-prompt-plan-cache-prefix.md)。

### 图片生成与媒体任务

**先检查能力，再配置模型。** `initialize` 或 `server/info` 返回 `result.capabilities.media: true` 表示 Core 支持媒体任务，不代表上游已开通模型。Host 在 `config/providers/set` 中声明媒体模型，聊天模型仍由 `models` 声明；同一 Provider 的模型 ID 在 `imageModels` 与 `mediaModels` 合并后必须唯一。

- **兼容声明**：`"imageModels":[{"id":"img-1"}]` 继续用于 `openai-compatible` / `openai-responses` Provider，映射到 `openai-images` 协议家族的文生图能力。
- **统一声明**：`mediaModels[]` 可声明 `id`、`protocolFamily`、`kinds`、`operations`、`cancel`、`artifactTypes` 和 `optionsSchema`。`cancel` 为 `core`、`provider` 或 `unsupported`；`optionsSchema` 描述可接受的 `providerOptions` 类型、枚举和范围。`media/capabilities` 只列出已配置且有可用 Adapter 的模型能力，并返回稳定状态与 `reason`；每个能力同时声明实际支持的 `constraints` 与过滤后的 `optionsSchema`。Adapter 不支持的 `providerOptions` 不会暴露给 Host；若模型将某个 Adapter 不支持的选项声明为 `required`，该模型能力视为不可用。

**Host 直接发起媒体任务。** Host 只发送统一公共字段，不发送 Provider 原生 body、URL 模板、任意 Header 或 API Key。第一条响应只表示受理；使用实际返回的 `jobId` 查询或取消。完整帧见 [media.json](fixtures/mbp/media.json)。

```jsonl
{"jsonrpc":"2.0","id":1,"method":"media/generate","params":{"sessionId":"s1","kind":"image","operation":"image_generation","prompt":"雪地里的一只红狐","count":1,"constraints":{"size":"1024x1024","quality":"high"},"idempotencyKey":"fox-001","providerOptions":{"style":"vivid"},"model":{"providerId":"p1","modelId":"img-1"}}}
{"jsonrpc":"2.0","id":1,"result":{"accepted":true,"jobId":"media_123_1","sessionId":"s1","model":{"providerId":"p1","modelId":"img-1"},"status":"queued","mediaKind":"image","operation":"image_generation"}}
{"jsonrpc":"2.0","id":2,"method":"media/status","params":{"jobId":"media_123_1"}}
{"jsonrpc":"2.0","id":3,"method":"media/cancel","params":{"jobId":"media_123_1"}}
```

- **统一输入**：`kind` 支持 `image`、`video`；`operation` 支持 `image_generation`、`image_edit`、`image_variation`、`video_generation`。`inputs[]` 通过 `artifactPath` 引用最多 4 个工作区文件；`constraints` 支持 `size`、`quality`、`aspectRatio` 和 `durationSeconds`。旧 `size`、`quality` 与 `imageModels` 保持兼容（旧 `imageModels.id` 保留原有的非空与唯一规则）；冲突、未知顶层字段、未知 constraints/input/model 字段、当前 Adapter 能力未声明的约束，以及未在模型 `optionsSchema` 声明或被 Adapter 过滤掉的 `providerOptions` 都在创建任务前返回 `-32602`，不会静默丢弃。
- **职责边界**：Host → Core 公共请求 → Core 校验能力与扩展参数 → Adapter Registry 选择协议适配器 → Adapter 完成 Provider 字段映射、认证和响应规范化 → Core 统一持久化状态并物化 artifact。当前真实内置适配器为 OpenAI-compatible 图片生成（`POST {baseUrl}/images/generations`，支持 Base64 或受限 HTTP(S) 下载）；图片编辑、图片变体和视频生成没有真实适配器时稳定返回 `-32008 unsupported_capability`，不创建假任务、假进度或假 artifact。
- **状态与事件**：任务状态为 `queued`、`submitted`、`running`、`cancel_requested`、`completed`、`failed`、`cancelled`、`expired`。进入执行时发 `media/started`；异步提交、运行进度或取消请求变化发 `media/updated`；终态统一发 `media/completed`。`media/status` 查询当前活动任务及最近 256 个终态；`job/status` 与 `job/list` 对活动及终态媒体任务都返回完整持久化快照（包含请求标识、handle、进度、artifact 与脱敏错误）。异步媒体任务由 Core 按 `providerHandle.pollAfterMs` 与轮询结果返回的延迟自动调度，到期前不调用 Adapter，Host 无需轮询。
- **幂等与恢复**：相同会话内相同 `idempotencyKey` 且规范化请求一致时返回原任务（`replayed:true` 与当前状态），不同请求复用同一 key 返回 `-32602`；幂等指纹对 `providerOptions` 键做确定性排序，不受配置声明顺序影响。异步提交返回的 opaque `providerHandle` 会在轮询前持久化；`cancel.mode=core` 的取消会先持久化完整 `cancelled` 终态快照，再确认取消，因此重启后同 key 重放仍命中原任务。Core 重启时未终态的活动媒体任务转为 `expired`，保留 handle 和 `recovery` 信息，不重复提交 Provider，也不会自动扣费重试。
- **结果与错误**：`images[]` 保留旧字段，`artifacts[]` 统一返回 `artifactPath`、`mimeType`、`sizeBytes`。图片和视频分别写入会话目录 `artifacts/images/`、`artifacts/videos/`，经 MIME、数量、大小校验和原子写入；取消会清理未完成文件。图片字节、Base64、data URI、签名或普通 URL、Provider 原始响应、Header 和 API Key 不进入响应、事件或持久化日志。快照会记录 `prompt`，请勿在提示词中放置密钥。失败时直接展示脱敏后的 `error.message`，并按 `code`、`category`、`retryable`、`status` 和可选 `providerCode` 处理。
- **取消语义**：`media/cancel` 返回 `cancelled:true` 表示本地已接受；`cancel.mode` 区分 `core`、`provider` 和 `unsupported`。`provider` 模式在适配器确认前进入 `cancel_requested`，最终结果以 `media/completed` 为准；`unsupported`、Provider 拒绝或终态后取消返回 `cancelled:false`。也可发送 `request/cancel` 通知，令 `params.id` 等于 **jobId**。停止本地请求或取消任务不保证上游立即停止生成或免于计费。

**模型工具调用。** 配置可用图片模型后，`image_generate` 通过既有工具循环执行，并与 `media/generate` 共享 Adapter Registry、能力约束、`providerOptions` 校验和 artifact MIME/数量/大小限制；`providerId`、`modelId` 为顶层可选参数，也接受 `constraints` 与 `providerOptions`。工具受 `toolPolicy`、Hooks 和 `network` 权限约束：`plan` 拒绝，`build`、`edit`、`guarded` 需审批，`yolo` 允许。监听 `tool/started` 和 `tool/completed`，首张图片路径在 `artifactPath`，通过 `turn/interrupt` 取消。工具不额外创建 `media/*` 任务；同步工具调用遇到只返回 `pending` 的异步 Adapter 时会明确报错，不伪造成功。Host 直接调用 `media/generate` 不走工具审批，应由 Host 确认用户意图。

**上游与限制。** `prompt` 最长 16000 字符，`count` 默认 1、最多 4；`size`、`quality`、`aspectRatio` 分别最多 64、32、32 字符；`durationSeconds` 为 1–600 秒；`providerOptions` 最多 16 项且只接受字符串、整数或布尔值。单图最多 12 MiB、图片合计 32 MiB，视频单产物与合计最多 64 MiB；响应体最多 64 MiB，单次尝试超时 180 秒。仅对可重试的限流或服务端错误最多重试两次；余额不足、超时、连接中断、响应解析、artifact 写入和 `unsupported_capability` 不自动重试。

## 环境变量

| 变量 | 作用 |
| --- | --- |
| `MODER_SESSION_ROOT` | 覆盖会话根目录，默认 `~/.moder/sessions`；自定义 `agentProfile` 时应提供绝对路径 |
| `MODER_WORKSPACE_ROOT` | 初始 workspace 根目录，默认 `.`；之后可通过 `workspace/configure` 更新 |
| `MODER_HOST_ARCH` | 覆盖 `doctor` / `initialize` 上报的宿主架构 |
| `MODER_SHELL` | 覆盖工具与 Hooks 使用的 shell |
| `MODER_BASH` | Windows 下指定 Git Bash 路径，优先级最高 |
| `MODER_MOON_BIN` | 覆盖构建脚本使用的 `moon` 路径 |
| `SOURCE_DATE_EPOCH` | 固定构建产物中的 `builtAt` / mtime |
| `MODER_CORE_BIN` | Host 开发约定，指向本机 Core 二进制 |

`scripts/live-provider-test.mjs` 是显式 opt-in 的 wire compatibility 检查。设置 `MODER_LIVE_PROVIDER_KIND`（`openai-responses`、`openai-compatible`、`anthropic` 或 `openai-image`）、`MODER_LIVE_BASE_URL`、`MODER_LIVE_MODEL` 和 `MODER_LIVE_API_KEY` 后才会联网；未设置完整配置时明确输出 `SKIP` 并以成功退出。请求失败只输出截断且脱敏的服务商提示，默认 CI 不运行外部请求。

## 从源码构建

需要 Node.js 24+、MoonBit 原生工具链与对应平台的 C 工具链。

```bash
moon check --target native --deny-warn
node scripts/build.mjs --json
node --test scripts/test/build.test.mjs scripts/test/verify-release.test.mjs scripts/test/live-provider-test.test.mjs
```

完整单测为 `moon test --target native --no-parallelize`；三平台 CI 均执行同一原生回归、真实沙箱测试、构建与发行契约检查。构建脚本会在本地生成 `dist/`、`manifest.json` 与平台归档，流程见[文档站点](https://fishlikewater.github.io/moder-core/#build)。

主要目录：`agent/`、`protocol/`、`model/`、`context/`、`tools/`、`permissions/`、`session/`、`mcp/`、`skills/`、`hooks/`、`platform/`；契约位于 `schema/` 与 `fixtures/mbp/`。

## 已知边界

- 当前发布目标固定为 native CLI；WASM、JavaScript 与 LLVM 后端不在构建和发布范围内。
- 官方构建矩阵覆盖 Windows x64、Linux x64 与 macOS arm64。
- MBP 契约快照按版本冻结；升级 Core 时需在宿主项目中重新锁定摘要。

## 许可证

本项目采用 [Apache License 2.0](LICENSE)。
