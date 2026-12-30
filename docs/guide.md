# Codefolio for macOS 使用与构建手册

[返回项目首页](../README.md)

## 日常使用

- **从菜单栏取用片段**。输入标题、标签或代码，用 ↑ 和 ↓ 选择结果，按 → 预览。默认按 Return 复制当前子片段，按 ⌥ Return 在主窗口打开。临时记一条命令时，切到助手里的「创建」。可在「设置 → 助手 → 菜单栏图标」切换五款内置图标或选择本机图片。
- **查找和排列片段**。在中栏搜索正文，点放大镜旁的箭头可查看结果数量、切换排序或打开「资料库操作」。点右侧「＋」直接新建。默认在标题下显示文件夹和修改日期，可在「设置 → 通用」将分类切换为语言，开启预览或改用单行紧凑模式。
- **把相关代码放在一起**。在主窗口按 ⌘N 新建片段。例如，把一条请求的 `curl` 命令和 JSON 响应示例放在同一片段的两个标签页里。每个标签页可以单独设置语言、写备注和添加附件，Markdown 内容还可以边写边预览。
- **在独立窗口编辑**。双击中列的片段，或双击正文上方的标签页，直接打开对应内容。再次打开同一片段会回到已有窗口，主窗口和独立窗口共享修改。主窗口里右键点标签页可重命名，独立窗口里也可双击标签页重命名。
- **整理资料库**。用文件夹归档项目，用标签标记语言或用途。常用片段可以置顶，也可以按关键词建立智能分组。
- **从其他工具访问**。在「设置 → 集成」开启「允许启动器访问本机片段」，即可配置 Alfred 工作流、Raycast 脚本或 ZTools、uTools 插件。终端也可以用随应用提供的 `codefolio` 命令搜索和复制子片段。

## 片段助手

### 先用一行代码试试

1. 打开「设置 → 集成功能 → 片段助手 → 模型与权限…」。选择或添加连接，填写服务地址和所需凭据。点击「测试连接」仅读取模型目录，不会发送片段或调用推理。
2. 选择模型，点击「保存并设为默认」为当前资料库启用。在「权限范围」中勾选要排除的文件夹及其子目录。修改即时生效。
3. 在编辑器里选中 `let n = 4`，点工具栏星光图标或右键打开「片段助手」。选择「改写」，输入“把常量值改为 8”。未选择文本时会使用当前标签页的全部正文。
4. 确认目标地址、模型、要求和正文后再发送。选「解释」可阅读或复制说明。改写后先看差异，点「替换」会立即更新所选文字。未选择文字时会替换当前标签页的全部正文。名称、语言、备注和附件保持不变。
5. 想保留原文时，点「存为新标签页」会保留选区前后的代码，备注和附件留在原标签页。点「复制结果」只复制生成的文本。
6. 替换或新增标签页后，可在编辑器上方的提示里点「撤销」。若片段已被修改，旧的撤销操作会失效。

### 连接方式

| 类型 | 填写方法 |
| --- | --- |
| 本机 Ollama | 默认地址为 `http://127.0.0.1:11434`。先在本机准备好模型，核实服务不会把请求转发到不受信任的上游。 |
| 远端 Ollama | 可以填写 `http://nas.local:11434` 或 `https://nas.example.org/ollama`。保留代理路径，自动补齐 `/api/tags` 和 `/api/chat`。可选免密、Bearer 或自定义认证头。 |
| Ollama Cloud | 输入该服务的密钥，使用固定官方地址。 |
| ChatGPT 订阅 | 在系统浏览器中登录并授权使用套餐。仅登录账号不足以调用模型。账号与客户端需符合[官方接入条件](https://developers.openai.com/siwc/quickstart)。套餐不可用时会停止请求。 |
| OpenAI API | 使用独立 API 密钥。费用与订阅分开。 |
| 自定义接口 | 填写完整的 HTTP 或 HTTPS 地址，例如 `http://gateway.local:8080/v1`。选择 Chat Completions 或 Responses。可用 Bearer、专用请求头如 `X-API-Key`，或免密。服务不提供目录时可手填模型 ID。 |

远端 Ollama 和自定义接口都能直接使用 HTTP，无需额外开启。HTTP 会明文传输正文和所填密钥，请在可信网络使用。切换协议或地址后要重新输入密钥。

凭据保存在 macOS 钥匙串。勿把密钥放入地址、名称或模型 ID。连接配置、授权和排除范围不随资料库同步。保存的新标签页会像普通片段一样参与同步和备份。

发送前会尝试拦截常见密钥格式，仍需自行检查。没有选中的其他标签页、备注和附件不会被自动加入请求。取消会停止接收，服务端已经收到的请求仍可能计费。助手不自动重试、不执行返回代码，也不会自动切换到其他服务。可用「关闭生成」停用当前资料库的助手，或清除密钥、退出登录、移除连接。

## 插件与 Agent

在「设置 → 集成 → 管理插件」选择内置 **Agent**，查看权限并打开「启用插件」。可以在管理页试运行搜索与读取命令，或从「连接 Agent」复制 Codex 连接命令、MCP JSON 配置并添加到自己的客户端。Agent 默认关闭，授权独立于启动器开关。连接后可搜索当前资料库中的片段，再按返回的子片段 ID 读取正文。

同一页面支持安装本地插件、运行命令、停用和卸载。插件可以自带 JavaScript 命令实现。开发约定和可直接运行的示例见[插件开发说明](../plugins/README.md)。

## 构建与运行

应用使用 SwiftUI 和 AppKit，支持搭载 Intel 或 Apple 芯片、运行 macOS 14 及以上版本的 Mac。从源码运行需要安装完整的 Xcode。在仓库根目录执行以下命令，脚本会构建并打开应用。

```sh
./script/build_and_run.sh
```

使用 `./script/build_and_run.sh --build` 只构建应用。默认生成包含 x86_64 和 arm64 的通用应用 `dist/Codefolio.app`。使用不同的 Xcode 安装时，可通过 `DEVELOPER_DIR` 指定位置。

## 资料库与同步

在「设置 → 同步」可以查看本机资料库的位置，也可以连接 WebDAV 或独立的 Codefolio 服务。WebDAV 支持 HTTP 和 HTTPS。首次连接新的服务器根地址时，应用默认使用 `/Codefolio/` 子目录。填写带路径的地址时，直接使用指定目录。

本机工作资料库是一个 SQLite 文件，默认位于 `~/Library/Application Support/Codefolio Native/main.codefoliodb`。片段、子片段、标签、待同步操作和附件都保存在文件中。附件按原始字节存储，相同内容只占一份。首次打开旧版时，应用会在原 JSON 旁创建新资料库，回读核对所有条目、附件和同步状态，并保留原文件。

在资料库菜单选择「导入资料库备份」可预览与合并。要替换整库，打开「设置 → 高级 → 浏览与恢复」。支持 SnippetsLab 2.6 的备份文件夹、Finder 压缩的 ZIP 和能访问原件的 `library.json`。预览会列出无法转换的项目，未关联片段的附件会各自恢复为独立片段。附件缺失或校验失败时会中止导入。

可以双击 `.codefoliodb`，或在「设置 → 同步 → 打开资料库」切换资料库。在另一台 Mac 打开复制过来的文件后，在同步设置里重新连接即可继续同步。需要制作可恢复的备份时，在「设置 → 高级」点「立即备份」，生成的 `.codefoliolibrary` 含原始附件，可在该页面恢复。

WebDAV 在同步目录中保存 `codefolio-library.codefoliolibrary`，使用与备份相同的归档格式。下载后可以直接预览并合并导入，也可以在「浏览与恢复」里恢复整库。包内按内容去重保存附件原件。

迁移旧目录时，先暂停连接该目录的所有设备，将它们全部升级到支持归档格式的版本。在一台设备上恢复同步，等首次同步成功后再开启其他设备的同步。首次迁移会从 `codefolio-library-v1.json` 读取条目、版本及操作记录并创建归档，旧 JSON 会保留在原处。如果旧客户端之后又写入 JSON，新版会暂停同步。请保留两份文件，核对并合并旧客户端新增的修改，再将旧 JSON 移出同步目录并恢复同步。

## 版本更新

首次安装默认从 GitHub 的 `ly-wo/codefolio-macos` 检查更新。可在「设置 → 高级 → 版本更新」更换来源或关闭自动检查，升级时沿用已保存的设置。仓库地址指向正式 Release。发布者上传签名的 `codefolio-update.json` 和对应的 ZIP 安装包。

| 来源 | 填写方式 |
| --- | --- |
| GitHub Release | `owner/repository`、HTTPS 仓库或 Release 地址。私有仓库开启「私有仓库」，填写有该仓库 Contents 读取权限的令牌。令牌存入钥匙串 |
| Gitea / Forgejo Release | HTTPS 仓库或 Release 地址。可以通过 Tea 发布这两个附件 |
| GitLab Release | HTTPS 项目或 Release 地址。为清单配置 `direct_asset_path=/codefolio-update.json`，安装包链接须与签名时填写的 HTTPS 地址一致 |
| 自定义链接 | 签名清单的 HTTPS 地址，以 `.json` 结尾。原有 Sparkle 更新源也可继续使用 |

发布工具读取 app 的版本、构建号、最低系统和架构，打包并用 Sparkle Ed25519 密钥签名。下面的命令仅在本地生成待上传文件，ZIP 地址应替换成该次 Release 的实际下载地址，输出目录应为新目录。

```sh
./script/build_and_run.sh --build
swift run codefolio-release dist/Codefolio.app \
  https://github.com/ly-wo/codefolio-macos/releases/download/v2.10.3/Codefolio-macOS-universal.zip \
  dist/release-2.10.3
```

默认使用钥匙串账户 `app.codefolio.native.mac`，可用 `SPARKLE_KEY_ACCOUNT` 指定现有账户，或用 `SPARKLE_KEY_FILE` 指定受保护的密钥文件。公钥必须与应用内置公钥一致。仅在需要让 2.7 及更早的客户端通过原更新源升级时，追加 `--legacy`，将额外生成的签名 `appcast.xml` 一起发布。GitLab 的旧清单还需配置 `direct_asset_path=/appcast.xml`。2.8 起客户端可直接读取 JSON，并在本机向 Sparkle 提供可独立验签的清单。

## 测试

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test
```

WebDAV 集成测试需要可写测试目录，以及 `CODEFOLIO_WEBDAV_TEST_URL`、`CODEFOLIO_WEBDAV_TEST_PASSWORD` 环境变量。测试服务器使用用户名 `codefolio-test`。独立同步服务测试读取 `CODEFOLIO_TEST_URL` 和 `CODEFOLIO_TEST_KEY`，需要预置兼容性测试数据。
