# Changelog

本项目遵循 [Semantic Versioning](https://semver.org/)；每个版本通过 `vX.Y.Z` tag 与 GitHub Release 发布。

## [v0.1.0] - 2026-12-22

首个公开版本，提供可独立构建、发布与集成的 Moder Agent 内核。

### Added

- MoonBit Agent 内核：回合执行、上下文装配与压缩、工具循环、目标调度、后台任务、标题生成与子 Agent 任务。
- MBP v1 stdio NDJSON 协议服务端，覆盖 31 个方法与反向请求、15 个通知/取消事件与 18 个错误码。
- 工具与权限系统：内置文件、搜索、shell、待办、抓取与 Skill 工具，支持 Host 反向工具和交互审批。
- MCP stdio/HTTP 客户端、Skills 自动发现、Hooks 生命周期与审计。
- 事件溯源会话存储、JSONL 事件日志、会话分叉、文件检查点/回滚、附件校验与会话根目录锁。
- MBP v1 JSON Schema 与 11 份 golden fixtures。

### Build & Release

- GitHub Actions 三平台原生构建：`win32-x64`、`linux-x64`、`darwin-arm64`。
- 发布脚本生成平台清单、SHA-256 摘要与自检 `.tar.gz` 归档；构建路径改为解析 `moon build --output-json`。
- `v*` tag 自动创建 GitHub Release 并附加三平台归档与 `SHA256SUMS`。
- GitHub Pages 静态文档站点与项目 README、发布流程说明。

[v0.1.0]: https://github.com/fishlikewater/moder-core/releases/tag/v0.1.0
