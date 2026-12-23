# moder-core

[![Build](https://github.com/fishlikewater/moder-core/actions/workflows/build.yml/badge.svg?branch=main)](https://github.com/fishlikewater/moder-core/actions/workflows/build.yml)
[![Release](https://img.shields.io/github/v/release/fishlikewater/moder-core?display_name=tag&sort=semver)](https://github.com/fishlikewater/moder-core/releases)
[![Docs](https://img.shields.io/badge/docs-GitHub%20Pages-0f766e)](https://fishlikewater.github.io/moder-core/)
[![License](https://img.shields.io/badge/license-Apache--2.0-blue.svg)](LICENSE)

**Moder 的可复用 Agent 内核。** 使用 [MoonBit](https://www.moonbitlang.com/) 编写，默认构建为原生 CLI，通过 **MBP v1** 的 stdio NDJSON 协议向 Host 提供服务。项目自带 Core 源码、测试、MBP golden fixtures、JSON Schema 与发布构建脚本，不依赖 Moder 主仓库目录。

[文档站点](https://fishlikewater.github.io/moder-core/) · [下载 v0.1.3](https://github.com/fishlikewater/moder-core/releases/tag/v0.1.3) · [MBP Schema](schema/mbp-v1.schema.json) · [Golden Fixtures](fixtures/mbp/README.md) · [问题反馈](https://github.com/fishlikewater/moder-core/issues)

## 特性

- **原生单文件 CLI**：MoonBit 原生构建，发布包覆盖 Windows x64、Linux x64 与 macOS arm64；Host 不需要内嵌语言运行时。
- **稳定的进程边界**：Host 通过子进程和 MBP v1 通信，Core 与产品 UI、配置存储和交互展示解耦。
- **完整 Agent 执行链路**：模型流式调用、工具循环、回合重试/编辑/打断、上下文压缩、标题生成、目标调度与后台任务。
- **多模型 Provider 协议**：支持 `anthropic`、`openai-compatible`（Chat Completions）与 `openai-responses`（OpenAI Responses API），统一映射流式文本/推理、函数调用、`instructions`/`input`、加密推理项回传与 usage。Responses 请求将编译后的系统提示词写入 `instructions`，不在 `input` 中重复注入 system 消息，并在工具循环的每次请求中保持一致。
- **分层可替换系统提示词**：`PromptPlan` 将默认英文提示词拆分为核心块（身份、规划、工具、工程、沟通）、强制不变式（安全与信任边界）以及上下文块（Host、Workspace、Skills、Hooks）。`turn/start` 的 `systemContext.systemPrompt` 非空时只替换核心层，`AGENTS.md`、Skills 目录、显式 `instructions`/`memory` 与 Hook 上下文仍按原语义补充注入。
- **工具与权限控制**：11 个内置工具、Host 反向工具、workspace 路径约束、权限模式、交互审批与高风险命令检测。
- **Windows 路径兼容**：接受 `\\?\C:\...`、`\\?\UNC\...` 等 verbatim 路径并归一化为规范路径；超长路径与保留设备名自动使用扩展路径访问，设备/卷命名空间会被明确拒绝。
- **可扩展能力**：MCP（stdio / HTTP）客户端、Skills 自动发现、Hooks 生命周期与审计记录；Windows 下 stdio MCP 可直接解析并启动 `.cmd` / `.bat`，支持 `PATH` / `PATHEXT`、可选非空 `cwd` 与安全参数传递。
- **可识别的出站请求**：模型 Provider、MCP HTTP 与 `fetch_url` 默认发送 `User-Agent: Moder/<version>`，在 Magpie 等代理分析工具中显示为 `Moder`；Provider/MCP 自定义 headers 可覆盖默认值。
- **事件溯源会话**：JSONL 事件存储、会话分叉、附件校验、文件检查点/回滚以及会话根目录锁。
- **可校验发布物**：每个平台产物附带 `manifest.json`、二进制 SHA-256、Schema/fixtures 摘要，并在打包后自检归档完整性。

## 快速开始

预构建包已发布在 [GitHub Releases](https://github.com/fishlikewater/moder-core/releases/latest)，运行时不依赖 Node.js 或 MoonBit 工具链。

| 平台 | 架构 | 下载文件 |
| --- | --- | --- |
| Windows | x64 | [`moder-core-0.1.3-win32-x64.tar.gz`](https://github.com/fishlikewater/moder-core/releases/download/v0.1.3/moder-core-0.1.3-win32-x64.tar.gz) |
| Linux | x64 | [`moder-core-0.1.3-linux-x64.tar.gz`](https://github.com/fishlikewater/moder-core/releases/download/v0.1.3/moder-core-0.1.3-linux-x64.tar.gz) |
| macOS | arm64 | [`moder-core-0.1.3-darwin-arm64.tar.gz`](https://github.com/fishlikewater/moder-core/releases/download/v0.1.3/moder-core-0.1.3-darwin-arm64.tar.gz) |

### Windows（PowerShell）

```powershell
New-Item -ItemType Directory -Force moder-core-win32-x64 | Out-Null
tar -xzf moder-core-0.1.3-win32-x64.tar.gz -C moder-core-win32-x64
.\moder-core-win32-x64\moder-core.exe version
.\moder-core-win32-x64\moder-core.exe doctor
```

### Linux / macOS

```bash
mkdir -p moder-core-linux-x64
tar -xzf moder-core-0.1.3-linux-x64.tar.gz -C moder-core-linux-x64
./moder-core-linux-x64/moder-core version
./moder-core-linux-x64/moder-core doctor
```

### 校验下载与启动服务

每个 Release 附带 `SHA256SUMS`；压缩包内同时包含 `manifest.json`，记录二进制和契约快照的 SHA-256：

```bash
# Linux
sha256sum -c SHA256SUMS

# macOS
shasum -a 256 -c SHA256SUMS

# Windows PowerShell：与 SHA256SUMS 中的值逐项比对
Get-FileHash .\moder-core-0.1.3-win32-x64.tar.gz -Algorithm SHA256
```

启动 MBP stdio 服务：

```text
moder-core serve --stdio
```

## CLI

| 命令 | 说明 |
| --- | --- |
| `moder-core serve --stdio` | 以 stdin/stdout 上的 NDJSON 帧提供 MBP v1 服务，日志写入 stderr |
| `moder-core version` | 输出版本，例如 `moder-core 0.1.3` |
| `moder-core doctor` | 输出可直接解析的 JSON 诊断信息，包括 `serverInfo`、`buildInfo` 与 `sessionStorage` |

`doctor` 输出示例：

```json
{
  "ok": true,
  "protocolVersion": "mbp/1",
  "serverInfo": { "name": "moder-core", "version": "0.1.3", "platform": "win32", "arch": "x64" },
  "buildInfo": { "commit": "<commit>", "platform": "win32-x64", "builtAt": "<iso-time>" },
  "sessionStorage": { "root": "C:/Users/<user>/.moder/sessions" }
}
```

## MBP v1 协议

MBP（Moder Bridge Protocol）v1 是 Host 与 Core 之间的双向契约：

- **传输层**：`stdin` / `stdout`，每行一个 UTF-8 JSON 帧，单帧上限 8 MiB；诊断日志写入 `stderr`。
- **生命周期**：`initialize` 必须是首帧；支持能力协商、自定义 `agentProfile` 与 `server/shutdown`。
- **调用方向**：Host 发起常规请求；Core 可通过 `host/tool/*` 与 `host/interaction/request` 反向调用 Host。
- **取消与事件**：支持 `request/cancel`、15 类通知/取消事件，以及稳定的 JSON-RPC 风格错误码。
- **提示词与上下文**：`turn/start.systemContext` 支持 `systemPrompt`（替换基础提示词）、`instructions`、`memory` 与 `skillsCatalog`，均按声明语义注入。
- **契约快照**：[schema/mbp-v1.schema.json](schema/mbp-v1.schema.json) 与 [fixtures/mbp/](fixtures/mbp/README.md) 随 Core 版本冻结，覆盖 31 个方法与反向请求、15 个通知/取消、18 个错误码和 11 份 golden fixtures。
- **MCP 配置**：`config/mcp/set` 的 `mcpServer` 支持可选非空 `cwd`，与 Schema 声明一致；Windows 下 `.cmd` / `.bat` stdio server 由 Core 直接启动。

主要方法分组：

| 分组 | 方法 |
| --- | --- |
| 服务器 | `initialize`、`server/ping`、`server/info`、`server/shutdown` |
| 配置 | `workspace/configure`、`config/providers/set`、`config/mcp/set`、`mcp/status` |
| 会话 | `session/create|load|list|get|events|delete|fork|compact|rewindFiles|setMode|setModel|setTitle` |
| 回合与目标 | `turn/start|interrupt|retry|edit`、`goal/set|pause|resume|clear` |
| Host 反向能力 | `host/tool/list`、`host/tool/invoke`、`host/interaction/request` |

> MBP 契约正文由 Moder 主项目维护；本仓库保存随 Core 版本冻结的 Schema、fixtures 与协议实现。修改协议时必须同步更新三者。

### 系统提示词分层

Core 每次回合通过 `context.PromptPlan` 按固定顺序渲染提示词，各块以空行分隔，空块跳过，重复 ID 忽略：

| 层 | 块 ID | 替换策略 |
| --- | --- | --- |
| 核心 | `core.identity`、`core.planning`、`core.tools`、`core.engineering`、`core.communication` | 默认英文行为提示词；非空 `systemContext.systemPrompt` 或自定义 `agentProfile.systemPrompt` 时整体替换该层 |
| 不变式 | `invariant.safety`、`invariant.trust` | 始终追加，不可被 Host、项目说明或外部内容覆盖 |
| Host 上下文 | `host.context` | 合并 `systemContext.instructions`、`memory`、`skillsCatalog` 与 Hooks 后注入 |
| 项目约定 | `workspace.instructions` | 默认模式加载 `AGENTS.md` 等指令文件；自定义 Agent 不自动注入 |
| 技能目录 | `skills.catalog` | 默认模式按发现结果注入；无技能或自定义 Agent 时省略 |
| 显式覆盖 | `host.system_prompt` / `profile.system_prompt` | 回合级 `systemContext.systemPrompt` 优先于自定义 profile |

最终渲染结果在 Chat Completions 中作为 `system` 消息发送，在 Responses API 中作为 `instructions` 发送；`input` 仅包含用户、助手与工具项，不重复携带系统提示词。

## 环境变量

| 变量 | 作用 |
| --- | --- |
| `MODER_SESSION_ROOT` | 覆盖会话存储根目录；未设置时使用 `%USERPROFILE%/.moder/sessions`（Windows）或 `$HOME/.moder/sessions`（POSIX）。使用自定义 `agentProfile` 时应提供绝对路径。 |
| `MODER_WORKSPACE_ROOT` | 设置服务启动时的初始 workspace 根目录，默认 `.`；之后可通过 `workspace/configure` 更新。 |
| `MODER_HOST_ARCH` | 覆盖 `doctor` 与 `initialize` 上报的宿主架构，支持 `x64`、`arm64`、`ia32` 等写法。 |
| `MODER_SHELL` | 覆盖工具与 Hooks 使用的 shell；包含 `powershell` / `pwsh` 时按 PowerShell 方式调用，其余使用 `-lc`。 |
| `MODER_BASH` | Windows 下显式指定 Git Bash 路径的优先级最高。 |
| `MODER_MOON_BIN` | 构建脚本使用的 `moon` 可执行文件路径覆盖。 |
| `SOURCE_DATE_EPOCH` | 构建时用于固定生成文件与归档中的 `builtAt` / mtime。 |
| `MODER_CORE_BIN` | Host 侧的开发约定，用于指向本机 Core 二进制；正式流程应使用锁定摘要的发布包。 |

> Windows verbatim 路径（如 `\\?\C:\work\project` 与 `\\?\UNC\server\share\project`）会先归一化为内部规范路径，再在需要时按系统边界转换为扩展路径，因此长路径、`AGENTS.md` 加载与会话根锁均可正常工作。`\\?\GLOBALROOT\...`、`\\?\Volume{...}\...`、`\\.\...` 等设备/卷命名空间不受支持，会返回明确的参数错误而不是让回合失败。

## 项目结构

| 路径 | 职责 |
| --- | --- |
| `app.mbt`、`cmd/main/` | CLI 入口、`serve/version/doctor`、宿主平台与默认会话路径 |
| `agent/` | Agent 回合循环、上下文装配、工具执行策略、后台任务、标题与子 Agent 任务 |
| `protocol/` | MBP v1 服务端、方法分发、反向请求、后台任务 API、会话根锁 |
| `model/` | Anthropic / OpenAI Chat Completions / OpenAI Responses 流式协议适配、SSE 解析、重试与工具调用增量拼接 |
| `context/` | token 估算、历史消息与摘要装配、分层 PromptPlan（系统提示词组装）、上下文压缩提示 |
| `tools/` | 内置工具注册、输入校验、文件检查点与工作区工具实现 |
| `permissions/` | 权限模式、工具分类、路径边界与高风险命令判定 |
| `session/` | 会话元数据、事件事实源、JSONL 存储与附件/目标模型 |
| `hooks/` | Hook 配置加载、匹配、执行、超时/取消与审计 |
| `mcp/` | MCP stdio / HTTP 客户端、工具发现、调用与连接生命周期管理 |
| `skills/` | `.moder/skills`、`.agents/skills` 等目录的 Skill 发现与渲染 |
| `subagent/` | 后台 shell 任务、进程状态与子 Agent 辅助能力 |
| `workspace/` | Workspace 配置、文件解析边界、`AGENTS.md` 等指令加载 |
| `platform/` | 跨平台路径、shell 选择与进程树终止 |
| `schema/`、`fixtures/mbp/` | MBP v1 Schema 与 11 份 golden fixtures |
| `scripts/` | 版本校验、build-info 生成、构建、清单与归档打包 |

## 从源码构建

### 构建要求

- Node.js 24 或更高版本
- MoonBit 原生工具链（`moon` / `moonc`）
- 对应平台的 C 工具链：Windows 需要 MSVC，Linux/macOS 使用系统 C 工具链

### 本地验证与打包

```bash
moon check --target native --deny-warn
node scripts/build.mjs --json
node --test scripts/test/build.test.mjs
```

完整 MoonBit 单测可在本地执行：

```bash
moon test --target native
```

> 当前 CI 执行 `moon check`、三平台打包与构建脚本测试；完整 `moon test` 尚未纳入发布门禁，以免现有 goal 时序用例的偶发失败影响构建产物发布。

真实 Responses API 兼容性测试（需要可访问的 Responses 端点与模型）：

```powershell
moon build --target native
$env:MODER_LIVE_BASE_URL = "https://api.openai.com/v1"
$env:MODER_LIVE_MODEL = "gpt-5.6-luna"
$env:MODER_LIVE_API_KEY = "<redacted-api-key>" # 端点无需鉴权时可省略
node scripts/live-responses-test.mjs
```

脚本会启动真实的 `moder-core serve --stdio` 子进程，并通过本地转发代理记录与校验 `instructions`、`input`、`tools`、`store`、`include` 及流式 Responses 交互，覆盖默认英文提示词、外部 `systemPrompt` 替换、工具调用回环、usage 与多轮续问。

`node scripts/build.mjs` 的执行流程：

1. 读取 `VERSION` 生成 `platform/build_info.generated.mbt`，并校验其与 `moon.mod` 版本一致。
2. 执行 `moon build --target native --release --output-json`，从 MoonBit 的机器可读输出解析实际原生产物路径。
3. 将二进制复制为 `dist/<platform>-<arch>/moder-core[.exe]`，在 POSIX 平台补齐可执行权限。
4. 运行新二进制的 `version` 与 `doctor`，核对版本、MBP 版本与 buildInfo。
5. 计算二进制、Schema 与 11 份 fixtures 的 SHA-256 写入 `manifest.json`，生成 `moder-core-<version>-<platform>-<arch>.tar.gz` 并重新解包校验。

构建脚本只写入本机 `dist/`，不会自动创建 Release 或发布到外部服务。

## 构建产物与清单

本地输出：

```text
dist/
  <platform>-<arch>/
    moder-core[.exe]
    manifest.json
  moder-core-<version>-<platform>-<arch>.tar.gz
```

归档内只包含 `manifest.json` 与对应平台二进制。`manifest.json` 的稳定字段如下：

```json
{
  "schemaVersion": 1,
  "name": "moder-core",
  "version": "0.1.3",
  "mbpVersion": "mbp/1",
  "platform": "win32-x64",
  "binary": "moder-core.exe",
  "binarySha256": "<sha256>",
  "commit": "<commit>",
  "builtAt": "<iso-time>",
  "moonVersion": "<moon version --all 输出>",
  "contract": {
    "schema": "schema/mbp-v1.schema.json",
    "schemaSha256": "<sha256>",
    "fixtures": "fixtures/mbp",
    "fixturesSha256": "<sha256>",
    "fixtureCount": 11
  }
}
```

没有 Git 元数据时 `commit` 写为 `unknown`。宿主项目应在 `core.lock.json` 中锁定归档 SHA-256、二进制 SHA-256、版本、MBP 版本与来源；消费方校验通过后才可执行。

## CI/CD 与发布

### 多平台构建

[`.github/workflows/build.yml`](.github/workflows/build.yml) 在推送到 `main`、提交 Pull Request、手动触发以及推送 `v*` tag 时，并行运行三个原生 runner：

| Runner | 发布平台 |
| --- | --- |
| `windows-latest` | `win32-x64` |
| `ubuntu-latest` | `linux-x64` |
| `macos-latest` | `darwin-arm64` |

每个任务安装 Node.js 24 与当前 MoonBit 原生工具链，执行 `moon check --target native --deny-warn`、打包、构建脚本测试与二进制自检，并将 `dist/` 上传为 `moder-core-<runner>` Actions artifact。

### Tag 与 GitHub Release

推送 `v*` tag（例如 `v0.1.3`）时，同一工作流在三平台构建完成后会自动创建 GitHub Release，并附加：

- `moder-core-<version>-win32-x64.tar.gz`
- `moder-core-<version>-linux-x64.tar.gz`
- `moder-core-<version>-darwin-arm64.tar.gz`
- `SHA256SUMS`

### GitHub Pages

[`.github/workflows/pages.yml`](.github/workflows/pages.yml) 在 `main` 分支的 `docs/**` 或工作流更新后，将静态文档站点部署到 GitHub Pages：

**<https://fishlikewater.github.io/moder-core/>**

### 发布新版本

1. 更新 `VERSION` 与 `moon.mod` 中的版本号。
2. 更新 `CHANGELOG.md`，并在 `.github/release-notes/vX.Y.Z.md` 添加发布说明（缺少时工作流会自动生成 Notes）。
3. 提交代码并创建带注释的 tag：

   ```bash
   git tag -a vX.Y.Z -m "moder-core vX.Y.Z"
   git push origin main
   git push origin vX.Y.Z
   ```

4. 等待 `Build` 工作流完成；Release 会出现在 [Releases](https://github.com/fishlikewater/moder-core/releases) 页面。

## 已知边界

- 当前发布目标固定为 **native CLI**；WASM、JavaScript 与 LLVM 后端不在构建和发布范围内。
- 官方构建矩阵目前覆盖 Windows x64、Linux x64 与 macOS arm64；其他平台/架构需自行准备原生工具链验证。
- MBP 契约快照按版本冻结；升级 Core 时应保留归档字节不变，并在宿主项目中重新锁定摘要。

## 许可证

本项目采用 [Apache License 2.0](LICENSE)。
