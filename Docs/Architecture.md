# 目录与实现

LightAgent 是一个 Swift Package。`LightAgent` 负责菜单栏、浮窗和交互，`LightCore` 负责 OpenCode 协议与数据处理。对话会话和模型凭据由 OpenCode 管理。应用只在内存中保留当前对话视图、各会话草稿及翻译记录。

| 目录 | 职责 |
| --- | --- |
| [`Sources/LightAgent/App`](../Sources/LightAgent/App/) | 应用入口、全局快捷键、对话与翻译模式、模型偏好 |
| [`Sources/LightAgent/Panel`](../Sources/LightAgent/Panel/) | `NSPanel`、Liquid Glass、窗口尺寸、输入法、模型与思考等级 |
| [`Sources/LightAgent/Chat`](../Sources/LightAgent/Chat/) | 会话生命周期、历史列表、工具确认、表单与消息操作 |
| [`Sources/LightAgent/Translation`](../Sources/LightAgent/Translation/) | 选区读取、临时复制、翻译按钮、翻译历史与请求状态 |
| [`Sources/LightAgent/Transcript`](../Sources/LightAgent/Transcript/) | SwiftUI 与本地 `WKWebView` 之间的消息桥 |
| [`Sources/LightAgent/Resources`](../Sources/LightAgent/Resources/) | 应用图标、网页、Markdown、KaTeX 与字体 |
| [`Sources/LightCore/OpenCode`](../Sources/LightCore/OpenCode/) | 服务发现、工作目录、HTTP 请求、事件流、分支边界 |
| [`Sources/LightCore/Chat`](../Sources/LightCore/Chat/) | 会话、消息、交互数据和流式响应合并 |
| [`Sources/LightCore/Models`](../Sources/LightCore/Models/) | 模型标识、提供商和思考等级 |
| [`Sources/LightCore/Translation`](../Sources/LightCore/Translation/) | 本机语言判断、目标语言与翻译提示词 |
| [`Tests`](../Tests/) | Swift 核心、应用交互与网页渲染测试 |
| [`Packaging`](../Packaging/) · [`Scripts`](../Scripts/) | 应用元数据、构建安装和第三方资源校验 |

## 应用更新

[`AppUpdater`](../Sources/LightAgent/App/AppUpdater.swift) 在用户点击菜单时请求 [`UpdateRelease`](../Sources/LightAgent/App/UpdateRelease.swift) 查询 GitHub 最新正式版。下载地址由固定仓库、规范版本标签和本机架构拼出。下载和本机测试都由旧版 [`UpdatePackage`](../Sources/LightAgent/App/UpdatePackage.swift) 校验归档签名、代码签名、应用身份和版本。新包在应用所在目录内解压，通过 `renamex_np(RENAME_SWAP)` 同卷交换；菜单更新启动失败时再交换一次还原旧版。安装器不读私钥。

## 连接与项目归属

[`ServiceLocator`](../Sources/LightCore/OpenCode/Service.swift) 从 `$XDG_STATE_HOME/opencode/service.json` 读取本机服务注册信息，默认位置为 `~/.local/state/opencode/service.json`。只接受带端口的 HTTP 回环地址，拒绝重定向。服务缺失或未监听时，尝试通过本机可执行文件运行 `opencode service start`。随后读取 `/api/info`，确认服务主版本为 2。

[`Workspace`](../Sources/LightCore/OpenCode/Workspace.swift) 在用户的 `~/Library/Application Support/lightagent/` 创建工作目录，创建权限为 `0700`，拒绝将目录本身指向符号链接。目录不可用时报告错误。应用源码可以放在任何位置。

- 新会话：`POST /api/session` 显式传入 `location.directory`，核对返回的目录后再发消息。
- 模型列表：`GET /api/model` 传 `location[directory]`。打开其他项目会话时按它的目录重新加载模型。
- 历史记录：`GET /api/session` 默认按 `directory` 过滤。选择「全部项目」后省略这个条件。后续页使用服务返回的游标。

## 发送、恢复与分支

[`Conversation`](../Sources/LightAgent/Chat/Conversation.swift) 在主线程管理显示状态，[`OpenCodeClient`](../Sources/LightCore/OpenCode/OpenCodeClient.swift) 负责网络请求。发送时先生成消息 ID、插入用户消息，再提交到 `/api/session/{id}/prompt`。重复提交同一次失败的原文时复用 ID。载入历史或停止失败只重试相应操作。

小窗可见时监听 `/api/event`。[`Transcript`](../Sources/LightCore/Chat/Transcript.swift) 按消息 ID 和内容序号合并文本增量。切换会话时丢弃旧请求，收起窗口时断开事件流。重连和生成结束时重新读取消息及待处理队列，用服务的持久记录校准本地显示。

[`PromptFile`](../Sources/LightCore/Chat/PromptFile.swift) 在添加附件时读取内容。提交时向 `prompt` 传递文件名和 data URI，重试复用相同内容。历史只向 WebKit 传递名称和缩略图。编辑时向 OpenCode 重新请求该消息的附件数据，不读取历史路径。

[`Branching.swift`](../Sources/LightCore/OpenCode/Branching.swift) 分页查询用户消息。编辑重发前核对受影响的问题 ID、待处理队列和会话状态。在原会话调用 `revert/stage`，指定被编辑的问题 ID 和 `files: false`。下一条 `prompt` 被接受时提交历史变更；提交失败时检查并清除仍然匹配的暂存边界。

仅点击 Fork 时创建分支。OpenCode 的 `before` 参数不包含边界消息：

| 操作 | `POST /api/session/{id}/fork` 的请求体 |
| --- | --- |
| 从中间一轮 Fork | `{"before":"下一条问题 ID"}`，保留整个当前轮次 |
| 从最后一轮 Fork | `{}`，复制到当前末尾 |

客户端核对返回的来源会话、目录和边界。取消编辑不会创建分支。草稿按会话保留在内存中，退出应用后清除。

## Markdown、公式与复制

[`TranscriptView`](../Sources/LightAgent/Transcript/TranscriptView.swift) 向本地页面传递结构化参数。流式更新只传递发生变化的消息及后续部分，保留前面消息的 DOM 与选区。来自页面的编辑或分支动作必须匹配当前会话、用户消息 ID 和可操作状态。

[`markdown.js`](../Sources/LightAgent/Resources/Web/markdown.js) 在 Markdown 转义和强调规则之前识别数学定界符。KaTeX 在本地排版；无法渲染时展示源码。[`markdown-selection.js`](../Sources/LightAgent/Resources/Web/markdown-selection.js) 在复制时把 WebKit 选区映射回原文位置，保留链接、转义、表格、代码围栏和公式。公式的可见排版与辅助阅读层只计一次。整条复制直接取原文。

## 划词与翻译

跨应用划词先检查选区状态。用户明确请求翻译后，依次尝试辅助功能选区和受保护的临时复制。小窗内部直接查询当前输入框或网页选区。系统「服务」入口只读取该次服务请求的剪贴板。

[`Assistant`](../Sources/LightAgent/App/Assistant.swift) 在内存中管理翻译会话，列表首项是当前会话。划词、手动发送和系统「服务」共用这一项。切换模式、收起小窗和切换翻译会话都会保留草稿和未完成的请求。翻译模式下 `⌘ N` 新建会话，`⌘ K` 打开[翻译历史](../Sources/LightAgent/Translation/TranslationBrowser.swift)。退出应用后记录清除。

[`Translation`](../Sources/LightAgent/Translation/Translation.swift) 按发送顺序保存每条原文和对应的请求状态。请求完成后更新原来的位置，因此后发的译文先返回也不会错位。编辑、重试和更换目标语言会替换对应的条目。清空会话会取消其中的任务并清除草稿。

每次划词都在本机重新识别语言。`/api/experimental/generate/text` 只接收本次原文和要求保留公式、代码的提示词，不接收历史译文，也不创建 OpenCode 会话。首次请求遇到模型目录或生成权限暂时不同步时可重试一次。若 OpenCode 返回 `502 ECONNRESET`，翻译会延迟重试。每条翻译合计最多自动重试两次，沿用原文、模型和思考等级。超时或取消后不会自动重发。此策略不用于普通对话。
