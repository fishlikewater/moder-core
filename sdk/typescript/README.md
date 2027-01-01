# Moder Core MBP TypeScript SDK

此目录提供 `mbp/1` 的严格类型 Node.js Host 封装。协议类型由
`schema/mbp-v1.schema.json` 和 `schema/mbp-catalog.json` 生成，不能手工维护第二份
方法清单。

## 最小路径

```ts
const client = new ModerClient({
  command: "moder-core",
  args: ["serve", "--stdio"],
});
client.start();
const initialized = await client.initialize({
  protocolVersion: "mbp/1",
  clientInfo: { name: "my-host", version: "1.0.0" },
  capabilities: { capabilityDiscovery: true },
}, { sendOptional: true });
```

默认情况下 `initialize()` 会省略可选的 `workspace`、`capabilities`、`config` 和
`agentProfile` 字段，只发送旧 Core 可理解的稳定握手字段。只有在确认目标 Core 支持
这些字段时才传入 `{ sendOptional: true }`。连接断开时，查询型方法可以安全地重试；
`turn/start`、工具审批、媒体提交和 Goal 更新等副作用请求会返回
`OutcomeUnknownError`，不会自动重发。

SDK 不会自动重发有副作用的请求。连接在 `turn/start`、工具审批、媒体提交或
Goal 更新期间断开时，Promise 会以 `OutcomeUnknownError` 结束；Host 应使用
幂等键或查询接口确认结果后再决定下一步。

## 完整示例：真实 Core + 本地环回模型

`examples/quickstart.ts` 会启动真实 `moder-core` 和一个只监听 `127.0.0.1` 随机端口的
本地 `openai-compatible` 模型服务，通过 SDK 完成 `initialize`、
`config/providers/set`、`session/create`、`turn/start`，订阅 `message/delta`、
`message/completed` 与 `turn/completed`，并断言流式文本、完成消息和模型收到的请求都符合
预期。示例不需要 API Key，也不会访问外网；`examples/loopback-model.ts` 只实现本地
SSE 响应与请求观测，失败时会清理 Core 子进程、HTTP 服务和临时目录。

`npm test` 会自动构建并运行 `test/quickstart.test.mjs`，用仓库
`dist/<platform>/moder-core[.exe]` 验证上述完整链路。真实二进制缺失时测试会跳过；设置
`MODER_REQUIRE_NATIVE_SMOKE=1` 后缺失会直接失败而不是静默跳过，CI 即使用该模式。

单独运行示例：

```powershell
npm ci
npm run typecheck
npm test
node dist/examples/quickstart.js
```

示例会优先读取 `MODER_CORE`，否则自动查找仓库已构建的 `dist/<platform>/moder-core`。
如果 Core 位于其他位置，显式指定：

```powershell
$env:MODER_CORE = "C:\path\to\moder-core.exe"
node dist/examples/quickstart.js
```

成功时 stdout 输出一行 JSON，包含 `coreName: "moder-core"`、`stopReason: "end_turn"`、
流式与完成文本 `"环回模型已连接"`，以及 `loopbackRequests: 1` 等请求核对字段。

## 本地验证

```powershell
npm ci
npm run typecheck
npm test
```
