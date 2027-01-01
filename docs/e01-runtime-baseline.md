# E01 运行评测基线与脱敏追踪

E01 是仓库内按需执行的离线评测：用真实 native Moder Core、临时工作区和只绑定
`127.0.0.1:0` 的脚本化 Provider 跑固定场景，输出可重复的 `report.json` 和白名单
`trace.jsonl`。它不是生产遥测，不增加 RPC、不改变 `mbp/1`、权限、会话存储或正常
运行行为，也不绑定发布版本。

## 复跑

Node 要求 `>=24`。评测脚本加载 `sdk/typescript/dist/src/client.js`，因此先构建本次
Core 平台包和 SDK：

```powershell
node scripts/build.mjs --json
npm --prefix sdk/typescript ci
npm --prefix sdk/typescript run build
```

运行回归与默认三次基线：

```powershell
node --test scripts/test/runtime-trace.test.mjs scripts/test/runtime-baseline.test.mjs
node scripts/eval/runtime-baseline.mjs --repeats 3 --out-dir _build/e01-baseline
```

Linux 强制验证每次试次都有有效峰值 RSS：

```bash
node scripts/eval/runtime-baseline.mjs --repeats 3 --require-peak-rss --out-dir _build/e01-baseline
```

默认二进制是 `dist/<platform>-<arch>/moder-core[.exe]`，也可用
`MODER_CORE_BINARY` 指向本地文件；不会回退到 `PATH` 查找。`--repeats` 为 1–10，
默认 3。`--require-manifest` 要求同目录存在有效 `manifest.json`。有清单时核对
`name="moder-core"`、`schemaVersion=1`、二进制文件名、SemVer `version`、
`mbpVersion="mbp/1"`、平台、二进制 SHA-256 和提交；设置 `GITHUB_SHA` 时还要求清单
提交是其前缀。本地上游构建无清单时保留二进制 SHA-256，记录 `present:false`、
`commit/version/platform/mbpVersion:null` 和 `reason:"manifest_missing"`。

每次执行在 `--out-dir` 下创建独立的 `e01-<时间>-<pid>-<随机>` 目录，UTF-8 写入
`report.json` 与 `trace.jsonl`。CLI 正常路径的 stdout 只有白名单摘要（`ok`、模式版本、
重复数、场景/试次/通过数、`runId`）；失败以 `E01_ERROR <固定错误码>` 写 stderr 并
非零退出，不透传 SDK、Core 或上游错误文本。运行目录属于 `_build/`，不提交到仓库。

## 隔离与场景

每个试次串行运行，独立启动 Core 进程和临时工作区、会话目录、`HOME`/`USERPROFILE`
及 XDG 目录，先 `server/shutdown` 等进程退出再清理。Core 环境清空常见代理和模型
凭证变量，仅放行本地环回；Provider 关闭自动标题、Shell、网络和 MCP，审批只操作
临时夹具。所有提示、推理、工具内容、Goal、后台摘要、上游错误和凭证均为合成数据，
带有用于泄漏扫描的合成标记。

固定五类场景（`scenarioSetVersion=1`）：

| 场景 | 固定行为与判定 | 业务成功 | 符合预期 |
|---|---|---:|---:|
| `retry-success` | 首次可重试 500，随后同轮重试成功；核对文本、已知用量、缓存读取/写入和 1 次重试 | 是 | 是 |
| `goal-approval-subagent` | `maxModelRequests=3`；三次审批依次允许写、拒绝写、允许 `task`；核对真实文件写入/拒绝、父子会话与回合、`active→paused→completed` | 是 | 是 |
| `manual-compaction` | 先完成带合成历史的回合，再手动 `session/compact`；核对 `summarySeq`、实时 `summary` 回放和压缩请求不属于 Turn | 是 | 是 |
| `cancel-provider` | Provider 收请求后挂起，`turn/interrupt` 后只有一个 `cancelled` 终态和 `aborted` 尝试 | 否 | 是 |
| `fatal-provider` | 429 `insufficient_quota` 产生唯一 `error/provider_error` 终态，不重试 | 否 | 是 |

取消和故障是预期的负向结果：`businessSuccess=false` 但 `expectationMatched=true`，
不算业务成功。报告分别用全部试次作分母计算 `businessSuccessRate` 与
`expectationMatchRate`；`ok` 只表示试次轨迹有效、符合场景预期并满足强制 RSS
要求，不把预期故障误判为基线下滑。任一必需场景不匹配、轨迹无效或强制 RSS 缺测
都会写入 `failures`、令 `report.ok=false` 并使 CLI 非零退出。

## 报告与指标口径

`report.json` 含 `schemaVersion`、`traceSchemaVersion`、`scenarioSetVersion`、
`generatedAt`、Node 平台/架构/版本、二进制 SHA-256、`serverInfo`、清单身份、配置、
逐试次结果、按场景汇总和 `failures`。`serverInfo` 只保留 `name/version/platform/arch`
并校验名称、宿主平台和闭合架构枚举（`x64`/`arm64`/`ia32`），版本须与清单一致。
主机架构以 `runtime.platform/arch` 和清单 `platform` 为准；`serverInfo.arch` 保留 Core
实报值，不强制等于运行器架构，也不改写为运行器架构。握手不返回提交，不由工作树
SHA 推断二进制提交。

计数按场景对全部试次求和；Token 只累加有效用量样本，时长和 RSS 给出
`unit/samples/median/min/max`，无样本时为 `null` 与 `samples:0`：

- 请求与重试：`requests` 是环回端实际收到的 HTTP 请求；`modelRequests` 与
  `compactionRequests` 按固定场景逻辑划分。同一逻辑轮次第 2 次起算重试，正常下一次
  模型请求是新轮次，不算重试；`invalidRetries` 是序号大于 1 且结果为
  `retryable_failure`/`fatal_failure` 的失败尝试。
- 用量：只按会话与序号去重 `turnUsage` 增量，不累加累计 `usage`；手动压缩的增量
  也计入。`cacheReadTokens`/`cacheWriteTokens` 为实际报告值，不推算节省量。
  `usageComplete=false` 且四项全零视为未上报，不计作零用量样本；只有全部用量事件
  均未上报时才是 `tokens:null`、`usageComplete:null`、`missing:["usage_not_reported"]`。
  未上报事件与已知用量混合时，无论先后都保留已知 Token、标记 `usage_incomplete`
  并令追踪无效；有非零已知值但 `usageComplete=false` 时同样保留已知值并标为不完整。
- 时延：同一 Host 单调时钟，单位 `ms`。`firstTextMs` 从 Host 发 `turn/start` 到首次
  非空 text 增量（忽略 reasoning），由 Core 内部启动且无 Host 起点的子任务回合不
  伪造首文本样本；`cancelMs` 从发 `turn/interrupt` 到匹配的 `cancelled` 终态；
  `approvalWaitMs` 从审批请求到解决；`toolDurationMs` 是工具开始到完成。Provider
  自报 `providerTelemetry` 只保留条目/重试次数/首字样本数计数。
- 压缩与工具：`compactions` 是已提交 `summary` 的不同摘要序号，`confirmedCompactions`
  需与 `session/compact` 返回的 `summarySeq` 及回放 `summary` 对应；`toolCalls` 按
  匿名工具别名去重，`toolsCompleted` 为已完成数。
- 峰值 RSS：Linux 用 `/usr/bin/time -f %M -o <临时文件>` 包装真实 Core，Core 经
  `server/shutdown` 优雅退出后再读取正整数，单位 KiB；`peakRssSource="gnu-time"`。
  Windows/macOS 首版不采集，记录 `null`/`unsupported_platform`；Linux 缺 GNU time
  记录 `null`/`unavailable`，`--require-peak-rss` 下该试次失败为 `peak_rss_required`。
  基线先计算每个试次的最终失败原因，再以该结果确定试次 `ok`；场景与全局
  `passedTrials`、`allOk`、报告 `ok` 与 CLI 输出共用这一口径，`businessSuccess` 与
  `expectationMatched` 指标独立保留。未强制 RSS 时缺测只记为缺测，不判试次失败。
  不用 Node 或子进程树内存替代。首版不设无基线支撑的时延或 RSS 性能门槛。

## 脱敏轨迹合同

`trace.jsonl` 每行一条 UTF-8 JSON 记录，带 `scenario` 和 `trial`。模块在内存中解析
所需字段后只重建白名单记录，不落盘原始帧，不写对话/目标/参数/结果/推理/路径/
凭证/上游错误正文；原始 ID 只映射为运行内匿名别名（`session-N`、`turn-N`、
`tool-N`、`approval-N`、`round-N`、`subagent-N` 等）。

记录类型包括：

- `trial`：试次起点；
- `turn`：匿名会话/回合的 `started`/`completed`、是否 Host 发起、终态和闭合错误类；
- `provider`：匿名轮次、尝试序号、`model`/`compaction`、`success`/
  `retryable_failure`/`fatal_failure`/`aborted`；
- `message`：首文本/完成标记；
- `tool`：工具匿名别名、固定类别、`started`/`completed`、结果和闭合错误类；
- `approval`：匿名审批、关联工具、`requested`/`resolved`、决策和等待时长；
- `goal`、`subagent`、`job`：状态变化及父子会话/回合关联；
- `compaction`：`committed` 与 `confirmed` 的摘要序号；
- `usage`：去重后的用量增量与完整性。

`background/updated` 的 `parentTurnId` 必须指向已实际启动的父回合；仅预留了 turn
别名但尚未收到 `turn/started` 不算绑定。未绑定时分别记录
`subagent_parent_unbound`/`job_parent_unbound`，不分配子别名、不提交后台状态或记录，
待父回合启动后同状态合法事件仍可正常提交并建立关联。

未知外围事件只计入 `ignoredEvents`；已知事件缺字段、重复/错配关联、非法枚举或类型，
以及为空、超 4096 字符或含 NUL 的原始标识符写入 `issues` 并使试次 `ok=false`；
校验失败的事件不分配匿名别名、不消耗去重序号，也不提交部分状态或记录。
`message/completed` 只在 `message` 符合 MBP schema 的 `messageId`、`role` 和 `parts`
结构时记录完成标记；缺失或畸形消息只记 `invalid_event`，不写完成记录或消息正文。
每试次最多 512 条且 256 KiB，超限不裁剪后报成功，而是标记 `truncated:true`、
`issues:["trace_truncated"]`，汇总为失败。落盘前用合成标记扫描完整报告与轨迹，命中
则中止且不写报告。成功、预期故障、取消、强制 RSS 失败和 Core 无法启动的测试都验证
输出无合成敏感内容。

`summarizeTrials` 在累加前校验所有消费的计数为非负安全整数，并校验
`usageComplete` 为布尔或 `null`、且与 `tokens: null` 一一对应；畸形试次结果抛出
`TypeError`，不把字符串计数静默归零，也不把缺测误计为完整用量或报 `allOk=true`。
所有在汇总中消费的数组（`missing`、`issues` 与四类时延）还必须是稠密数组，每个槽位
都必须存在且类型和取值合法；稀疏空槽不能借 `Array.prototype.every` 被静默跳过，畸形
试次同样抛出 `TypeError`。`missing` 与 `issues` 的值还必须分别属于追踪器定义的闭合
原因码和缺陷码集合；场景驱动器的超时、执行失败、测量、清理与关闭失败码与追踪器共用
同一闭合定义，必须原样保留为对应缺陷码，不能折叠成 `invalid_issue_code`。格式合法但
未定义的值同样抛出 `TypeError`，不能带入任意标记或计数。

## CI 与解释边界

三平台 Build 在打包和 SDK 验证后先运行 E01 脱敏、计量、失败边界与真实二进制契约回归，
再独立执行本入口，不改动发布、权限或打包步骤：Windows/macOS 运行
`--repeats 3 --require-manifest`，Linux 额外 `--require-peak-rss`；CI 自动用
`GITHUB_SHA` 核对清单提交。成功运行后各自上传独立
`e01-runtime-baseline-<os>` artifact，只含 `_build/e01-baseline/**/report.json` 和
`trace.jsonl`，不上传原始日志、上游响应或临时会话。缺少 Core、清单不符、必需场景
失败或 Linux RSS 缺测都会使作业失败，不静默跳过回归。

环回脚本化 Provider 只用于验证 Core 的可复现行为、计量和失败定位，不代表真实模型
吞吐、首字速度或供应商缓存节省；跨环境比较应使用相同场景、架构与采样口径，并保留
样本数、缺测原因和构建身份。
