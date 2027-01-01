# MBP SDK、Playground 与原生 Smoke 合同

`MBP_SDK_PLAYGROUND_V1` 约束 TypeScript Host SDK、静态开发者 Playground
和三平台构建验证之间的可观察边界。它不改变 `mbp/1` 的 JSON-RPC 帧合同。

## SDK 连接代际

- `NdjsonTransport` 的每个 child 都是独立连接代际。
- transport 必须公开当前实际 child 的连接代际；直接对同一 transport 执行
  `close()` 后再 `start()` 也会产生新代际，不能依赖客户端手工递增。
- stdout、stderr、error 和 exit 回调只有在回调捕获的 child 仍是当前
  child 时才能改变 transport 状态或向上层派发数据。
- `close()` 先使当前代际失效；旧 child 的迟到事件不能清空、关闭或污染新 child。
- `ModerClient.reconnect()` 必须清除 `isInitialized`，启动新代际并完成新的
  `initialize` 后才能恢复为已初始化。
- 反向请求进入时捕获连接代际；handler 兑现或失败时，只有代际仍为原连接且
  transport 当前有效，SDK 才能发送响应。关闭或重连后完成的旧 handler 不得
  把结果或错误写入新连接；直接替换 transport child 后同样不得写入。
- 反向响应序列化或发送失败（包括 `FrameTooLargeError`）必须按受控 transport
  error 处理：确定性关闭连接、清除 `isInitialized`、按结果未知规则结算待处理
  请求，并且不得从异步反向处理链路泄漏为未处理的 Promise 拒绝。
- 反向 handler 的成功结果必须是 JSON 对象；`null`、标量、数组或其他非对象值
  必须返回带 `data={}` 的 `-32603` 结构化错误，不泄漏返回值，也不关闭连接。
- 公开成功响应类型的结果约束为非数组 JSON 对象；`Schema_id` 只接受整数或
  非空字符串，经 `parseRpcId` 校验后构造。非法入站反向 ID 返回
  `id=null` 的 `-32600`；`cancelRequest` 拒绝非法 ID。
- 普通错误响应按 Schema 的失败分支保留整数或字符串 ID（包括空字符串），
  不复用成功响应的非空品牌；`null` ID 仅用于 Schema 明确允许的解析等错误码。

## 超时与结果未知

- `SAFE_QUERY_METHODS` 中的只读查询超时返回 `RequestTimeoutError`，包含方法、
  request id 和 `request_timeout` 标识；调用方可以在确认传输仍可用时重试。
- 其他请求超时返回 `OutcomeUnknownError`，包含方法、request id 和
  `outcomeUnknown=true`；SDK 不自动重发，Host 必须通过幂等键或安全查询确认结果。
- 连接退出、致命入站 framing 错误和显式关闭对副作用请求沿用
  `OutcomeUnknownError` 分类，对安全查询保留普通 transport/timeout 错误。
- 该合同只约束 SDK 本地错误，不新增 MBP JSON-RPC 错误码。

## 离线 Playground

- Playground 只加载 `assets/mbp-reference.generated.json`，其场景步骤只能引用
  生成器从 `fixtures/mbp/*.json` 投影出的已脱敏 `fixture#case`。
- `doctor --offline` 不启动任何沙箱子进程探测；`sandbox` 必须报告
  `{"available":null,"reason":"not_probed_offline"}`，不能用真实平台探测结果
  冒充离线诊断。真实探测只在运行后的能力查询或执行路径中进行。
- 场景 runner 按声明顺序校验 `request`、`response` 和 `notification` 阶段；
  取消、恢复、结构化错误和能力降级必须由对应 fixture 示例提供。
- 生成器必须从权威 MBP Schema 投影请求、响应和通知的帧信封约束，闭合引用并
  随开发者快照一同做漂移校验；手工校验和场景 runner 使用同一套约束。
- 帧信封必须拒绝非法 `id` 类型：请求只接受整数或非空字符串，且 `host/*`
  反向请求使用 `m-<正整数>`；请求不得夹带 `result` 或 `error`，通知不得带
  `id`、`result` 或 `error`。响应使用独立头约束，保留错误分支合法的
  `id=null` 以及禁止 `method`、`params` 和同时携带 `result` 与 `error`。
- 每个阶段结果包含状态、阶段序号、fixture/case 和 JSON 路径；失败必须包含
  可定位的错误码或 Schema 路径。
- 页面禁止外部网络、Core/子进程命令、环境凭证和 Provider 私有字段。生成器的
  脱敏规则先于页面展示，runner 还必须拒绝再次出现的敏感字段、真实 URL 和凭证模式。
- 生成器脱敏会移除敏感字段；场景 runner 可因此放行脱敏示例中缺失的敏感必填项，
  但仍按完整公开 Schema 校验所有保留字段和其他必填项。手工输入的“离线校验”不放宽。
- 公开 Schema 必须保留权威约束（包括 `dependentRequired`、数组唯一性及数量限制）
  并递归展开 schema 形式的 `additionalProperties` 等引用，生成结果不得残留悬空
  `$ref`；Playground 必须执行这些约束，不接受重复元素、非法字典值或缺失的条件必填项。
- Playground 不代表真实 Provider、平台权限或当前额度；这些只能通过真实
  `initialize`/能力查询获得。

## 三平台 native offline smoke

- 发布目录映射固定为 `win32-x64/moder-core.exe`、
  `linux-x64/moder-core` 和 `darwin-arm64/moder-core`。
- 构建后的三平台 job 必须执行 `capabilities --json`、`schema --json` 和
  `doctor --offline`，解析 JSON 并断言 `offline=true`。
- `MODER_REQUIRE_NATIVE_SMOKE=1` 时找不到当前平台 binary 必须失败，不能
  `skip` 或回退到其他平台 binary。source-only 本地运行未设置该变量时才允许
  明确标记为 skip。
- Build CI 还必须运行 TypeScript SDK、生成器 drift、Playground、诊断、兼容性
  和 release verifier 测试；三平台 Build 与 Deploy Pages 的运行、job 和
  artifact 证据必须绑定同一最终候选 SHA，不能用旧提交或不同快照的绿色结果
  替代。
- `--current` 绑定当前 checkout `HEAD`；非历史 `--release` 绑定本地发布 tag，
  且该 tag 的提交必须等于当前 checkout。每个 manifest 的 `commit` 必须匹配
  预期候选提交（允许至少 7 位的 Git 短 SHA 前缀或完整提交），缺失、过短、
  非法或不匹配均拒绝。
- native smoke 必须同时核对实际二进制的 `doctor.buildInfo` 提交、平台和构建
  时间与 manifest 一致；缺少预期候选的编程调用失败关闭。`v0.1.10` 历史分支
  只核对固定旧合同，不代表通过当前候选校验，也不能授权再次发布。
- 发布 manifest 的 contract 必须绑定 `docs/mbp-sdk-playground.md` 的路径和摘要；
  该文档发生漂移时 release verifier 必须拒绝归档。

## 保护性验证

```powershell
rtk proxy npm --prefix sdk/typescript test
rtk proxy node scripts/generate-mbp.mjs --check
rtk proxy node --test scripts/test/mbp-playground.test.mjs scripts/test/mbp-diagnostics.test.mjs scripts/test/mbp-docs.test.mjs
```
