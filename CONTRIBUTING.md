# 参与 LightAgent 开发

## 开发环境

使用 macOS 26+、完整的 Xcode 26（Swift 6.2+）和 Node.js 22+。`swift test` 使用 Swift Testing，网页部分使用 Node 内置测试运行器。默认测试使用模拟的 OpenCode 服务和独立的偏好设置，无需登录、模型额度或辅助功能权限。

在仓库根目录运行：

```sh
swift format lint --strict --recursive Package.swift Sources Tests
swift test -Xswiftc -warnings-as-errors
node --test Tests/Web/*.test.cjs
./Scripts/build-app.sh
```

构建产物为 `dist/LightAgent.app`。退出其他 LightAgent 实例后，运行 `open dist/LightAgent.app`。如果 `xcrun` 找不到 `actool`，请在 Xcode 的 Settings → Locations → Command Line Tools 中选择完整的 Xcode 安装。

## 写代码与提交

1. 从 `main` 建立分支。先用最小样例说明问题，优先在[对应模块](Docs/Architecture.md)补回归测试。
2. Swift 代码遵循 [`.swift-format`](.swift-format)，其他文件遵循 [`.editorconfig`](.editorconfig)。可用 `swift format format --in-place --recursive Package.swift Sources Tests` 统一格式。保持每次改动集中，避免同时重排无关文件。
3. 运行上面的四项检查和 `git diff --check`。修改面板、快捷键或 WebKit 时再运行桌面测试。涉及 OpenCode 行为时，请写清验证使用的服务版本。
4. 提交说明应包括用户能观察到的变化、复现方式和测试结果。界面截图只使用虚构对话。请勿提交本机目录、真实会话、认证信息、签名材料、`.build/` 或 `dist/`。

## 可选测试

### 桌面与 WebKit

在已登录图形桌面的 Mac 上先退出 LightAgent，释放 `⌥ 空格` 和 `⌥ ⇧ 空格`。测试会短暂打开小窗，使用模拟会话、进程内快捷键事件和独立剪贴板。

```sh
LIGHTAGENT_DESKTOP=1 swift test --filter DesktopTests
```

如需截图，加上 `LIGHTAGENT_SCREENSHOTS`。测试只截取自身窗口，附带四角透明度检查。更新文档图片前，逐张检查内容和元数据。

```sh
LIGHTAGENT_DESKTOP=1 LIGHTAGENT_SCREENSHOTS="$PWD/.build/previews" \
  swift test --filter DesktopTests
```

### 真实 OpenCode

启动本机 OpenCode 2，确认已配置 `openai/gpt-6-luna` 和 `none` 等级。下列测试会在 `lightagent` 工作目录创建临时会话，结束时核对会话标识及来源后删除。完整测试会提交真实请求并消耗额度，仅在受信任的本机环境中运行。

```sh
# 只检查权限策略，不执行工具或生成文本
LIGHTAGENT_LIVE=1 swift test --filter LiveTests/toolPermissions

# 包含上述测试、多轮对话、历史记录、Fork、编辑重发和双向翻译
LIGHTAGENT_LIVE=1 swift test --filter LiveTests
```

CI 只运行默认测试和打包检查。不要向外部贡献的工作流提供模型凭据或签名密钥。

## 离线资源

渲染资源放在 [`Sources/LightAgent/Resources/Web/vendor`](Sources/LightAgent/Resources/Web/vendor/)。正常开发无需下载依赖。更新时使用 Python 3.9+，在 [`Scripts/vendor.py`](Scripts/vendor.py) 中核对版本、npm 的 `dist.integrity`、浏览器构建所含依赖和字体许可，再运行：

```sh
python3 Scripts/vendor.py
python3 Scripts/vendor.py --check
node --test Tests/Web/*.test.cjs
```

脚本会访问 npm 和 SPDX 的许可仓库。`--check` 重新下载并按字节比较文件，报告多余、缺失或变动的资源。不要手改压缩后的 JavaScript、CSS 或字体。

## 打包

`./Scripts/build-app.sh` 只打包到 `dist/`，默认使用临时签名，可用 `CODE_SIGN_IDENTITY` 指定钥匙串身份。不要把临时签名产物覆盖到已安装的应用。

首次安装使用 `./Scripts/build-app.sh --install`。之后**本机试用改动统一执行 `./Scripts/update.sh`**。脚本先构建更新包，用已安装的 LightAgent 验证，再退出旧进程、安装并重新启动。允许同版本测试，拒绝降级。签名工具 [rcodesign 0.29.0](https://github.com/indygreg/apple-platform-rs/releases/tag/apple-codesign%2F0.29.0) 在首次使用时按固定 SHA-256 校验。签名身份的存储和备份见 [SECURITY.md](SECURITY.md)。

### 发布更新

1. 递增 [`Packaging/Info.plist`](Packaging/Info.plist) 中的三段版本号和整数构建号，更新 `CHANGELOG.md`。在持有原签名身份的机器上测试后，将对应提交推送到 `main`。
2. 执行 `./Scripts/build-app.sh --package`，生成 `dist/LightAgent-macOS-arm64.zip` 和同名 `.zip.sig`。Intel 版的架构名为 `x86_64`。发布前可用 `"$HOME/Applications/LightAgent.app/Contents/MacOS/LightAgent" --verify-update "$PWD/dist/LightAgent-macOS-$(uname -m).zip"` 检查签名和版本。
3. 在 GitHub Releases 创建标签为 `v主版本.次版本.修订号` 的正式版，把 ZIP 和对应的 `.sig` 一同上传，保持文件名不变。将其标为 Latest。草稿、预发布和单独的源码提交不会触发更新。
