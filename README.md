# moder-core

[![Build](https://github.com/fishlikewater/moder-core/actions/workflows/build.yml/badge.svg?branch=main)](https://github.com/fishlikewater/moder-core/actions/workflows/build.yml)
[![Release](https://img.shields.io/github/v/release/fishlikewater/moder-core?display_name=tag&sort=semver)](https://github.com/fishlikewater/moder-core/releases)
[![Docs](https://img.shields.io/badge/docs-GitHub%20Pages-0f766e)](https://fishlikewater.github.io/moder-core/)
[![License](https://img.shields.io/badge/license-Apache--2.0-blue.svg)](LICENSE)

`moder-core` 是 Moder 的 Agent 内核，用 [MoonBit](https://www.moonbitlang.com/) 编写并编译为原生 CLI。Host 通过 MBP v1（stdio 上的逐行 NDJSON）与它通信，模型调用、工具循环、会话与权限边界都在 Core 进程内完成。

[文档站点](https://fishlikewater.github.io/moder-core/) · [Releases](https://github.com/fishlikewater/moder-core/releases) · [MBP Schema](schema/mbp-v1.schema.json) · [Golden Fixtures](fixtures/mbp/README.md) · [CHANGELOG](CHANGELOG.md) · [Issues](https://github.com/fishlikewater/moder-core/issues)

当前版本 `v0.1.8`（2026-12-28），Apache-2.0，官方归档覆盖 Windows x64、Linux x64 与 macOS arm64。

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
| Windows | x64 | [`moder-core-0.1.8-win32-x64.tar.gz`](https://github.com/fishlikewater/moder-core/releases/download/v0.1.8/moder-core-0.1.8-win32-x64.tar.gz) |
| Linux | x64 | [`moder-core-0.1.8-linux-x64.tar.gz`](https://github.com/fishlikewater/moder-core/releases/download/v0.1.8/moder-core-0.1.8-linux-x64.tar.gz) |
| macOS | arm64 | [`moder-core-0.1.8-darwin-arm64.tar.gz`](https://github.com/fishlikewater/moder-core/releases/download/v0.1.8/moder-core-0.1.8-darwin-arm64.tar.gz) |

**Windows（PowerShell）**

```powershell
New-Item -ItemType Directory -Force moder-core-win32-x64 | Out-Null
tar -xzf moder-core-0.1.8-win32-x64.tar.gz -C moder-core-win32-x64
.\moder-core-win32-x64\moder-core.exe version
.\moder-core-win32-x64\moder-core.exe doctor
```

**Linux**

```bash
mkdir -p moder-core-linux-x64
tar -xzf moder-core-0.1.8-linux-x64.tar.gz -C moder-core-linux-x64
./moder-core-linux-x64/moder-core version
./moder-core-linux-x64/moder-core doctor
```

**macOS**

```bash
mkdir -p moder-core-darwin-arm64
tar -xzf moder-core-0.1.8-darwin-arm64.tar.gz -C moder-core-darwin-arm64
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
Get-FileHash .\moder-core-0.1.8-win32-x64.tar.gz -Algorithm SHA256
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

## MBP v1 协议

MBP v1 使用 stdin/stdout 上的 UTF-8 NDJSON 帧，单帧上限 8 MiB，`initialize` 必须为首帧。Host 可发起常规请求，Core 可通过 `host/tool/*` 与 `host/interaction/request` 反向调用 Host，并支持 `request/cancel`。

当前源码契约覆盖 45 个方法与反向请求、17 个通知/取消、19 个错误码和 12 份 golden fixtures。完整说明见[文档站点](https://fishlikewater.github.io/moder-core/#protocol)、[JSON Schema](schema/mbp-v1.schema.json) 与 [fixtures/mbp/](fixtures/mbp/README.md)。

**协议演进规则**

- 请求、响应和取消帧的 `id` 接受整数或非空字符串；空字符串和非整数数字返回 `-32600`。Core 发起的 `host/*` 反向请求仍使用 `m-<n>`，便于与 Host 的响应关联。
- `initialize.capabilities` 与 `server/info.capabilities` 按“新增可选键、忽略未知键”演进；Host 不应因不认识的 capability 拒绝初始化。现有 `initialize` 响应字段保持不变。
- `event` 与通知的 Schema 对已知方法继续校验负载，同时允许未来新增方法通过；旧 Host 应按方法名忽略未知事件，而不是把整个会话判定为损坏。

**异步压缩与事件持久化**

`session/compact` 会在独立后台任务中调用模型，期间 Core 仍可持续处理其他请求并输出事件；该会话在压缩完成前会拒绝新的 `turn/start` 或并发 `session/compact`（`-32002`）。请求结果（成功或结构化错误）仍按原请求 `id` 返回。Host 可用 `request/cancel` 发送相同的请求 `id` 取消进行中的压缩。

`session/get` 在已有 `usage/updated` 时附带最近一次 `context` 预算快照。会话缓存避免重复全量解析，索引只在结构性变化或修复时刷新；图片物化按路径、mtime 与大小做有界内存缓存，不写入会话事件。

### 通用 Harness Runtime

- **上下文治理**：`context/pressure` 表示 Core 已接近模型窗口。已配置窗口时 Core 会先估算，再自动压缩一次；压缩后仍超限返回 `context_overflow`。没有 `contextWindow` 时只报告 `source=unknown`，不伪造精确剩余量。`usage/updated.context` 区分 `core-estimate`、Provider `usage` 校准和未知窗口，并记录 `imageCount`、`imageBytes`、估算图片 token、`cacheReadTokens`、`cacheWriteTokens` 与压缩前后 token。图片附件元数据不重复计入文本历史 token。
- **统一任务查询**：`job/list`、`job/status`、`job/cancel` 覆盖回合、压缩、后台和媒体任务。终态快照持久化到会话目录，Core 重启后仍可查询，`job/status` 不依赖实时通知是否已到达。`job/cancel`、`turn/interrupt` 和 `request/cancel` 接受的取消会保留 `cancelled` 与取消原因；首次终态（含错误与取消原因）不可被后续终态或 `queued`／`running` 更新覆盖。取消只有在终态持久化成功后才确认成功；写入失败会返回 `internal_error`，不会假称已取消。
- 如果 Core 退出时普通任务处于 `queued` 或 `running`，下次启动会将它恢复为 `failed`，并附带 `error=job_recovery_failed` 与 `recovery.code=core_restart`；活动媒体任务则恢复为 `expired`，附带 `code=media_error`、`category=expired`，保留 `providerHandle` 与 `recovery` 信息且不重新提交 Provider。Core 不会把无法恢复的外部进程或供应商请求伪装成仍在运行；同一个 `jobId` 只保留首次接受的终态，后续完成、失败或活动状态都不会覆盖它。
- **工具授权**：有效工具集合按会话 `toolPolicy`、当前 Skill 的 `allowed-tools` 和 denylist 计算，再经过 `ExecutionPolicy`。`yolo` 不绕过进程、网络、输出和时长限制。`parallelReadOnlyTools=true` 只对 yolo 模式下标记为只读的内置工具启用；写工具、MCP、Host 工具保持串行。
- **执行策略配置**：Host 可用 `workspace/configure.executionPolicy` 设置 `filesystem`、`network`、`process`、`environment`、`sandbox` 以及 `maxOutputBytes`、`maxDurationMs`、`maxProcesses`。Core 会校验整组策略并在响应中返回生效值；`sandbox=platform` 下前台 `shell` 与后台 shell 任务统一经过原生沙箱启动器，策略组合无法完整强制时在启动前返回 `sandbox_policy_unsupported`，适配器不可用时返回 `sandbox_unavailable`，绝不回退到普通进程。资源上限在沙箱边界真实生效，超时、取消和清理回收整棵进程树。
- **平台沙箱矩阵**：`capabilities.sandbox` 与 `capabilities.sandboxInfo` 来自真实适配器探测，包含 `available`、`kind` 和稳定的 `reason`。`sandbox=platform` 仅接受 `filesystem=workspace`、`network=deny|unrestricted`、`process=restricted`、`environment=inherited|stripped`。Linux 使用显式依赖 `bubblewrap`（可用 `MODER_BWRAP` 覆盖路径）和 user/pid/network namespace；缺少依赖或命名空间时返回 `linux_bwrap_missing`、`linux_bash_missing` 或 `linux_user_namespace_unavailable`。Linux 在 namespace 内通过 `ulimit -u` 把包含根 shell 在内的进程总数严格封顶为 `maxProcesses`，并由 `/proc` 进程树采样做二次监督；采样失败、记录溢出或无法可靠计数时按超限 fail-closed 终止，绝不把“无法判断”当作合规，独立后台监督循环负责按时触发超时。Windows 使用 AppContainer（`network=deny` 不授予网络能力）、按进程独立创建并回收的 AppContainer profile/SID、工作区 DACL 授权与清理、Job Object（`KILL_ON_JOB_CLOSE` 与 `ActiveProcessLimit`），无法探测时返回 `windows_appcontainer_*` 原因；并发沙箱不共享工作区授权。每个 Windows 沙箱启动前在 `%LOCALAPPDATA%\Moder\moder-core\sandbox-state` 写入 UTF-8 恢复日志，Core 异常终止后下次探测/启动会回收遗留 profile 与工作区及祖先目录 ACE；ACL 撤销或 profile 清理未全部确认成功时保留恢复日志供下次重试，并通过 `sandbox_cleanup_failed` 返回可读错误；环境清理构造失败时拒绝启动而不继承父环境。`environment=stripped` 的环境块按变量名不区分大小写排序，使子进程的 `LOCALAPPDATA`/`APPDATA` 指向 AppContainer profile 的 `AC` 目录、`TEMP`/`TMP` 指向 `AC\Temp`，`PSModulePath` 固定让内置 WindowsPowerShell 核心模块目录优先于共享 `Program Files` 模块目录，避免第三方模块树阻塞 PowerShell 5.1 的 cmdlet 自动加载。macOS 已评估 `sandbox-exec`，但当前无法完整强制进程数上限，保持 `available=false` 与 `macos_process_limit_not_enforced` 等明确原因。需要诊断时设置 `MODER_SANDBOX_FORCE_UNAVAILABLE=1` 可强制返回 `sandbox_disabled_by_environment`。未识别平台返回 `unsupported_platform`；`sandbox=none` 保持既有行为。当前策略只约束 shell 与后台 shell 执行路径，不覆盖 MCP stdio、hooks 或 Host 侧工具进程。
- **沙箱测试与 CI**：`platform/sandbox_test.mbt`（含 Windows 异常终止后的恢复、非 ASCII 工作区路径、清理失败保留日志与重试用例）使用真实子进程验证工作区外读写（包括 Windows junction 逃逸）、网络 deny/allow、环境清理及构造失败拒绝启动、Windows 剥离环境 profile 路径可写性与环境块排序/`PSModulePath` 核心模块优先顺序、输出/时长/严格进程数上限及正反对照、后代就绪后取消回收、进程计数失败 fail-closed、ACL/profile 清理和异常终止后的恢复；`tools/tools_test.mbt`、`protocol/background_test.mbt`、`subagent/background_test.mbt`、`agent/tool_policy_test.mbt`、`app_test.mbt` 验证前后台 shell 策略传递与媒体轮询阻塞时的后台超时监督。GitHub Actions 在 Linux 安装 `bubblewrap`（Ubuntu 需要时显式加载 bwrap AppArmor userns profile），通过 `moon test --outline` 门禁确认 Linux/macOS 专项测试实际注册，并在 Linux/Windows 上要求真实沙箱可用；macOS 运行 fail-closed 验证。发布校验会拒绝包含 `moder_sandbox_test_` 测试辅助符号的正式二进制。适配器不可用时任何隔离测试都不能伪造 `available=true`。
- **进度与待办**：工具统一发送 `tool/started`、`tool/progress` 和 `tool/completed`；`todo_write` 发送结构化 `todo/updated`，Host 不需要从自然语言推断执行状态。
- **Provider 请求合同**：`turn/start.requestOptions` 支持 `temperature`、`topP`、`maxOutputTokens`、`reasoningEffort`、`toolChoice`、`responseFormat`、`promptCache` 和 `parallelToolCalls`。Core 会先校验模型能力；不支持的显式能力返回稳定的 `provider_capability` 错误，不静默丢弃参数。Anthropic 会把 `toolChoice` 的 `auto`、`required` 和指定工具映射到原生格式；当前协议无法等价表达的 `reasoningEffort`、`responseFormat`、`promptCache` 和 `parallelToolCalls` 会在发请求前返回 `invalid_request`。
- **Provider telemetry**：`usage/updated.providerTelemetry` 记录脱敏的 `requestId`、请求耗时、首 token 延迟和重试次数。Core 不计算价格、余额或账单。
- **MCP 与生命周期**：`mcp/status` 附带协商到的 `tools`、`resources`、`prompts` 等 capability。握手后客户端只调用服务端实际声明的 `tools/list`、`resources/list`、`prompts/list`，因此 resources-only 或 prompts-only 服务器也能连接。协商成功后，Host 可用 `mcp/resources/list`、`mcp/resources/read`、`mcp/prompts/list` 和 `mcp/prompts/get` 调用对应 MCP 方法；同名资源或模板存在多个服务器时必须传入 `server`，未指定且存在歧义返回 `-32602`，未协商能力稳定返回 `-32008 unsupported_capability`，超时、取消和传输断开不会伪造成功。`mcp/resources/read` 与 `mcp/prompts/get` 只返回有界文本和元数据（单段文本最多 64 KiB、完整结果最多 256 KiB、最多 128 项），二进制 `blob`、Base64/data URI、图片或音频提示内容以及签名 URL 会返回明确错误，不会进入 MBP 帧或事件。Hooks 支持 `SessionStart/End`、`TurnStart/End`、工具、后台、子代理、压缩和 `ProviderError` 生命周期名。
- **检查点恢复**：`session/rewindFiles` 返回 `restored`、`failed` 和 `notRestored:["external_side_effects"]`。文件快照可以恢复，外部网络、进程和服务端副作用不会被误报为已回滚。

### 断点续读与中断恢复

`message/delta` 和 `tool/progress` 只实时发送，不写入 `events.jsonl`。`lastSeq` 是实时序号上界，`lastDurableSeq` 是最后一条可回放事件的序号（没有时为 0）。Core 分段预留实时序号，进程重启时跳过未用完的序号。**序号不连续或收到空页，不代表历史丢失。**

Host 用 `session/events` 的 `fromSeq`（含下界，默认 1）读取持久事件。处理完一页后保存 `nextSeq`，仅在 `hasMore=true` 时立即翻页。空页的 `nextSeq` 是 `lastDurableSeq + 1`，不要用实时通知推进持久游标。例如已持久化到 2，又收到两条实时通知，查询 `fromSeq=3` 会得到：

```json
{"events":[],"nextSeq":3,"lastSeq":4,"lastDurableSeq":2,"hasMore":false,"resyncRequired":false}
```

`resyncRequired=true` 表示 `fromSeq` 已超过 `lastSeq + 1`。此时重新 `session/load` 并核对本地历史。`replay.status=repaired` 不一定丢失历史：看 `replay.recovery.historyTruncated` 判断日志是否损坏或缺失。重试或编辑会改写历史，Host 应移除被替换的本地分支，不能靠序号连续性判断。`session/fork` 只复制指定上界以内的持久事件，保留原序号。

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

`turn/start.input.attachments` 继续传入工作区内的本地文件。`image/*` 文件会在请求发出前按 Provider 协议转换成图片输入：OpenAI Chat Completions 使用 `image_url`，OpenAI Responses 使用 `input_image`，Anthropic 使用 Base64 `image` block。session event 只保存路径、名称、MIME 和可选 `sizeBytes`，不会保存图片 Base64。

Core 当前仍执行每个 turn 最多 16 个附件、合计 8 MiB 的本地安全校验；这是传输层保护，不代表所有 Provider 的图片限制或计费规则。下游可以根据具体模型配置更严格地预检。

`usage/updated` 保留累计 `usage` 和当前回合 `turnUsage`，并可附带 `context`。`context.source=core-estimate` 表示 Core 根据系统提示词、工具定义、消息历史和图片预算估算；`provider-usage` 表示用本次 Provider 返回的 `input_tokens` 校准；`unknown` 表示模型没有配置 `contextWindow`。缓存命中只影响成本和延迟，不从逻辑上下文占用中扣除。Core 提供数据和状态，下游 UI 决定展示方式；Core 不向任意服务商假装探测精确上下文上限，也不负责视频生成。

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

完整单测为 `moon test --target native`；当前未纳入 CI 发布门禁，现有 goal 时序用例偶发失败。构建脚本会在本地生成 `dist/`、`manifest.json` 与平台归档，流程见[文档站点](https://fishlikewater.github.io/moder-core/#build)。

主要目录：`agent/`、`protocol/`、`model/`、`context/`、`tools/`、`permissions/`、`session/`、`mcp/`、`skills/`、`hooks/`、`platform/`；契约位于 `schema/` 与 `fixtures/mbp/`。

## 已知边界

- 当前发布目标固定为 native CLI；WASM、JavaScript 与 LLVM 后端不在构建和发布范围内。
- 官方构建矩阵覆盖 Windows x64、Linux x64 与 macOS arm64。
- MBP 契约快照按版本冻结；升级 Core 时需在宿主项目中重新锁定摘要。

## 许可证

本项目采用 [Apache License 2.0](LICENSE)。
