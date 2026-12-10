'use strict';

const { readFile, stat } = require('node:fs/promises');
const { homedir, platform } = require('node:os');
const { join } = require('node:path');

window.codefolioLibrary = {
  async read() {
    if (platform() !== 'darwin') return { error: '此插件读取 macOS 版 Codefolio 的本机资料库。' };
    const file = join(homedir(), 'Library', 'Application Support', 'Codefolio Native', 'Launcher', 'snippets-v1.json');
    try {
      const details = await stat(file);
      if (!details.isFile() || details.size > 100 * 1024 * 1024) return { error: '片段索引超过可读取大小。' };
      const snapshot = JSON.parse(await readFile(file, 'utf8'));
      if (snapshot.version !== 1 || !Array.isArray(snapshot.items)) return { error: '片段索引格式不兼容。' };
      return { items: snapshot.items };
    } catch (error) {
      return { error: error.code === 'ENOENT'
        ? '请打开 Codefolio 设置 → 集成，开启启动器访问。'
        : '无法读取 Codefolio 片段索引。' };
    }
  }
};
