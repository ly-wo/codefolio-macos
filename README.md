# Codefolio for macOS

Codefolio 是一款 macOS 原生代码片段管理器。把反复用到的命令、配置和示例代码保存在本机，需要时从菜单栏搜出来，按回车复制。资料库可以离线使用，也可以通过 WebDAV 在设备间同步。

## 日常使用

- **从菜单栏取用片段**。输入标题、标签或代码，用 ↑ 和 ↓ 选择结果，按 → 预览。默认按 Return 复制当前子片段，按 ⌥ Return 在主窗口打开。临时记一条命令时，点助手里的「速记」。
- **把相关代码放在一起**。在主窗口按 ⌘N 新建片段。例如，把一条请求的 `curl` 命令和 JSON 响应示例放在同一片段的两个标签页里。每个标签页可以单独设置语言、写备注和添加附件，Markdown 内容还可以边写边预览。
- **整理资料库**。用文件夹归档项目，用标签标记语言或用途。常用片段可以置顶，也可以按关键词建立智能分组。
- **从其他工具访问**。在「设置 → 集成」开启「允许启动器访问本机片段」，即可配置 Alfred 工作流、Raycast 脚本或 ZTools、uTools 插件。终端也可以用随应用提供的 `codefolio` 命令搜索和复制子片段。

## 构建与运行

应用使用 SwiftUI 和 AppKit，支持 macOS 14 及以上版本。从源码运行需要安装完整的 Xcode。在仓库根目录执行以下命令，脚本会构建并打开应用。

```sh
./script/build_and_run.sh
```

使用 `./script/build_and_run.sh --build` 只构建应用。默认输出为 `dist/Codefolio.app`。使用不同的 Xcode 安装时，可通过 `DEVELOPER_DIR` 指定位置。

## 资料库与同步

在「设置 → 同步」可以查看本机资料库的位置，也可以连接 WebDAV 或独立的 Codefolio 服务。WebDAV 支持 HTTP 和 HTTPS。首次连接新的服务器根地址时，应用默认使用 `/Codefolio/` 子目录。填写带路径的地址时，直接使用指定目录。

要把资料库和附件一起带走，在「设置 → 高级」点「立即备份」。生成的 `.codefoliolibrary` 文件包含片段正文和原始附件，可以在同一页面选择备份并恢复。

## 测试

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test
```

WebDAV 集成测试需要可写测试目录，以及 `CODEFOLIO_WEBDAV_TEST_URL`、`CODEFOLIO_WEBDAV_TEST_PASSWORD` 环境变量。测试服务器使用用户名 `codefolio-test`。独立同步服务测试读取 `CODEFOLIO_TEST_URL` 和 `CODEFOLIO_TEST_KEY`，需要预置兼容性测试数据。
