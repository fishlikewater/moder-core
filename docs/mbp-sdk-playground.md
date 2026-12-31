# MBP SDK、Playground 与原生 Smoke 合同

`MBP_SDK_PLAYGROUND_V1` 约束 TypeScript Host SDK、静态开发者 Playground
和三平台构建验证之间的可观察边界。它不改变 `mbp/1` 的 JSON-RPC 帧合同。

## SDK 连接代际

- `NdjsonTransport` 的每个 child 都是独立连接代际。
- stdout、stderr、error 和 exit 回调只有在回调捕获的 child 仍是当前
  child 时才能改变 transport 状态或向上层派发数据。
- `close()` 先使当前代际失效；旧 child 的迟到事件不能清空、关闭或污染新 child。
- `ModerClient.reconnect()` 必须清除 `isInitialized`，启动新代际并完成新的
  `initialize` 后才能恢复为已初始化。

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
- 场景 runner 按声明顺序校验 `request`、`response` 和 `notification` 阶段；
  取消、恢复、结构化错误和能力降级必须由对应 fixture 示例提供。
- 每个阶段结果包含状态、阶段序号、fixture/case 和 JSON 路径；失败必须包含
  可定位的错误码或 Schema 路径。
- 页面禁止外部网络、Core/子进程命令、环境凭证和 Provider 私有字段。生成器的
  脱敏规则先于页面展示，runner 还必须拒绝再次出现的敏感字段、真实 URL 和凭证模式。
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
  和 release verifier 测试；平台结果必须绑定当前候选 SHA。

## 保护性验证

```powershell
rtk proxy npm --prefix sdk/typescript test
rtk proxy node scripts/generate-mbp.mjs --check
rtk proxy node --test scripts/test/mbp-playground.test.mjs scripts/test/mbp-diagnostics.test.mjs scripts/test/mbp-docs.test.mjs
```
