# moder-core

`moder-core` 是 Moder 的可复用 Agent 内核独立项目，使用 MoonBit 编写，默认构建原生 CLI，通过 MBP v1 的 stdio NDJSON 协议向 Host 提供服务。项目自带 Core 源码、测试、MBP fixtures、Schema 与发布构建脚本，不依赖 Moder 主仓库目录。

## 项目边界

- Core 负责 Agent 回合、上下文、工具、权限、MCP、Skills、Hooks、会话存储与事件事实源。
- Host/客户端负责进程启动、模型配置、交互展示、产品语义与 MBP 客户端；不需要 `moder-core` 的进程内 API。
- Bridge、动态工作流 DSL、ZCode 协议投影和桌面壳不在本项目中。
- MBP 契约正文由 Moder 主项目文档维护；本项目的 `fixtures/mbp/` 与 `schema/mbp-v1.schema.json` 是随版本冻结的契约快照，协议变更时同步更新并重新生成构建包。

## 目录

```text
app.mbt / moon.mod / moon.pkg        MoonBit 模块与根包
agent/ context/ hooks/ mcp/ ...       Core 领域包
cmd/main/                            CLI 入口
fixtures/mbp/                        MBP golden fixtures（11 份）
schema/mbp-v1.schema.json            MBP v1 JSON Schema
scripts/                             版本、build-info、构建与打包脚本
dist/                                本地构建产物（不纳入源码事实）
```

## 构建要求

- Node.js 24 或更新版本（构建与打包脚本）
- MoonBit 原生工具链（`moon` / `moonc` / MSVC 或对应平台 C 工具链）
- Windows 原生构建需要可用的 MSVC 环境

## 验证与构建

```powershell
moon check --target native --deny-warn
moon test --target native
node scripts/build.mjs --json
node --test scripts/test/build.test.mjs
```

`node scripts/build.mjs` 的行为：

1. 根据 `VERSION` 生成根级 `build_info.generated.mbt`，校验 `moon.mod` 与生成文件版本一致。
2. 执行 `moon build --target native --release`，复制 `cmd/main` 二进制为 `dist/<platform>/moder-core[.exe]`。
3. 运行新二进制的 `version` 与 `doctor`，核对版本、MBP 版本与 buildInfo。
4. 计算二进制、Schema 与 11 份 fixtures 的 SHA-256，写入 `dist/<platform>/manifest.json`。
5. 产出 `dist/moder-core-<version>-<platform>.tar.gz`，归档仅含 `manifest.json` 与二进制，并自检可完整解包且摘要一致。

构建脚本不会自动读取或发布到网关；产物位于本机 `dist/`，由发布流程签名或上传。

## GitHub Actions 多平台构建

仓库内的 `Build` 工作流会在推送到 `main`、提交 Pull Request 或手动触发时，分别在 GitHub 托管的 `windows-latest`、`ubuntu-latest`、`macos-latest` 原生 runner 上并行构建：

1. 安装 Node.js 24 与当前 MoonBit 原生工具链。
2. 执行 `moon check --target native --deny-warn`。
3. 执行 `node scripts/build.mjs --json`，生成当前宿主平台的二进制、清单与 `.tar.gz` 归档，并运行二进制的 `version` / `doctor` 自检。
4. 执行 `node --test scripts/test/build.test.mjs`。
5. 将各平台的 `dist/` 上传为 `moder-core-<runner>` Actions artifact。

各平台产物的实际 `platform` / `arch` 以对应 `manifest.json` 为准，可在该次 Actions 运行的 Artifacts 区域下载。

## 构建包格式

归档：

```text
dist/
  <platform>-<arch>/
    moder-core[.exe]
    manifest.json
  moder-core-<version>-<platform>-<arch>.tar.gz
```

`manifest.json` 保持以下稳定字段：

```json
{
  "schemaVersion": 1,
  "name": "moder-core",
  "version": "0.1.0",
  "mbpVersion": "mbp/1",
  "platform": "win32-x64",
  "binary": "moder-core.exe",
  "binarySha256": "<sha256>",
  "commit": "unknown",
  "builtAt": "<iso-time>",
  "contract": {
    "schemaSha256": "<sha256>",
    "fixturesSha256": "<sha256>",
    "fixtureCount": 11
  }
}
```

当前仓库环境没有 Git 远端时，`commit` 写 `unknown`，不伪造提交标识。主项目应在 `core.lock.json` 中锁定归档 SHA-256、二进制 SHA-256、版本、MBP 版本和来源；消费方必须校验后才能执行。

## 版本与发布

- 本项目的 `VERSION` 与 `moon.mod` 版本是 Core 独立版本，不再由 Moder 主项目 `VERSION` 强绑。
- 发布构建包时应保留归档字节不变；更新 Core 时在宿主项目重新锁定摘要，不使用“最新版”前提。
- Host 运行时可用 `MODER_CORE_BIN` 指向本机二进制做开发覆盖；正式流程使用锁定构建包。
