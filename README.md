# LightAgent

按 **⌥ 空格**，在当前应用上方打开 AI 小窗。再按一次收起。LightAgent 是一个使用原生 Liquid Glass 的 macOS 菜单栏应用，直接复用本机 OpenCode 的模型、登录状态和会话。

<img src="Docs/Images/overview.png" alt="LightAgent 半透明置顶小窗，显示 GPT-6 Luna 对「你是谁」的回答" width="588">

## 安装

需要 **macOS 26 或更高版本**、完整的 **Xcode 26**（Swift 6.2 或更高版本）以及已配置可用模型的 [OpenCode 2](https://opencode.ai/)。本项目已在 OpenCode 2.6.3 上验证。先打开 OpenCode，确认能正常对话。

下载或克隆源码，进入包含 `Package.swift` 的目录。升级前先从菜单栏退出旧版 LightAgent，然后运行：

```sh
./Scripts/build-app.sh --install
open "$HOME/Applications/LightAgent.app"
```

应用安装在 `~/Applications/LightAgent.app`。去掉 `--install` 可只打包到 `dist/LightAgent.app`。Markdown、公式和字体资源已随源码提供，构建无需 npm。默认使用本机临时签名，更新后 macOS 可能要求重新授权辅助功能。

> **工具权限**：LightAgent 创建的普通对话默认允许 Agent 执行命令、读写文件和调用工具。需要逐次确认时，在发送前取消菜单栏的「允许 Agent 自动使用工具」。独立工作目录只用于组织会话和文件，工具仍能访问当前用户有权访问的其他路径。详见[权限与隐私](SECURITY.md)。

## 快捷键

| 快捷键 | 操作 |
| --- | --- |
| **⌥ 空格** | 全局显示或收起小窗 |
| **⌥ ⇧ 空格** | 全局翻译选中文字 |
| `Return` / `⇧ Return` | 发送 / 换行 |
| `⌘ C` | 复制选中内容的 Markdown 源码 |
| `⌘ T` | 在对话和翻译间切换，分别保留草稿 |
| `⌘ K` / `⌘ N` | 打开历史会话 / 新对话 |
| `⌘ ⇧ P` | 固定或取消置顶 |
| `Esc` | 关闭弹出菜单、取消编辑或收起小窗 |
| `⌘ W` / `⌘ Q` | 收起小窗 / 退出应用 |

小窗默认置顶。点右上角的图钉取消置顶后，点击窗口外即可收起。按住左上角的图标、标题或顶栏空白处可拖动，拖动边缘可调整大小。输入中文时，开始组字就会隐藏输入提示，候选词显示期间回车交给输入法处理。

## 对话与分支

<img src="Docs/Images/chat.png" alt="GPT-6 Luna 用极坐标推导高斯积分，问题下方有复制、编辑和 Fork 按钮" width="588">

新对话优先使用 **GPT-6 Luna · 无思考**。没有 Luna 时使用 OpenCode 的默认对话模型或首个可用模型。点击输入框下方的模型名可搜索提供商和模型，旁边的菜单可选该模型支持的思考等级。对话与翻译分别记住选择。打开已有会话时沿用该会话的模型。

**会话放在哪里？** 首次发送时，LightAgent 在 `~/Library/Application Support/lightagent/` 下创建 OpenCode 会话。菜单栏的「打开 lightagent 工作目录」可在访达中打开该目录。`⌘ K` 默认只列出这个目录的会话。要找升级前的对话或其他项目，点左上角的 **lightagent → 全部项目**。旧会话和分支沿用原项目目录。搜索、重命名、归档和恢复都直接操作 OpenCode 会话。

每条已发送的问题下方，从左到右有三个操作：

| 操作 | 结果 |
| --- | --- |
| 复制 | 复制整条消息的原始 Markdown。助手回复下方也有这个按钮。 |
| 编辑 | 把问题原文放回输入框。发送时从该问题**之前**创建分支并提交修改；按 `Esc` 取消，恢复之前的草稿。 |
| Fork | 保留该问题及其完整回复，从**这一轮之后**创建分支并打开，等待你继续提问。 |

例如已有三轮问答，编辑第二问并发送，新分支包含第一轮和修改后的第二问；直接 Fork 第二问，新分支保留前两轮。两种操作都保留原会话。生成期间暂时不能编辑或 Fork。带文件、Agent 或技能引用的消息可 Fork，编辑请在 OpenCode 中完成。

收起小窗不会中断回复。要结束当前生成，点输入框右下角的停止按钮。

### 复制 Markdown 与公式

在问题、回复或译文中拖选文字，按 `⌘ C` 或用右键菜单拷贝。选中加粗的「积分」，粘贴得到 `**积分**`；选中公式会保留原来的 LaTeX 定界符。可以跨段、跨消息选择。选中部分代码会保留代码围栏；只想要代码内容时点「复制代码」。复制结果是纯文本，粘贴到支持 Markdown 的编辑器即可重新排版。

公式由本机 KaTeX 渲染，支持 `$…$`、`\(…\)`、`$$…$$`、`\[…\]`、常用多行环境和 `math` 代码块。宽公式可横向滚动；双击公式单独复制 LaTeX 表达式。无法解析的公式显示源码。[查看深色模式](Docs/Images/dark.png)。

## 划词翻译

<img src="Docs/Images/translate.png" alt="划词翻译将圆面积的英文说明译成中文，原文和译文都保留了排版好的公式" width="588">

1. 在「系统设置 → 隐私与安全性 → 辅助功能」中启用 **LightAgent**。菜单栏的「开启跨应用划词翻译…」可直达设置。若应用没有出现在列表中，用 `+` 添加 `~/Applications/LightAgent.app`。在小窗内划词或手动输入无需此权限。
2. 在其他应用拖选文字后，点指针旁的「翻译」，或按 **⌥ ⇧ 空格**。只想用快捷键时，在菜单栏关闭「划词后显示翻译按钮」。
3. **选中的原文会直接发出**，显示在上方气泡中，译文在下方。输入框留给下一段文字；已有的其他草稿会保留。长原文可展开。点原文下方的铅笔可修改并重译。

每次划词都会在本机重新识别语言：中文译成英文，英文和其他语言译成简体中文。若短词或混排内容识别有误，可点顶栏的翻译方向手动切换目标语言。翻译默认使用 `openai/gpt-6-luna` 的 `none` 等级，调用 OpenCode 的单次生成接口，只显示最近一组原文和译文，不创建会话。

## 常见问题

- **无法连接或没有模型**：确认本机 OpenCode 2 已登录并能使用模型，点菜单栏「重新连接并刷新模型」。如果当前提供商没有 Luna，在翻译页选择可用模型。连接方式见[开发说明](Docs/Architecture.md)。
- **快捷键被占用**：释放其他应用中的同一快捷键，然后点菜单栏「重新注册快捷键」。
- **划词读不到内容**：检查辅助功能权限。原应用若不提供选区，LightAgent 会在你请求翻译后尝试一次复制并恢复剪贴板。密码框、安全输入和禁止复制的内容可能无法读取。也可使用应用菜单的「服务 → 用 LightAgent 翻译」，或 `⌘ T` 后手动粘贴。
- **窗口位置不合适**：在菜单栏选择「重置窗口位置和大小」。若希望开机启动，在「系统设置 → 通用 → 登录项与扩展」里添加应用。

## 开发与许可

[贡献指南与测试](CONTRIBUTING.md) · [目录与实现](Docs/Architecture.md) · [权限与隐私](SECURITY.md) · [更新记录](CHANGELOG.md)

LightAgent 采用 [MIT 许可](LICENSE)。[KaTeX](Sources/LightAgent/Resources/Web/vendor/katex-LICENSE.txt)、[字体](Sources/LightAgent/Resources/Web/vendor/fonts/OFL.txt)、[markdown-it](Sources/LightAgent/Resources/Web/vendor/markdown-it-LICENSE.txt) 和[相关依赖](Sources/LightAgent/Resources/Web/vendor/markdown-it-dependencies.txt) 各自保留原有许可。
