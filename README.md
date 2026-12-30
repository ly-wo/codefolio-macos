# Codefolio for macOS

Codefolio 是一款 Mac 菜单栏代码片段管理器。把常用命令、配置和发布清单收进本机资料库。下次需要时，点开菜单栏，搜一个关键词，按回车复制。

**[下载发行版](https://github.com/ly-wo/codefolio-macos/releases/latest)**　·　[快速上手](#快速上手)　·　[下载示例库](examples/starter-library.codefoliolibrary?raw=1)　·　[使用与构建手册](docs/guide.md)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/library-dark.png">
  <img src="docs/images/library-light.png" alt="macOS 资料库打开了版本发布清单，左侧是文件夹和标签，中间是片段，右侧并排显示 Markdown 源码与阅读效果。" width="100%">
</picture>

## 安装

**macOS 14 或更高版本 · Apple 芯片和 Intel。** 下载 `Codefolio-macOS-universal.dmg`，打开镜像，将 Codefolio 拖入「应用程序」后启动。两种芯片使用同一个安装包。v2.10.3 使用临时签名，尚未经过 Apple 公证。

## 快速上手

1. 在资料库按 <kbd>⌘</kbd> + <kbd>N</kbd>，将新片段命名为「查看容器日志」，在正文输入下方命令。点击别处即可保存。

   ```sh
   docker compose logs --tail=50
   ```

2. 点 macOS 菜单栏的 Codefolio 图标，在「浏览」输入 `--tail`。用 ↑ 和 ↓ 选择结果，按 → 预览正文，按 Return 复制当前子片段。
3. 下次遇到值得保留的命令，直接在助手中切到「创建」，填写正文、选择文件夹并点「添加」。

<img src="docs/images/menu-bar.png" width="310" alt="菜单栏助手搜索 git，下方就地预览选中的发布清单子片段。">

助手默认用 ⌥ Return 在主窗口打开选中的片段。可在「设置 → 助手」改键，也可更换菜单栏图标。

## 片段助手（开发版）

选中一段代码，点编辑器工具栏的星光图标，就能解释或改写。发送前可核对目标地址和正文。预览逐行差异后，点「替换」就能更新选区，未选中文本时会更新当前标签页全文。也可以复制结果或存为新标签页。

<img src="docs/images/assistant-review.png" width="630" alt="预览 Swift 代码的改写差异，可替换选区、存为新标签页或复制结果。">

默认关闭。可选本机或远端 Ollama、Ollama Cloud、ChatGPT 订阅、OpenAI API 和自定义接口。[配置连接与权限](docs/guide.md#片段助手)

## 试用示例资料库

[下载工程手册示例](examples/starter-library.codefoliolibrary?raw=1)，在资料库菜单选「导入资料库备份…」，预览后合并。示例含 7 条片段。打开「版本发布清单」，在「发布步骤」查看清单，切到「常用命令」即可查看 Git 命令及随附的 `CHANGELOG.md`。

## 同步与迁移

在「设置 → 同步」连接 WebDAV 或独立的 Codefolio 服务。在「设置 → 高级」可备份含原始附件的整库，也可从 SnippetsLab 2.6 备份迁移。填写 WebDAV 根地址时，应用使用 `Codefolio/` 子目录。填写已有目录时，直接使用该路径。

当前 `main` 将 WebDAV 资料库保存为 `codefolio-library.codefoliolibrary`，下载后即可通过「导入资料库备份…」合并片段和附件。若同一目录还有设备使用旧 JSON，请先暂停所有设备同步，全部升级到支持归档格式的版本后再开启同步。[旧目录迁移与恢复](docs/guide.md#资料库与同步)

[启动器、Agent 与插件开发](plugins/README.md) · [资料库、更新源与源码构建](docs/guide.md)
