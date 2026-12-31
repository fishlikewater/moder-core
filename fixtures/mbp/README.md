# MBP v1 Golden Fixtures

本目录保存 `mbp/1`（Bridge ⇄ Core）契约的 golden fixtures，作为 Core 协议层单测与 Bridge 契约测试的共享样本。MBP 契约正文与逐条评审记录由宿主项目文档维护，本目录保存随 Core 版本冻结的样本副本；机器可读基线见 [mbp-v1.schema.json](../../schema/mbp-v1.schema.json)。

协议能力目录由 [mbp-catalog.json](../../schema/mbp-catalog.json) 生成，生成源仍只有 Schema 与本目录 fixtures；不要手工维护第二份方法清单。运行 `node scripts/generate-mbp.mjs --check` 可检查目录和 MoonBit 索引是否漂移。

这些文件是与语言无关的普通 JSON 数据。任意支持 JSON Schema Draft 2020-12 的 validator 都可以直接校验帧和响应；仓库使用 Ajv 作为 Node 参考实现，Ajv 不属于 Bridge/Core 的运行时依赖。`errors.json` 的 `parse_error` 用 `rawFrame` 表示故意截断的非法 JSON，消费方应先断言原始文本解析失败，再校验其错误响应。

## 文件清单

| 文件 | 覆盖范围 |
| --- | --- |
| `envelopes.json` | 帧信封形状：正向请求/响应、反向请求/响应、通知、错误响应 |
| `initialize.json` | 默认与自定义 `agentProfile` 握手、能力确认、无效 Profile 原子失败、`-32000`/`-32008`/`-32012` 错误 |
| `server.json` | `server/ping`、`server/info`、`server/shutdown` |
| `config.json` | `config/providers/set`、`config/mcp/set`、`mcp/status`、`mcp/resources/list`、`mcp/resources/read`（含 `server` 路由与歧义拒绝）、`mcp/prompts/list`、`mcp/prompts/get`（含 `server` 路由）、`workspace/configure` |
| `session.json` | `session/*`、`job/list`、`job/status`（含 Core 重启恢复快照）、`job/cancel` |
| `turn.json` | `turn/start`（含 `turn_start_request_options` 结构化输出示例）、`turn/interrupt`、`turn/retry`、`turn/edit` |
| `goal.json` | `goal/set`、`goal/pause`、`goal/resume`、`goal/clear` |
| `reverse-requests.json` | `host/tool/list`、`host/tool/invoke`（成功与 `ok:false` 失败）、`host/interaction/request`（单次 `allow`、兼容模式 `allow_always` 与 userInput） |
| `events.json` | 15 类通用通知/取消：会话/回合/工具事件（含校准后的上下文预算字段）、`interaction/requested`、`interaction/resolved`、`hook/audited` 与双向 `request/cancel` |
| `errors.json` | 19 个错误码的错误响应样例；Schema 另声明 `-32014 job_not_found`，当前仅在目录中登记，暂无独立 golden 样例 |
| `workflow.json` | 动态工作流 actor 会话与工作流工具示例：`session/create`（`kind=background`/`subagent` + `parentSessionId` + `toolPolicy`）、actor `turn/start`、`host/tool/invoke` 调用 `bridge__workflow__create_workflow`、`tool/started(source:"bridge")`、actor 取消 |
| `media.json` | `imageModels`、`media/capabilities`、`media/generate`、`media/status`、`media/cancel`、`media/edit`、`media/variation`、`media/video` 的不支持错误、`media/started` 与三种 `media/completed` 终态（成功、额度不足、已取消）；图片只返回文件元数据 |

## 文件与用例格式

每个 JSON 文件为 UTF-8 对象：

```json
{
  "fixture": "<文件标识>",
  "protocolVersion": "mbp/1",
  "cases": [
    {
      "name": "<用例名>",
      "direction": "bridge->core | core->bridge",
      "method": "<可选：便于索引的方法名>",
      "notes": "<可选：用例说明>",
      "frame": { "jsonrpc": "2.0", "...": "..." },
      "response": { "jsonrpc": "2.0", "...": "..." }
    }
  ]
}
```

约定：

- **请求用例**（`frame` 含 `id`）：必须带 `response`，且 `response.id` 与 `frame.id` 类型与值完全一致（正向请求为整数，反向请求为 `"m-<n>"`）；`response` 要么含 `result`，要么含 `error`（`code` 为整数、`message` 为非空字符串、`data` 为对象）。
- **通知用例**（`frame` 只有 `method`、无 `id`）：不带 `response`。通知 `params` 含公共字段 `sessionId`、`seq`、`ts` 与事件额外字段；`request/cancel` 的 `params` 为 `{ "id": <被取消请求 id>, "reason?": "..." }`。
- **解析错误用例**（`errors.json` 的 `parse_error`）：`frame` 用 `rawFrame` 字符串表示半截非法 JSON，`response.id` 为 `null`。
- **方向**：`bridge->core` 表示 Bridge 发起；`core->bridge` 表示 Core 发起的反向请求或通知。
- 所有样例中的 `apiKey` 均为占位符（`<redacted-api-key>`），不是真实凭据；路径、ID、时间戳为示例值。
- 一致性基线：`session` 对象字段与 01 §4.2 一致；`Usage` 为会话累计（`totalTokens = inputTokens + outputTokens`）；`Goal` 统一为 `{status, objective, createdAt, updatedAt}`；持久化 `Event` 统一为 `{seq, ts, sessionId, method, data}`。
 - **扩展协商基线**：`initialize.json` 的默认响应示例协商 `capabilityDiscovery`，并保留可选的 `turnInfo`、`sessionInfo`、`runtimeInfo` 扩展；`server.json` 同时提供 `capabilities/list` 分页与 `capabilities/get` 平台查询样例。旧 Host 请求不要求任何新字段，未协商时 Core 不开放能力查询方法；Schema 仍拒绝错误枚举、缺失必填字段与非法扩展类型。

## 能力目录与覆盖校验

`schema/mbp-catalog.json` 是接入方应优先读取的机器可读能力索引；它区分“Schema 已声明”和“fixtures 已提供样例”，不会把 `workflow/unknown` 这类故意的 `method_not_found` 负例当成已实现能力。

当前 Schema/目录声明：

- 49 个请求方法，其中 3 个 `host/*` 为 Core→Host 反向请求；
- 20 个通知/取消方法；
- 20 个错误码；
- `goal/update`、`goal/complete` 暂无独立样例，但已由 Schema 和运行时测试覆盖；
- `-32014 job_not_found` 暂无独立错误响应样例，但已由 Schema、运行时路径和目录登记覆盖。

`08-mbp-contract-review.md` 的「统一校验」要求：

- Schema 声明的 49 个方法、20 个通知/取消方法、20 个错误码与生成目录一致；
- fixtures 的样例覆盖与 Schema 声明分开统计，缺少样例的声明不会被静默删除；
- fixtures 的已知正例在目录中绑定到文件、用例名和方向；
- 所有 fixtures 为合法 JSON，信封字段与请求/响应配对自洽；`workflow.json` 含 `toolPolicy` 与 `sessionToolPolicy` 声明。

后续接口变更须同时更新 01 文档、08 评审记录与本目录 fixtures。
