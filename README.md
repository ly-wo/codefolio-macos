# Codefolio for macOS

Codefolio 是使用 SwiftUI 和 AppKit 构建的原生片段管理器。主窗口用于编辑和整理资料库，菜单栏助手支持搜索、预览和复制片段。最低支持 macOS 14。

## 构建与运行

使用安装了完整 Xcode 的 Mac。在仓库根目录运行以下命令。

```sh
./script/build_and_run.sh
```

使用 `./script/build_and_run.sh --build` 只构建应用。默认输出为 `dist/Codefolio.app`。使用不同的 Xcode 安装时，可通过 `DEVELOPER_DIR` 指定位置。

## 资料库与同步

在「设置 → 同步」配置 WebDAV 或 Codefolio 服务。WebDAV 支持 HTTP 和 HTTPS。新的根地址默认使用 `/Codefolio/`，带路径的地址直接使用指定目录。在「设置 → 高级」可创建和恢复包含附件的 `.codefoliolibrary` 备份。

## 测试

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test
```

WebDAV 集成测试需要可写测试目录，以及 `CODEFOLIO_WEBDAV_TEST_URL`、`CODEFOLIO_WEBDAV_TEST_PASSWORD` 环境变量。测试服务器使用用户名 `codefolio-test`。独立同步服务测试读取 `CODEFOLIO_TEST_URL` 和 `CODEFOLIO_TEST_KEY`，需要预置兼容性测试数据。
