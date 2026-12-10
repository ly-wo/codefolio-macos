'use strict';

const host = window.ztools ?? window.utools;
const search = document.querySelector('#search');
const results = document.querySelector('#results');
const status = document.querySelector('#status');
const open = document.querySelector('#open');
const visibleLimit = 60;
let items = [];
let matches = [];
let selection = 0;
let generation = 0;

function draw() {
  const words = search.value.trim().toLocaleLowerCase().split(/\s+/u).filter(Boolean);
  matches = items.filter(item => {
    const text = [item.title, item.fragment, item.language, item.content, ...item.tags].join(' ').toLocaleLowerCase();
    return words.every(word => text.includes(word));
  }).slice(0, visibleLimit);
  selection = Math.max(0, Math.min(selection, matches.length - 1));
  results.replaceChildren(...matches.map((item, index) => {
    const row = document.createElement('li');
    const button = document.createElement('button');
    button.className = 'result';
    button.type = 'button';
    const title = document.createElement('strong');
    title.textContent = item.title === item.fragment ? item.title : `${item.title} · ${item.fragment}`;
    const excerpt = document.createElement('small');
    excerpt.textContent = `${item.language} · ${item.content.trim().replace(/\s+/g, ' ').slice(0, 200)}`;
    button.append(title, excerpt);
    button.addEventListener('click', () => { selection = index; highlight(); void act('copy'); });
    row.append(button);
    return row;
  }));
  highlight();
}

function highlight() {
  [...results.querySelectorAll('button')].forEach((button, index) => {
    button.setAttribute('aria-current', index === selection ? 'true' : 'false');
    if (index === selection) button.scrollIntoView({ block: 'nearest' });
  });
  open.disabled = !matches[selection];
}

async function refresh() {
  const refreshing = ++generation;
  const snapshot = await window.codefolioLibrary.read();
  if (refreshing !== generation) return;
  items = snapshot.items ?? [];
  draw();
  status.textContent = snapshot.error ?? (matches.length ? '' : '未找到片段。');
}

async function act(action) {
  const requested = matches[selection];
  if (!requested || !host) return;
  const snapshot = await window.codefolioLibrary.read();
  const item = snapshot.items?.find(item => item.id === requested.id && item.partID === requested.partID);
  if (!item) {
    await refresh();
    status.textContent = snapshot.error ?? '该片段已移除。';
    return;
  }
  try {
    if (action === 'copy') {
      const result = await host.copyText(item.content);
      if (result === false || result?.success === false) throw new Error();
      status.textContent = '已复制片段。';
    } else if (/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(item.id)) {
      const result = await host.shellOpenExternal(`codefolio://snippet/${item.id}`);
      if (result === false || result?.success === false) throw new Error();
    }
  } catch {
    status.textContent = action === 'copy' ? '复制失败。' : '无法打开 Codefolio。';
  }
}

search.addEventListener('input', () => { selection = 0; draw(); status.textContent = matches.length ? '' : '未找到片段。'; });
search.addEventListener('keydown', event => {
  if (event.isComposing) return;
  if (event.key === 'ArrowDown' || event.key === 'ArrowUp') {
    event.preventDefault();
    selection = Math.max(0, Math.min(matches.length - 1, selection + (event.key === 'ArrowDown' ? 1 : -1)));
    highlight();
  } else if (event.key === 'Enter') {
    event.preventDefault();
    void act(event.altKey ? 'open' : 'copy');
  }
});
open.addEventListener('click', () => void act('open'));
host?.onPluginEnter?.(() => { search.focus(); void refresh(); });
window.addEventListener('focus', () => void refresh());
search.focus();
void refresh();
