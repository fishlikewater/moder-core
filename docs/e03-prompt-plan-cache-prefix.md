# E03 PromptPlan 与缓存前缀工程

E03 在不新增 RPC 或事件、不改变 `mbp/1` 与版本号 `0.1.11` 的前提下，让系统提示词、
工具定义和缓存策略形成稳定可解释的请求前缀，并通过既有 `usage/updated` 与
`session/get` 的可选 `promptPlan` 字段报告诊断信息。

新增字段均为可选；旧帧、旧 fixtures、旧 Host 和不携带 `promptPlan` 的旧会话仍可
解析。既有发布流程、权限边界、会话文件格式和事件类型没有变化。

## PromptPlan 分层

`PromptPlan` 的 canonical 层序固定为：

1. Core 或自定义 Agent 的有效核心提示词，以及回合级 `systemPrompt` override。
2. 通用安全与信任边界不变式。
3. 工作区 `AGENTS.md` 等 instructions。
4. Skills catalog。
5. 末尾的动态 `host_context`，包括 Host instructions、hook 补充文本等。

同层保持插入顺序，重复 `blockId` 首次优先，空内容忽略。`render()` 与按层分区
渲染后以双换行连接的结果逐字节一致。默认 Agent、自定义 Agent 与 `systemPrompt`
override 都不移除不变式；动态 Host 内容只影响最后一个分区。

## 快照与摘要

`usage/updated.promptPlan` 与 `session/get.promptPlan` 使用同一份快照：

| 字段 | 含义 |
| --- | --- |
| `version` | 当前为 `1`。 |
| `partitions` | 固定六项且位置由公开 Schema、TypeScript 类型与运行时共同约束：`core`、`invariants`、`workspace`、`skills`、`tools` 为 `stable`，`host_context` 为 `dynamic`；每项含对应内容的 SHA-256 hex `digest`。 |
| `stablePrefixDigest` | 对前五个稳定分区的 `[{id,digest}]` 按既有 `turn_receipt.mbt::canonical_turn_json` 规范化后计算 SHA-256 hex。 |
| `dynamicDigest` | 与 `host_context` 分区摘要相同。 |
| `cache` | 本次请求的分协议缓存策略：`providerKind`、`optionSupported`、`requested`、`wire`、`key`。 |
| `changeReasons` | 与同一会话最近一条有效旧快照比较后的变化原因，固定按 `core`、`invariants`、`workspace`、`skills`、`tools`、`host_context`、`cache` 排序。首次为 `["baseline"]`，无变化为 `[]`。 |

`tools` 分区摘要使用规范化工具定义 JSON，不只按名称哈希；描述或 schema 变化会改变
摘要。旧快照缺失、字段畸形、分区重复或顺序错误、根摘要与分区不一致时，不参与比较，
新快照回退为 `["baseline"]`。`session/get` 倒序读取 `usage/updated.data.promptPlan`，
不会被 `summary` 事件覆盖；只有事件不含 `promptPlan` 键时才继续查找更早快照。最新键
存在但值为 `null`、数组、标量或畸形对象时，视为最新快照无效，不回退到更早的有效值。
从未产生快照的旧会话省略该字段。

摘要只表示本次实际装配内容的指纹与相对变化，不是缓存命中保证。`canonical_turn_json`
沿用项目既有实现的键排序语义，不引入第二套规范化规则。

## 工具稳定排序

工具快照仍按 builtin、MCP、Host 的首次出现去重并保留来源优先级；去重后按工具名排序，
同名项保持相对顺序。Host/MCP 仅反转发现顺序时，wire `tools` 顺序与 `tools` 分区摘要
不变；描述或 input schema 变化时摘要改变。allowlist/denylist、`find_selected_tool`
与工具权限语义不变。规范化排序只消除发现顺序差异，不改变工具内容或来源。

## 分协议缓存策略

OpenAI Chat Completions 与 OpenAI Responses 共用同一规则：只有请求显式指定
`requestOptions.promptCache="auto"` 且模型声明 `promptCache` 能力时，实际请求 body
发送 `prompt_cache_key:"moder"`。`disabled` 或省略不发送缓存键。

Anthropic 在当前协议版本不实现 `cache_control`；任何显式 `promptCache`（`auto` 或
`disabled`）仍在发包前以 `providerCode="unsupported_promptCache"` 拒绝。此时上游请求数
为零，但回合仍通过既有 `usage/updated.promptPlan` 留下与拒绝选项一致的诊断：
`providerKind="anthropic"`、`optionSupported=false`、`requested` 保留实际选项、
`wire="none"`、`key=""`。该诊断回合不增加 token 用量，`usage/updated` 只承载同一
请求前缀快照；非法 `promptCache` 值或非缓存失败不会写入伪造的缓存诊断。该显式缓存
拒绝先于模型能力（包括 `tools`）校验：即使模型只声明 `text` 且默认工具列表非空，
也返回 `unsupported_promptCache` 而不是 `tools_not_supported`，且不发包。

`cache` 描述的是策略与实际 wire，不是命中结果。`cacheReadTokens` 与
`cacheWriteTokens` 继续原样来自 Provider usage，并出现在 `usage/updated.context`、
`usage/updated.usage` 与 `session/get.usage`；缓存命中不扣减逻辑上下文占用。
`promptPlan` 不包含命中率、节省 token 或性能收益字段。

## 回合与兼容

回合开始时读取同一会话最近一条有效 `promptPlan`，用当前实际装配的提示词、规范化工具
与有效请求缓存选项生成新快照，并在该回合的 `usage/updated` 中写入一次。随后
`session/get.promptPlan` 返回这份最新快照。回合成功、Provider 失败、取消和
`max_steps` 路径沿用既有终态语义；零用量的预发包缓存拒绝也会留下快照，不把失败
试次计为成功请求。只有通过结构、摘要绑定、缓存诊断和变化原因校验的快照才会返回；
历史中缺失或畸形的 `promptPlan` 在 `session/get` 中省略，下一次有效回合重新建立
`baseline`。

`promptPlan` 是现有事件和结果的追加可选字段，不新增 RPC/事件，也不改变
`turn_digest` 的点分隔十进制输出。旧 Host 忽略未知字段即可继续工作。

## 验证与边界

Node 要求 `>=24`。真实 native 验收加载已构建的 TypeScript SDK 和当前平台
`dist` 包，因此先构建并校验生成物：

```powershell
node scripts/generate-mbp.mjs --check
moon check --target native --deny-warn
moon test --target native --no-parallelize
node scripts/build.mjs --json
npm --prefix sdk/typescript run typecheck
npm --prefix sdk/typescript test
node --test scripts/test/prompt-prefix.test.mjs scripts/test/context-engine.test.mjs scripts/test/generate-mbp.test.mjs
node scripts/verify-release.mjs --dir dist --current
```

`scripts/test/prompt-prefix.test.mjs` 对 `dist/<platform>-<arch>/moder-core[.exe]`
执行真实 native Core 与本地环回 Provider，缺少二进制或 manifest 合同不符会显式失败
而不是跳过。七个场景分别核对同提示重复回合、Host instructions 变化、`systemPrompt`
override、`AGENTS.md` 与 Skills 变化、Host 工具顺序反转、Chat/Responses 缓存 wire
及 Anthropic 发包前拒绝、缓存 usage 透传；每个场景同时检查实际请求 body、事件快照
与 `session/get`，不只看字段是否存在。

该验收完全离线，只证明 Core 的确定性前缀装配、诊断与协议兼容，不代表真实模型
的缓存命中率、延迟、成本或性能收益。三平台 Build 在打包与 SDK 验证后强制运行
E03 测试，发布作业条件保持原样，不创建 tag 或 Release。
