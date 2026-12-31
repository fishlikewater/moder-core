# Changelog

本项目遵循 [Semantic Versioning](https://semver.org/)；每个版本通过 `vX.Y.Z` tag 与 GitHub Release 发布。

## [Unreleased]

后续变更将在下一版本发布。

## [v0.1.11] - 2026-12-31

### Added

- 增加由 MBP Schema/catalog 生成的严格类型 TypeScript Host SDK，封装 stdio NDJSON、反向请求、事件订阅、断线恢复和副作用请求的 `outcome_unknown` 边界。
- 增加 `capabilities --json`、`schema --json` 和 `doctor --offline` 离线 CLI 诊断，以及只消费本地 fixtures 的开发者 Playground。
- 发布 manifest 追加 catalog、SDK 类型和开发者参考摘要；三平台 CI 在构建与发布校验前执行 SDK typecheck/test 和兼容矩阵。

## [v0.1.10] - 2026-12-30

运行时可靠性与执行合同专项（R01–R10），保持 `mbp/1` 与 v0.1.9 会话可读性。

### Added

- 请求选项与流式终止合同：Chat、Responses、Anthropic 八个显式 `requestOptions` 均有出站映射或发包前拒绝；区分长度截断、过滤、拒绝、上下文超限、incomplete、错误与提前断流，不执行残缺工具调用，保留可展示部分正文但不回填为完成消息。
- 超时、取消与用量结算：`requestOptions.timeouts` 支持连接、首内容、流空闲、总时限（总时限跨重试与退避）；取消覆盖退避和手动/自动压缩；成功、失败、取消、超步数只结算一次已确认用量，`usageComplete=false` 明确标记未知量。
- 增量压缩与预算：摘要只合并上次水位后的新增历史，保护当前请求、附件和工具配对；Goal 支持 `goal/complete`、`goal/update`、Session/Goal 分层覆盖、`effectiveLimits`/`limitSources`/`budget` 查询与运行中调额，暂停原因与消费跨重启保留。
- 可靠检查点与恢复：内置写入/编辑先持久化原始字节再原子替换；`session/rewindFiles` 支持 `dryRun` 预检、逐路径冲突与部分失败报告，写后外部修改不会静默覆盖。回合首次终态先落盘，事件/Job/元数据故障与重启后查询一致。
- 幂等与历史版本：`turn/start|edit|retry` 支持 `idempotencyKey` 去重与响应丢失/重启重放；`sessionInfo.historyRevision`、旧游标 `resyncRequired` 与 fork/重建隔离。
- 普通与平台沙箱前后台 shell 统一时长和输出上限合同；`workspace/configure` 返回 `executionEnforcement`，普通模式明确不宣称 OS 隔离或硬进程配额并拒绝无法兑现的强策略，平台沙箱不降级。`runtimeInfo` 增加 `requestTimeouts`、`shellLimits`、`runBudget`、`goalUpdate`、`goalComplete` 能力声明。

### Changed

- Schema 与 fixtures 显式记录可选扩展字段及真实输出帧校验；`fixtures/mbp/server.json` 保留旧版能力形状，验证新 Host 对旧 Core 能力字段的兼容读取。
- README 与文档站点补充超时、用量完整性、Goal 调整、幂等恢复、终态持久化、Shell 限额和真实强制执行边界说明。

## [v0.1.9] - 2026-12-29

前台和后台 shell 可按执行策略启用操作系统沙箱。Host 应以运行时探测和 `sandboxInfo.processLimitMode` 为准，不应仅根据平台或版本推断隔离能力。

### Added

- macOS 使用 Seatbelt 强制工作区文件与网络边界，保留系统运行时只读例外（`dyld` 需要读取 `/` 本身，根目录一级名称可能可见，不递归授权）。通过 `libproc` 监督可追踪进程；`sandboxInfo.processLimitMode` 区分硬限制和监督限制。监督不能阻止瞬时超限或保证发现已重归属的后代。三平台 CI 均要求真实沙箱测试通过。
- 新增真实跨平台沙箱执行后端：前台 `shell` 与后台 shell 任务统一经过原生启动器，`workspace/configure.executionPolicy` 的 `sandbox=platform` 生效。
- Windows 使用独立 AppContainer profile/SID、工作区 DACL 授权与回收、祖先进程遍历权限、`KILL_ON_JOB_CLOSE` 与 `ActiveProcessLimit` Job Object；支持 `network=deny|unrestricted` 和 `environment=inherited|stripped`。启动前写入 UTF-8 恢复日志，异常终止后下次探测/启动回收遗留 profile 与 ACL；ACL 撤销或 profile 清理失败时保留恢复日志供重试，并通过 `sandbox_cleanup_failed` 返回可读错误；环境清理构造失败时 fail-closed 拒绝启动。`environment=stripped` 使用按变量名不区分大小写排序的环境块，使子进程的 `LOCALAPPDATA`/`APPDATA` 指向 AppContainer profile 的 `AC` 目录、`TEMP`/`TMP` 指向 `AC\Temp`，并将内置 WindowsPowerShell 核心模块目录排在共享 `Program Files` 模块目录之前，避免第三方模块树阻塞 PowerShell 5.1 的 cmdlet 自动加载。
- Linux 使用 `bubblewrap`（可经 `MODER_BWRAP` 指定）与 user/PID/network namespace，工作区绑定为 `/workspace`，只读绑定系统目录；结合按 UID 计数的 `ulimit -u` 和 `/proc` 进程树采样监督。采样失败或无法可靠计数时按超限 fail-closed 终止；该限制不等同于独立沙箱的内核进程配额。输出上限、超时与后台截止时间监督独立于媒体轮询。
- 新增真实隔离测试：工作区外读写与 Windows junction 逃逸、并发沙箱工作区隔离、网络拒绝/允许、环境清理及构造失败拒绝启动、Windows 剥离环境 profile 路径可写性与环境块排序/`PSModulePath` 核心模块优先顺序、资源上限及正反对照、后代就绪后的回收、Linux 严格进程上限与计数失败 fail-closed、中文工作区恢复日志、Windows 清理失败保留日志与重试、媒体轮询阻塞时的后台超时，以及前台/后台工具与协议集成和 CI 测试注册门禁。

### Changed

- `capabilities.sandbox` / `sandboxInfo` 使用真实平台探测；macOS 探测或初始化失败时保持 fail-closed，不降级为普通进程。
- `sandbox=platform` 不可用、策略组合不受支持或启动失败时分别返回明确的 `sandbox_unavailable`、`sandbox_policy_unsupported` 和 `sandbox_start_failed` 错误，不降级为普通进程。
- 当前原生沙箱边界仅覆盖 shell 与后台 shell 执行路径，不覆盖 MCP stdio、hooks 或 Host 侧工具进程；`sandbox=none` 保持既有行为。

### Fixed

- 前台任务在启动前取消时不再打开输出文件或执行命令。POSIX 系统替换、禁用或关闭 MCP stdio 服务时，在释放句柄前有界等待子进程退出，避免旧 PID 残留。

## [v0.1.8] - 2026-12-28

补齐统一媒体 Provider Adapter 架构与 Harness Runtime 生命周期边界：媒体能力声明、受控扩展参数、异步任务状态机、MCP resources/prompts、上下文预算统计和发布资产校验。平台级 OS 沙箱仍未实现，本版本继续明确返回 `sandbox_unavailable`。

### Added

- 新增统一媒体请求 `media/generate`：支持 `kind`、`operation`、`inputs`、`constraints`、`idempotencyKey` 和受控 `providerOptions`；兼容旧图片字段，未知或冲突字段返回 `-32602`，不静默丢弃。
- 新增 `mediaModels` 能力声明与 `media/capabilities` 查询：Host 可查看协议家族、媒体种类、操作、取消语义、artifact 类型、已声明约束和过滤后的 `optionsSchema`；无可用 Adapter 的能力返回 `-32008 unsupported_capability`。
- 新增媒体 Adapter Registry 与统一状态机：支持 `queued`、`submitted`、`running`、`cancel_requested`、`completed`、`failed`、`cancelled`、`expired`，异步任务持久化 `providerHandle`，按 `pollAfterMs` 自动轮询，重启时不重复提交 Provider。
- 新增 MCP resources 与 prompts 协议方法 `mcp/resources/list|read`、`mcp/prompts/list|get`；按握手协商能力调用，只返回有界文本和元数据。
- 上下文预算新增图片数量与大小、估算图片 token、缓存读写 token、压缩前后估算等字段；`usage/updated.context` 继续区分 Core 估算、Provider 校准和未知窗口。
- 新增发布校验脚本 `scripts/verify-release.mjs` 与显式 opt-in 的 `scripts/live-provider-test.mjs`；构建输出包含 `SHA256SUMS` 与 schema/fixtures 契约摘要。

### Changed

- 统一媒体任务支持幂等重放、完成/取消竞态保护、会话 generation 隔离、失败/取消/重启终态快照、artifact 安全物化与清理；`job/list`、`job/status` 可查询持久化任务状态。
- 现有 OpenAI-compatible 图片生成迁移到 Adapter Registry，`image_generate` 与其共享能力校验与参数边界；图片编辑、图片变体和视频生成在无真实 Adapter 时明确拒绝。
- MCP 客户端按服务端声明的能力读取 tools/resources/prompts；失败、取消或超时不会伪造成功，二进制 blob、Base64、data URI 和签名 URL 不会进入 MBP 帧。
- 任务终态与取消原因跨重启保留；普通任务重启恢复为失败并标记 `recovery.code=core_restart`，活动媒体任务转为 `expired` 且保留 `providerHandle`。
- GitHub Actions 构建在打包前后验证发行契约，发布后重新下载 Release 资产复核三平台归档与 `SHA256SUMS`；文档站与 README 同步到统一媒体适配架构。

### Security

- Provider、MCP 与媒体错误统一脱敏并截断，API Key、Authorization、签名 URL、Base64/data URI、原始第三方响应和敏感配置不进入 MBP 响应、事件、hooks 或持久化日志。
- `providerOptions` 只在 Adapter 执行边界使用，工具事件、审批帧和事件日志仅暴露脱敏后的公共输入。
- 平台级 OS 沙箱保持 fail-closed：三平台 `capabilities.sandbox.available=false`，请求 `sandbox=platform` 返回 `sandbox_unavailable`；不把资源上限或普通进程启动声称为隔离。

### Fixed

- 修复媒体取消与异步轮询的交错竞态，迟到取消 ACK 不会覆盖已完成状态；取消确认前先持久化终态，写入失败返回 `internal_error` 而非假成功。
- 修复 stdio 请求分发期间的输出锁/通知队列交错，确保响应写出后仍能刷新排队事件。
- 修复 MCP 资源/提示方法与上下文统计的跨层边界，保持 `mbp/1` 向后兼容与 golden fixtures 校验。

## [v0.1.7] - 2026-12-26

补齐通用 Harness Runtime 能力：上下文压力与自动压缩、任务查询、工具授权与执行策略、Provider 请求参数和 telemetry、MCP/Hooks 生命周期，以及文件检查点恢复边界。

### Added

- 新增 `context/pressure` 与上下文预算控制：已知模型窗口接近上限时自动压缩一次，压缩后仍超限返回 `context_overflow`；未知窗口明确返回 `source=unknown`。
- 新增 `job/list`、`job/status`、`job/cancel`，统一查询回合、压缩、后台和媒体任务，并保留终态快照。
- 新增 `workspace/configure.executionPolicy`，覆盖 filesystem、network、process、environment、sandbox 和输出、时长、进程数上限；无原生 OS 沙箱时明确返回 `sandbox_unavailable`。
- 新增统一工具进度事件、结构化 `todo/updated`、MCP capability 协商、Hooks 生命周期和 `session/rewindFiles` 恢复结果。
- `turn/start.requestOptions` 支持受校验的生成参数、tool choice、结构化输出、prompt cache、reasoning effort 和并行工具调用；模型能力不支持时返回稳定错误。
- `usage/updated.providerTelemetry` 提供脱敏的 request ID、请求耗时、首 token 延迟和重试次数，不计算价格或余额。

### Changed

- 统一工具集合按会话策略、Skill `allowed-tools`、denylist 和 `ExecutionPolicy` 计算；`yolo` 仍受资源和安全边界约束，只有只读内置工具可以按配置并行。
- 会话、压缩、后台、MCP 和工作区路径流程补充生命周期状态与结构化响应，继续兼容 `mbp/1`。

### Security

- 执行策略在 Core 层校验并返回生效值；平台级 sandbox 由适配层提供，Core 不伪造隔离能力。
- Provider telemetry、工具事件和任务状态不包含 API Key 或原始第三方响应。

## [v0.1.6] - 2026-12-25

新增正式 MBP 图片生成协议与 `image_generate` 内置工具：生图任务通过异步媒体协议管理，图片安全落盘为会话 artifacts，协议只返回元数据；同时保持 `mbp/1` 既有聊天、压缩和错误处理行为兼容。

### Added

- 新增正式 MBP 方法 `media/generate`、`media/status`、`media/cancel`，以及持久化通知/事件 `media/started`、`media/completed`；任务按 `queued -> running -> completed|failed|cancelled` 状态流转，支持 `request/cancel`、会话删除与关闭时取消。
- `config/providers/set` 的 `openai-compatible` 与 `openai-responses` Provider 新增可选 `imageModels` 配置（非空、同一 Provider 内 ID 唯一），`server/info` 与 `initialize` 的 capabilities 新增可选 `media`；省略 `model` 时按会话 Provider 的 `imageModels` 确定性解析生图目标。
- 新增独立 `media` 包，调用 OpenAI 兼容的 `POST {baseUrl}/images/generations`，支持 `b64_json` 与受限 HTTP(S) URL 下载，校验 PNG/JPEG/WebP 魔数、数量、单图大小、任务总大小与响应体积；超时、解析、网络、额度不足与取消不自动重试，仅明确限流或服务端错误有限重试。
- 注册 `image_generate` 内置工具并归入 `network` 权限类别：`plan` 拒绝，`build`/`edit`/`guarded` 走审批，`yolo` 允许；复用 media 适配器、pre/post hooks、`tool/started`、`tool/completed` 与 turn 取消语义，`ToolResult` 与事件只返回 artifacts 元数据。
- MBP Schema 与 golden fixtures 同步到 34 个方法与反向请求、17 个通知/取消、19 个稳定错误码（新增 `-32013 media_job_not_found`）、12 份 fixtures；新增 `fixtures/mbp/media.json`。

### Security

- 图片字节、Base64/data URL、完整第三方响应、Provider API Key、配置 headers 与带签名的下载链接不会进入 MBP 帧、会话事件、工具输出、hooks 上下文或日志，只持久化 `artifactPath`、`mimeType` 与 `sizeBytes`。
- 生成文件仅写入 `session_directory/artifacts/images/`，写入采用临时文件加原子改名并校验文件魔数；失败或取消时回滚本次已写入的文件。

## [v0.1.5] - 2026-12-25

新增多模态图片输入与上下文窗口预算，并优化异步压缩、会话存储、工具消息配对与协议演进兼容性。

### Added

- 支持将 `turn/start.input.attachments` 中的本地 `image/*` 附件按 Provider 协议转换为图片输入：OpenAI Chat Completions 使用 `image_url`，OpenAI Responses 使用 `input_image`，Anthropic 使用 Base64 `image` block；事件仅保存路径、名称、MIME 与可选 `sizeBytes`，不落盘 Base64。
### Changed

- `session/compact` 改为在协议锁之外异步执行，压缩期间可响应 `server/ping` 等其他请求，并支持通过 `request/cancel` 按请求 ID 或会话取消；同一会话在压缩完成前拒绝并发回合与压缩。
- `message/delta` 与 `tool/progress` 作为实时事件只发送不落盘，`session/events` 回放仅包含持久事件且允许 `seq` 因实时事件产生空洞；会话事件加载复用内存缓存，减少重复解析与 `index.json` 重写。
- `session/get` 返回最近一次 `usage/updated` 携带的 `context` 预算快照；回合内通过 `ContextMeter` 增量维护上下文与 token 估算，不再在每个工具步骤重新构建并序列化全部历史。
- 工具调用中断或执行异常时补发配对的 `tool/completed`；压缩与回放会保留回合边界、为缺失的工具结果补齐占位消息并忽略截断后的孤立工具结果，避免 Provider 拒绝不完整消息序列。
- `session/fork` 与回合截断在重写事件日志时保留原始 `seq`，避免稀疏序列下的摘要 `droppedBeforeSeq` 失效。
- 图片 Base64 物化增加按路径、mtime、类型与大小校验的有界内存缓存，历史图片无需在每步工具循环中重复读取编码。

### Fixed

- MBP 请求 `id` 接受所有 JSON 整数与非空字符串，与运行时校验及 Schema 保持一致；初始化忽略未知 capability，Schema 允许未来新增事件与通知方法通过而不再被旧版本整体拒绝。
- Windows 下 `.cmd` / `.bat` stdio MCP 启动改为单行转义传递并禁止配置环境变量覆盖保留的内部启动变量，避免批处理元字符与环境注入。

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
[v0.1.5]: https://github.com/fishlikewater/moder-core/releases/tag/v0.1.5
[v0.1.6]: https://github.com/fishlikewater/moder-core/releases/tag/v0.1.6
[v0.1.7]: https://github.com/fishlikewater/moder-core/releases/tag/v0.1.7
[v0.1.8]: https://github.com/fishlikewater/moder-core/releases/tag/v0.1.8
[v0.1.9]: https://github.com/fishlikewater/moder-core/releases/tag/v0.1.9
