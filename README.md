# moder-core

[![Build](https://github.com/fishlikewater/moder-core/actions/workflows/build.yml/badge.svg?branch=main)](https://github.com/fishlikewater/moder-core/actions/workflows/build.yml)
[![Release](https://img.shields.io/github/v/release/fishlikewater/moder-core?display_name=tag&sort=semver)](https://github.com/fishlikewater/moder-core/releases)
[![Docs](https://img.shields.io/badge/docs-GitHub%20Pages-0f766e)](https://fishlikewater.github.io/moder-core/)
[![License](https://img.shields.io/badge/license-Apache--2.0-blue.svg)](LICENSE)

`moder-core` 是 Moder 的 Agent 内核，用 [MoonBit](https://www.moonbitlang.com/) 编写并编译为原生 CLI。Host 通过 MBP v1（stdio 上的逐行 NDJSON）与它通信，模型调用、工具循环、会话与权限边界都在 Core 进程内完成。

[文档站点](https://fishlikewater.github.io/moder-core/) · [Releases](https://github.com/fishlikewater/moder-core/releases) · [MBP Schema](schema/mbp-v1.schema.json) · [Golden Fixtures](fixtures/mbp/README.md) · [CHANGELOG](CHANGELOG.md) · [Issues](https://github.com/fishlikewater/moder-core/issues)

当前版本 `v0.1.5`（2026-12-25），Apache-2.0，官方归档覆盖 Windows x64、Linux x64 与 macOS arm64。

## 包含什么

- **Agent 回合**：Anthropic、OpenAI Chat Completions、OpenAI Responses；支持图片输入、上下文预算、流式调用、工具循环、重试/编辑/打断、上下文压缩、目标调度、后台任务与子 Agent。
- **模型错误处理**：余额不足、认证失败、限流等模型服务错误返回脱敏的可读提示与结构化 `category`／`status`／`providerCode`，余额不足不自动重试。
- **工具与权限**：11 个内置工具、Host 反向工具、workspace 路径约束、权限模式、交互审批和高风险命令检测。
- **扩展与会话**：MCP（stdio / HTTP）、Skills、Hooks；JSONL 事件日志、会话分叉、检查点/回滚与会话根锁。
- **协议与发布**：MBP v1 Schema 与 11 份 golden fixtures；三平台原生归档，附带 `manifest.json` 和 SHA-256。
- **实现约定**：`PromptPlan` 分层装配系统提示词；Responses 使用 `instructions`；出站 HTTP 默认 `User-Agent: Moder/<version>`。

## 快速开始

预构建包不依赖 Node.js 或 MoonBit。

| 平台 | 架构 | 下载 |
| --- | --- | --- |
| Windows | x64 | [`moder-core-0.1.5-win32-x64.tar.gz`](https://github.com/fishlikewater/moder-core/releases/download/v0.1.5/moder-core-0.1.5-win32-x64.tar.gz) |
| Linux | x64 | [`moder-core-0.1.5-linux-x64.tar.gz`](https://github.com/fishlikewater/moder-core/releases/download/v0.1.5/moder-core-0.1.5-linux-x64.tar.gz) |
| macOS | arm64 | [`moder-core-0.1.5-darwin-arm64.tar.gz`](https://github.com/fishlikewater/moder-core/releases/download/v0.1.5/moder-core-0.1.5-darwin-arm64.tar.gz) |

**Windows（PowerShell）**

```powershell
New-Item -ItemType Directory -Force moder-core-win32-x64 | Out-Null
tar -xzf moder-core-0.1.5-win32-x64.tar.gz -C moder-core-win32-x64
.\moder-core-win32-x64\moder-core.exe version
.\moder-core-win32-x64\moder-core.exe doctor
```

**Linux**

```bash
mkdir -p moder-core-linux-x64
tar -xzf moder-core-0.1.5-linux-x64.tar.gz -C moder-core-linux-x64
./moder-core-linux-x64/moder-core version
./moder-core-linux-x64/moder-core doctor
```

**macOS**

```bash
mkdir -p moder-core-darwin-arm64
tar -xzf moder-core-0.1.5-darwin-arm64.tar.gz -C moder-core-darwin-arm64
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
Get-FileHash .\moder-core-0.1.5-win32-x64.tar.gz -Algorithm SHA256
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

当前契约覆盖 31 个方法与反向请求、15 个通知/取消、18 个错误码和 11 份 golden fixtures。完整说明见[文档站点](https://fishlikewater.github.io/moder-core/#protocol)、[JSON Schema](schema/mbp-v1.schema.json) 与 [fixtures/mbp/](fixtures/mbp/README.md)。

**协议演进规则**

- 请求、响应和取消帧的 `id` 接受整数或非空字符串；空字符串和非整数数字返回 `-32600`。Core 发起的 `host/*` 反向请求仍使用 `m-<n>`，便于与 Host 的响应关联。
- `initialize.capabilities` 与 `server/info.capabilities` 按“新增可选键、忽略未知键”演进；Host 不应因不认识的 capability 拒绝初始化。现有 `initialize` 响应字段保持不变。
- `event` 与通知的 Schema 对已知方法继续校验负载，同时允许未来新增方法通过；旧 Host 应按方法名忽略未知事件，而不是把整个会话判定为损坏。

**异步压缩与事件持久化**

`session/compact` 会在独立后台任务中调用模型，期间 Core 仍可持续处理其他请求并输出事件；该会话在压缩完成前会拒绝新的 `turn/start` 或并发 `session/compact`（`-32002`）。请求结果（成功或结构化错误）仍按原请求 `id` 返回。Host 可用 `request/cancel` 发送相同的请求 `id` 取消进行中的压缩。

流式 `message/delta` 与 `tool/progress` 是实时通知，不写入 `events.jsonl`，也不参与回放；`message/completed` 等持久事件仍按单调递增的 `seq` 落盘，因此回放序列允许因实时事件产生空洞。`session/events` 只返回持久事件；`session/get` 在已有 `usage/updated` 时附带最近一次 `context` 预算快照。会话缓存避免重复全量解析，索引只在结构性变化或修复时刷新；图片物化按路径、mtime 与大小做有界内存缓存，不写入会话事件。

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

`usage/updated` 保留累计 `usage` 和当前回合 `turnUsage`，并可附带 `context`。`context.source=core-estimate` 表示 Core 根据系统提示词、工具定义、消息历史和图片预算估算；`provider-usage` 表示用本次 Provider 返回的 `input_tokens` 校准；`unknown` 表示模型没有配置 `contextWindow`。缓存命中只影响成本和延迟，不从逻辑上下文占用中扣除。Core 提供数据和状态，下游 UI 决定展示方式；Core 不向任意服务商假装探测精确上下文上限，也不负责图片/视频生成。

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

## 从源码构建

需要 Node.js 24+、MoonBit 原生工具链与对应平台的 C 工具链。

```bash
moon check --target native --deny-warn
node scripts/build.mjs --json
node --test scripts/test/build.test.mjs
```

完整单测为 `moon test --target native`；当前未纳入 CI 发布门禁，现有 goal 时序用例偶发失败。构建脚本会在本地生成 `dist/`、`manifest.json` 与平台归档，流程见[文档站点](https://fishlikewater.github.io/moder-core/#build)。

主要目录：`agent/`、`protocol/`、`model/`、`context/`、`tools/`、`permissions/`、`session/`、`mcp/`、`skills/`、`hooks/`、`platform/`；契约位于 `schema/` 与 `fixtures/mbp/`。

## 已知边界

- 当前发布目标固定为 native CLI；WASM、JavaScript 与 LLVM 后端不在构建和发布范围内。
- 官方构建矩阵覆盖 Windows x64、Linux x64 与 macOS arm64。
- MBP 契约快照按版本冻结；升级 Core 时需在宿主项目中重新锁定摘要。

## 许可证

本项目采用 [Apache License 2.0](LICENSE)。
