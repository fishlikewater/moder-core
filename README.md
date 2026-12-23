# moder-core

[![Build](https://github.com/fishlikewater/moder-core/actions/workflows/build.yml/badge.svg?branch=main)](https://github.com/fishlikewater/moder-core/actions/workflows/build.yml)
[![Release](https://img.shields.io/github/v/release/fishlikewater/moder-core?display_name=tag&sort=semver)](https://github.com/fishlikewater/moder-core/releases)
[![Docs](https://img.shields.io/badge/docs-GitHub%20Pages-0f766e)](https://fishlikewater.github.io/moder-core/)
[![License](https://img.shields.io/badge/license-Apache--2.0-blue.svg)](LICENSE)

`moder-core` 是 Moder 的 Agent 内核，用 [MoonBit](https://www.moonbitlang.com/) 编写并编译为原生 CLI。Host 通过 MBP v1（stdio 上的逐行 NDJSON）与它通信，模型调用、工具循环、会话与权限边界都在 Core 进程内完成。

[文档站点](https://fishlikewater.github.io/moder-core/) · [Releases](https://github.com/fishlikewater/moder-core/releases) · [MBP Schema](schema/mbp-v1.schema.json) · [Golden Fixtures](fixtures/mbp/README.md) · [CHANGELOG](CHANGELOG.md) · [Issues](https://github.com/fishlikewater/moder-core/issues)

当前版本 `v0.1.3`（2026-12-23），Apache-2.0，官方归档覆盖 Windows x64、Linux x64 与 macOS arm64。

## 包含什么

- **Agent 回合**：Anthropic、OpenAI Chat Completions、OpenAI Responses；支持流式调用、工具循环、重试/编辑/打断、上下文压缩、目标调度、后台任务与子 Agent。
- **工具与权限**：11 个内置工具、Host 反向工具、workspace 路径约束、权限模式、交互审批和高风险命令检测。
- **扩展与会话**：MCP（stdio / HTTP）、Skills、Hooks；JSONL 事件日志、会话分叉、检查点/回滚与会话根锁。
- **协议与发布**：MBP v1 Schema 与 11 份 golden fixtures；三平台原生归档，附带 `manifest.json` 和 SHA-256。
- **实现约定**：`PromptPlan` 分层装配系统提示词；Responses 使用 `instructions`；出站 HTTP 默认 `User-Agent: Moder/<version>`。

## 快速开始

预构建包不依赖 Node.js 或 MoonBit。

| 平台 | 架构 | 下载 |
| --- | --- | --- |
| Windows | x64 | [`moder-core-0.1.3-win32-x64.tar.gz`](https://github.com/fishlikewater/moder-core/releases/download/v0.1.3/moder-core-0.1.3-win32-x64.tar.gz) |
| Linux | x64 | [`moder-core-0.1.3-linux-x64.tar.gz`](https://github.com/fishlikewater/moder-core/releases/download/v0.1.3/moder-core-0.1.3-linux-x64.tar.gz) |
| macOS | arm64 | [`moder-core-0.1.3-darwin-arm64.tar.gz`](https://github.com/fishlikewater/moder-core/releases/download/v0.1.3/moder-core-0.1.3-darwin-arm64.tar.gz) |

**Windows（PowerShell）**

```powershell
New-Item -ItemType Directory -Force moder-core-win32-x64 | Out-Null
tar -xzf moder-core-0.1.3-win32-x64.tar.gz -C moder-core-win32-x64
.\moder-core-win32-x64\moder-core.exe version
.\moder-core-win32-x64\moder-core.exe doctor
```

**Linux**

```bash
mkdir -p moder-core-linux-x64
tar -xzf moder-core-0.1.3-linux-x64.tar.gz -C moder-core-linux-x64
./moder-core-linux-x64/moder-core version
./moder-core-linux-x64/moder-core doctor
```

**macOS**

```bash
mkdir -p moder-core-darwin-arm64
tar -xzf moder-core-0.1.3-darwin-arm64.tar.gz -C moder-core-darwin-arm64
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
Get-FileHash .\moder-core-0.1.3-win32-x64.tar.gz -Algorithm SHA256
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
