# 开发 Codefolio 插件

一个插件是以 `.codefolioplugin` 结尾的文件夹，包含 `manifest.json` 和 `main.js`。在「设置 → 集成 → 管理插件」安装该文件夹，查看命令和权限后开启。Codefolio 保存安装时的副本，重新安装更高版本后需要再次启用。内置的 [Agent 插件](Agent.codefolioplugin) 使用相同的清单、脚本接口和运行器。

下面的独立插件可以直接在管理页运行，也能由命令行或 MCP 客户端调用。新建 `TextTools.codefolioplugin/manifest.json`：

```json
{
  "apiVersion": 1,
  "id": "org.example.text-tools",
  "name": "文本工具",
  "version": "1.0.0",
  "summary": "统计输入文本的 Unicode 码点数。",
  "permissions": [],
  "commands": [{
    "name": "count_codepoints",
    "description": "统计文本中的 Unicode 码点数。",
    "parameters": [{ "name": "text", "description": "待统计的文本", "required": true }]
  }]
}
```

将以下内容保存到同一目录下的 `main.js`：

```javascript
function run(command, args, host) {
  return { count: Array.from(args.text).length };
}
```

## 接口约定

- 插件 ID 使用小写反向域名，版本使用三个非负整数。每个插件可声明 1 至 32 个命令，命令名称和参数名称以英文字母开头，可含数字和下划线。每个命令可声明最多 16 个字符串参数。
- 入口为同步函数 `run(command, args, host)`。返回 JSON 可表示的值，字符串结果直接呈现为正文。抛出异常可向调用方报告具体错误。
- 声明 `snippets.search` 后可调用 `host.search(query)`，按最近修改时间返回最多 40 个匹配子片段的 `id`、`partID`、标题、子片段名称、语言和标签。空查询返回最近的子片段。
- 声明 `snippets.read` 后可调用 `host.read(partID)` 读取指定子片段正文。两个接口均使用当前工作资料库，排除废纸篓。附件、同步凭据和队列不在插件接口中。
- 脚本运行于一次性 JavaScriptCore 进程。宿主提供上述接口，脚本环境没有 Node.js、浏览器或 shell API。单次调用限时 15 秒，参数上限 128 KB，结果上限 16 MB。
- 资料库权限由用户在插件管理中授予。停用或卸载后，已有 MCP 会话的后续调用也会重新检查授权。

## 调用

```sh
"/Applications/Codefolio.app/Contents/Helpers/codefolio" plugin list
"/Applications/Codefolio.app/Contents/Helpers/codefolio" plugin run org.example.text-tools count_codepoints '{"text":"你好"}'
```

`plugin serve <插件 ID>` 启动 stdio MCP 服务。管理页按实际安装位置生成 Codex 接入命令及其他客户端可用的 MCP JSON 配置。连接后，客户端通过 `tools/list` 发现清单中声明的命令，通过 `tools/call` 调用。
