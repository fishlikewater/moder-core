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

## 本地验证

```powershell
npm ci
npm run typecheck
npm test
```
