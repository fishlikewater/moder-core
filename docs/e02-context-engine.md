# E02 Context Engine 2.0：分层预算与计数

E02 让 Context Engine 在既有 `usage/updated.context`、`session/get.context`、
`session/compact` 成功结果和 `summary` 事件中，解释已知窗口、最近一次 Provider
实测、实测后的增量估算和下一次请求可用预算，并按模型计数档位、图片分辨率与
`detail` 改进估算。

本期没有新增 RPC 或事件方法，不修改 `mbp/1`、版本号、权限、会话文件格式或
发布流程。所有新增协议字段均为可选；旧 Host 可继续只读取旧字段，旧 golden
fixtures 与已发布 v0.1.10 Core 仍可解析和互通。

## 四层口径

`contextBudget` 的旧字段 `windowTokens`、`effectiveWindowTokens`、`usedTokens`、
`remainingTokens`、`imageTokens`、`estimated` 和 `source` 保持原义。新增字段把
记账拆成以下四层：

| 层 | 字段 | 口径 |
| --- | --- | --- |
| 已知窗口 | `windowTokens`、`effectiveWindowTokens`、`reservedOutputTokens`、`windowSource` | 窗口来自模型配置 `contextWindow`；有效窗口为窗口减去配置的 `maxOutput`，不小于 0。`contextWindow` 未配置或为 0 时 `windowSource=unknown`，不伪造窗口。 |
| 上次实测 | `measurementSource`、`measurementProviderId`、`measurementModelId`、`measurementModel`、`measuredPromptTokens`、`calibrationDeltaTokens` | 只有完整 Provider usage 才建立锚点，并绑定 `providerId/modelId`。`measurementSource` 为 `provider-usage`、`none` 或 `stale`。 |
| 增量估算 | `estimatedPromptTokens`、`incrementalTokens`、`counterProfile`、`counterSource` | `estimatedPromptTokens` 是当前 system、tool、history、image 的本地估算总和；`incrementalTokens = max(0, estimatedPromptTokens - 锚点时的本地估算)`。 |
| 下次可用预算 | `nextRequestBudgetTokens`、`accountingComplete` | 仅在窗口已知且账本完整时等于 `remainingTokens = max(0, effectiveWindowTokens - usedTokens)`；否则为 0，不能把缺测当成预算充足。 |

`snapshotProviderId` 与 `snapshotModelId` 记录这份预算快照归属的结构化
`providerId/modelId` 对，新生成的快照总会写出；`snapshotModel` 只是供旧 Host
展示的兼容字段，不能反向解析出归属。它独立于只表示完整 Provider 实测锚点的
`measurementProviderId` / `measurementModelId` / `measurementModel`：压缩提交后
实测锚点被清空（`measurementProviderId=""`、`measurementModelId=""`、
`measurementModel=""`、`measurementSource=none`），但压缩后的本地估算仍保留
`snapshotProviderId` / `snapshotModelId`，所以切换到其他模型时不能把这份纯估算
当成新模型的完整账本。
所有模型切换、窗口重投影和压缩基线判断都按完整 `(providerId, modelId)` 对比较，
不依赖 `/` 拼接出的展示字符串；因此 `provider="p/a", model="m"` 与
`provider="p", model="a/m"` 即使展示值同为 `p/a/m`，也不会共享实测或压缩快照。
旧帧缺少四个结构化字段仍可解析：只有当前 Provider/模型 ID 都不含 `/` 且旧展示值
唯一对应时，才可用非空 `snapshotModel`（缺失时回退非空 `measurementModel`）作为
归属兼容；含 `/` 的旧展示值无法证明归属，或没有可证明归属的纯估算快照，均按
`stale` 处理，不猜测模型身份。

有完整 Provider 锚点时，`usedTokens = measuredPromptTokens + incrementalTokens`，
`calibrationDeltaTokens = measuredPromptTokens - 锚点时的本地估算`；增量大于 0
时 `estimated=true`，再次收到完整 Provider usage 后重新锚定并将增量归零。
没有锚点时 `usedTokens = estimatedPromptTokens`、`measurementSource=none`、
`estimated=true`。

`accountingComplete=false` 表示账本缺测或已被模型切换/失败置为 stale。此时
`usedTokens`、`remainingTokens`、`incrementalTokens` 与
`nextRequestBudgetTokens` 归零，`source=unknown`、`estimated=true`；
`measurementSource=stale` 时保留旧快照的结构化归属对；有旧实测锚点时同时保留
`measurementProviderId`、`measurementModelId`、`measurementModel`、
`measuredPromptTokens` 和 `calibrationDeltaTokens` 供核对；压缩后的纯估算转为
`stale` 时测量对为空，但原快照归属对仍保留。旧实测不参与当前预算。
`measurementSource=none` 表示从未完成实测，测量对为空。

旧 `source` 仍只使用 `unknown`、`core-estimate`、`provider-usage`：
窗口未知时为 `unknown`；纯本地估算为 `core-estimate`；有完整 Provider 锚点且
窗口已知时为 `provider-usage`。`usage/updated.usageComplete=false`、缺少 usage
或模型/Provider 身份不匹配都不会冒充实测；缺失或不完整 usage 会使旧锚点失效。

## 模型计数档位

`config/providers/set` 的 `models[]` 可声明可选 `tokenCounter`：

- `generic-v1`：通用回退档位；省略时的缺省值，`counterSource=generic-fallback`。
- `compact-v1`：假设较大词表，估算最疏。
- `dense-v1`：假设较小或多语词表，估算最密。

显式配置时 `counterSource=model-profile`；未知值或非字符串在配置阶段返回
`invalid_params`，不会静默降级。三者仅改变确定性本地估算，不是任何厂商的精确
tokenizer：

计数按 Unicode 字符分类累计整数权重，再将总和除以 8 并向上取整。CJK/全角
字符、ASCII 字母数字、代码/JSON 的 ASCII 标点、空白及其他字符分别计权：

| 档位 | CJK/全角 | ASCII 字母数字 | ASCII 标点 | 空白/其他 |
| --- | ---: | ---: | ---: | ---: |
| `generic-v1` | 8 | 2 | 5 | 1 |
| `compact-v1` | 6 | 1 | 4 | 1 |
| `dense-v1` | 10 | 3 | 6 | 1 |

系统提示词与工具定义使用当前档位；消息正文以去掉附件元数据后的 JSON 估算。
中文、代码和 JSON 因此会有可复现的不同成本；档位只解释估算偏差，不能宣称与
供应商账单或真实 tokenizer 完全一致。Provider 返回的完整 usage 是唯一实测来源。

缓存字段 `cacheReadTokens`、`cacheWriteTokens` 按 Provider 原值记录，但逻辑
上下文占用不会因缓存命中而减少。OpenAI Chat/Responses 的逻辑输入取
`input_tokens`（缓存字段不重复相加）；Anthropic 按 `input_tokens +
cache_read_tokens + cache_write_tokens` 计算。缓存读写改变成本与延迟，不改变
本次请求携带的逻辑上下文。

## 图片分辨率与 detail

`turn/start.input.attachments[]` 和 `turn/edit`、`turn/retry` 的附件可声明可选
`detail`：`auto`、`low` 或 `high`；省略为 `auto`，其他值在受理前返回
`invalid_params`。附件仍受工作区、常规文件、最多 16 个和合计 8 MiB 的既有
校验约束。

Core 在文件校验通过后读取图片文件头，解析 PNG、JPEG、GIF、WebP 的真实像素
宽高，并把 `width`、`height` 随附件元数据持久化到会话事件；不信任或采纳 Host
自报的宽高。JPEG 只在有界头部范围内扫描；截断、损坏、未知格式或超界尺寸解析
失败时记录 0，不伪造尺寸。为兼容旧帧，`auto`、0 宽高以及缺失的新字段保持省略，
图片 Base64 仍不写入事件或日志。

有有效宽高时，图片 token 按当前模型档位、分辨率和有效 detail 计算：

- 低档位基准 `low` 对 `generic-v1`、`compact-v1`、`dense-v1` 分别为 256、192、
  320；`high` 每图块成本分别为 170、144、204，总量限制在 4096 以内。
- `high` 先将最长边限制到 2048、最短边限制到 768，再按 512 像素图块向上取整；
  `auto` 在最长边达到 1024 或最短边达到 768 时按 `high`，否则按 `low`。
- 无法解析宽高时回退到有界字节估算：
  `clamp(ceil(sizeBytes / 2048), 256, 4096)`，`sizeBytes` 缺失时为 256。

`imageAccountingSource` 显式标明 `resolution-detail`、`bytes-fallback`、`mixed`
或 `none`；只要存在图片，`imageTokensEstimated=true`，因为分辨率/detail 公式
仍是近似值。图片元数据不重复计入文本历史 token。

仅向 OpenAI 协议发送实际 detail：OpenAI Chat Completions 放在
`image_url.detail`，OpenAI Responses 放在图片块顶层 `detail`；`auto` 省略字段
以保持旧请求形态。Anthropic 协议不支持该字段，Core 不发送 `detail`，并且始终
按 `auto` 语义估算图片成本。

## 回合、模型切换与压缩

回合内的 `ContextTracker` 在每步生成 `usage/updated.context`。完整 Provider
usage 到达后重锚定；工具调用、工具结果和后续助手消息只作为锚点后的增量估算。
取消、失败、超时或缺失 usage 时不建立锚点，已有锚点会转为 stale，最终上下文
保持 `accountingComplete=false`，不会被当成完整实测。

现有上下文策略阈值 70% / 85% / 100% 不变，但使用当前模型档位的估算结果。
`accountingComplete=false` 时不触发自动压缩，决策原因为
`context_accounting_incomplete`；未知窗口继续报告 `context_window_unknown`。

手动或自动压缩只在摘要成功提交后写入成功结果与 `summary` 事件：

- `session/compact` 的成功 `result` 与对应 `summary` 事件携带同一个可选
  `context`，其中包含压缩后的本地估算、重置后的实测状态（`measurementSource=none`
  或无法建立完整基线时的 `accountingComplete=false`）以及压缩前后 token。
- `compressionBeforeTokens`、`compressionAfterTokens`、`compressionSavingsTokens`
  统一使用当前模型的本地估算口径，节省量为 `max(0, before - after)`，不与
  Provider 实测混算；`usage/updated` 仍保留 Provider 原始累计用量。
- 空摘要、Provider 失败或被取消的压缩不会提交 `summary` 或成功 `context`，
  不会泄漏虚假的压缩节省；失败/取消路径的用量仍按既有 `usageComplete` 语义
  记录。
- 压缩提交后，下一回合与 `session/get` 以 `summary` 或后续 `usage/updated`
  的最新快照为准，不发送已丢弃的旧历史。

`session/get` 从最新的 `usage/updated` 或 `summary` 读取 context，并按当前会话
模型配置投影，不直接复用历史窗口值。窗口、输出预留和计数档位变化时会重新判断：

- 同一 `snapshotModel` 且计数档位一致时，保留完整 Provider 实测或压缩后的纯估算，
  只用当前 `contextWindow`/`maxOutput` 重算 `effectiveWindowTokens`、`remainingTokens`
  与 `nextRequestBudgetTokens`；窗口变为未知时保留估算或实测的逻辑用量，但剩余量
  归零且 `source=unknown`。
- `snapshotModel` 与当前 Provider/模型不匹配、计数档位变化或当前模型配置不可用时，
  旧快照被标为 `measurementSource=stale`、`source=unknown`、
  `accountingComplete=false`，`usedTokens`/`remainingTokens`/`nextRequestBudgetTokens`
  归零，不沿用旧模型或旧档位的预算；下一回合按当前模型和档位重建。
- 压缩后的纯估算虽然 `measurementModel=""`、`measurementSource=none`，仍携带原
  `snapshotModel`；切换到同档位模型也必须转为 `stale`，不会把旧压缩估算算作新模型预算。

未知窗口始终 `windowSource=unknown`、`source=unknown`、剩余量为 0。

## 复跑与解释边界

Node 要求 `>=24`。真实 native 验收脚本加载已构建的 TypeScript SDK，因此先构建
当前平台包与 SDK：

```powershell
node scripts/generate-mbp.mjs --check
moon check --target native --deny-warn
moon test --target native --no-parallelize
node scripts/build.mjs --json
npm --prefix sdk/typescript ci
npm --prefix sdk/typescript run typecheck
npm --prefix sdk/typescript test
node --test scripts/test/context-engine.test.mjs scripts/test/generate-mbp.test.mjs
```

`scripts/test/context-engine.test.mjs` 对 `dist/<platform>-<arch>/moder-core[.exe]`
执行真实 CLI 和本地环回 Provider 场景，缺少二进制会显式失败而不是跳过。固定
场景覆盖 `text-profiles`、`image-detail`、`model-switch-unknown`、`cache-hit`、
`tool-turn-incremental`、`manual-compaction`、`config-reconfigure`、
`post-compaction-switch`、`identity-collision`，并核对实际发出的请求帧、Providers
usage、`usage/updated`、`session/get`、`session/compact` 与 `summary` 的字段关系。
测试还验证非法 `tokenCounter`、非法 `detail`、损坏图片字节回退和旧字段兼容。

三平台 Build 在打包和 SDK 验证后运行 `node --test
scripts/test/context-engine.test.mjs`，不改发布作业条件，不创建 tag 或 Release。
该验收使用离线环回 Provider，只证明 Core 的确定性记账、协议与兼容行为，不代表
真实模型性能、厂商精确 token 数或供应商缓存收益。
