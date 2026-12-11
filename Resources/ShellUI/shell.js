import { connect, request, subscribe } from './bridge.js';
import { createSelectPicker, createTabs, toast, icon, renderLogContent, installDisclosures, moveListFocus, animateMenuOpen, setupDialog } from './motion.js';

const $ = selector => document.querySelector(selector);
const setDisclosureOpen = installDisclosures();
const groups = Array.from(document.querySelectorAll('[data-group]'), group => [group, createTabs(group)]);
const actions = name => document.querySelector('[data-action="' + name + '"]');
const historyPicker = createSelectPicker($('#jsRecords'));
const kernelPicker = createSelectPicker($('#kernel'));
const branchDialog = setupDialog($('#branches'), $('#branch'), $('#search'));
const historyDialog = setupDialog($('#history'), $('#showHistory'));
const moreBuild = $('#moreBuild');
const buildMenu = $('#buildMenu');
let state;
function errorMessage(error) {
  toast(error.message || '操作失败，请重试。', 'failure');
}

async function send(action, args) {
  try {
    const reply = await request(action, args);
    if (reply.snapshot) render(reply.snapshot);
  } catch (error) {
    errorMessage(error);
    if (action !== 'state') await send('state');
  }
}

function versionNumber(value) {
  const version = (value || '').trim().replace(/^v/i, '');
  return /^\d+(?:\.\d+)*$/.test(version) ? version : '';
}

function summary(element, label, version, branch, pending, cached = '') {
  const target = versionNumber(version);
  const current = versionNumber(branch);
  const different = Boolean(target && current && target !== current);
  const primary = target ? label + ' ' + target : pending;
  const detail = different ? '分支内置 ' + current : cached ? '上次清单 ' + cached : '';
  // Avoid announcing unchanged text when another part of the window reports progress.
  const key = JSON.stringify([primary, detail, different]);
  if (element.dataset.summary === key) return;
  element.dataset.summary = key;

  const value = document.createElement('strong');
  value.textContent = primary;
  element.dataset.pending = String(!target);
  element.replaceChildren(value);
  if (detail) {
    const note = document.createElement('span');
    note.textContent = detail;
    element.append(note);
  }
  if (different) {
    const warning = document.createElement('span');
    warning.className = 'version-warning';
    warning.dataset.tone = 'warning';
    warning.append(icon('circle-alert'), '版本不一致');
    element.append(warning);
  }
}

function renderClientSummary(next) {
  const element = $('#jsSummary');
  switch (next.jsMode) {
    case 'current':
      summary(element, '本次沿用分支 JS', next.client, next.client, next.branch ? '分支 JS 版本未识别' : '等待读取分支 JS');
      break;
    case 'local':
      summary(element, '本次使用本地 JS', next.localJSVersion, next.client,
        next.jsFile ? '本地 JS 版本未识别' : '请选择本地 JS 文件');
      break;
    case 'catalog':
      summary(element, '本次使用清单 JS', next.catalogJS, next.client, '请选择 JS 版本清单');
      break;
    case 'latest': {
      if (next.syncing && next.syncJSVersion) {
        summary(element, '本轮已读取正式版 JS', next.syncJSVersion, '', '');
        break;
      }
      const verified = !next.needsLatestJS;
      summary(element, '本次使用正式版 JS', verified ? next.catalogJS : '', next.client,
        '正式版 JS 待同步', verified ? '' : versionNumber(next.catalogJS));
      break;
    }
  }
}

function renderKernelSummary(next) {
  const element = $('#kernelSummary');
  switch (next.kernelMode) {
    case 'current':
      summary(element, '本次沿用本机 Chrome', next.kernel, next.kernel, '等待读取本机内核配置');
      break;
    case 'chosen':
      summary(element, '本次使用指定版本 Chrome', next.selectedKernel, next.kernel, '请选择 Chrome 版本');
      break;
    case 'latest': {
      if (next.syncing && next.syncKernelVersion) {
        summary(element, '本轮已找到 Chrome', next.syncKernelVersion, '', '');
        break;
      }
      const verified = !next.needsLatestKernel;
      summary(element, '本次使用 Chrome', verified ? next.selectedKernel : '', next.kernel,
        '最新 Chrome 待同步', verified ? '' : versionNumber(next.selectedKernel));
      break;
    }
  }
}

function renderSync(next) {
  const expanded = next.syncing || next.syncFailed;
  const completed = !expanded && next.syncTotal > 0 && next.syncDone === next.syncTotal;
  const active = next.syncing && !next.loginNeeded;
  $('#syncTime').hidden = expanded;
  $('#syncTime').textContent = completed ? '本次同步完成，资源清单已保存' :
    next.lastSync ? '清单时间 ' + next.lastSync : '可在后台同步资源，需要登录时会弹出窗口。';
  $('#syncStatus').hidden = !expanded;
  $('#syncStatus').dataset.tone = next.syncFailed ? 'failure' : next.loginNeeded ? 'warning' : 'active';
  $('#syncLead').hidden = !active;
  if ($('#syncMessage').textContent !== next.syncMessage) $('#syncMessage').textContent = next.syncMessage;
  $('#syncCount').textContent = next.syncing ? '已完成 ' + next.syncDone + ' / ' + next.syncTotal + ' 步' : '';
  const bar = $('#syncProgress');
  bar.hidden = !next.syncing;
  bar.max = Math.max(1, next.syncTotal);
  bar.value = next.syncDone;
  actions('showAdmin').textContent = next.loginNeeded ? '继续登录' : '查看后台';
  actions('showAdmin').title = next.loginNeeded ? '打开登录页面，登录成功后会自动继续同步' :
    next.syncFailed ? '打开后台页面查看读取失败的位置' : '打开正在读取的后台页面，收起窗口后同步会继续';
  actions('showAdmin').hidden = !expanded;
  actions('showAdmin').disabled = next.busy || next.externalBusy;
  actions('sync').hidden = expanded;
  actions('sync').disabled = next.externalBusy || next.busy || (!next.arm && !next.intel);
  actions('cancelSync').hidden = !next.syncing;
  actions('retrySync').hidden = !next.syncFailed;
  actions('retrySync').disabled = next.busy;
  actions('importCatalog').hidden = next.syncing;
  actions('importCatalog').disabled = next.busy;
  $('.advanced-actions').hidden = next.syncing;
  $('#manualAdmin').hidden = expanded;
  $('.notify-check').hidden = expanded;
  $('[data-field=notifyOnSync]').disabled = next.busy;
}

function buildHint(next) {
  if (next.syncing) return next.loginNeeded ? '资源同步正在等待后台登录。' : '正在同步随包资源。';
  if (next.busy) return '当前任务正在执行，可展开执行日志查看进度。';
  if (next.externalBusy) return '其他工作区的任务正在执行，结束后即可打包。';
  if (!next.sha) return '请选择项目并读取要打包的代码分支。';
  if (!next.version.trim()) return '请输入软件版本。';
  if (!next.arm && !next.intel) return '请至少选择一种目标架构。';
  return next.official ? '正式包将提交 Apple 公证并校验票据。' : '仅使用 Developer ID 签名，跳过公证。';
}

function render(next) {
  const previous = state;
  state = next;
  $('#phase').title = $('#phase').textContent = $('#runStatus').textContent = next.phase;
  $('#phase').dataset.tone = $('#runStatus').dataset.tone = next.failed || next.syncFailed ? 'failure' :
    next.loginNeeded || next.waitingForResume ? 'warning' : next.busy || next.syncing ? 'checking' : next.outcome || 'idle';
  $('#project').value = next.project;
  $('#branch span').textContent = next.branch || '选择分支';
  $('#branch').disabled = !next.branches.length;
  $('#keySummary').textContent = next.key || '自动';
  $('#revision').textContent = next.sha ? [next.sha, 'Electron ' + next.electron, next.tracking].filter(Boolean).join(' · ') : '';
  $('#revision').title = $('#revision').textContent;
  $('#sourceHint').textContent = next.dirty ? '工作区有未提交的修改，本次构建只使用所选分支已提交的代码。' : '在独立副本中更新版本和资源，保留原项目文件。';
  $('#sourceHint').dataset.tone = next.dirty ? 'warning' : '';
  for (const id of ['version', 'key']) {
    const input = $('#' + id);
    if (document.activeElement !== input || previous?.sha !== next.sha) {
      if (input.value !== next[id]) input.value = next[id];
    }
  }
  for (const check of document.querySelectorAll('input[type=checkbox]')) check.checked = next[check.dataset.field];
  $('[data-value=catalog]').hidden = !next.catalogJS;
  for (const [group, moveIndicator] of groups) {
    for (const button of group.querySelectorAll('button')) {
      const active = button.dataset.value === String(next[group.dataset.group]);
      button.setAttribute('aria-selected', String(active));
      button.tabIndex = active ? 0 : -1;
    }
    moveIndicator();
  }
  const local = next.jsMode === 'local';
  $('#localRow').hidden = !local;
  $('#jsFile').value = next.jsFile;
  if (JSON.stringify(previous?.jsRecords) !== JSON.stringify(next.jsRecords)) {
    const placeholder = new Option('JS 历史', '');
    placeholder.hidden = true;
    $('#jsRecords').replaceChildren(placeholder, ...next.jsRecords.map(item => new Option(item.label, item.id)));
    $('#jsRecords').disabled = !next.jsRecords.length;
  }
  renderClientSummary(next);
  const choose = next.kernelMode === 'chosen';
  $('#kernel').hidden = !choose || !next.versions.length;
  if (JSON.stringify(previous?.versions) !== JSON.stringify(next.versions)) {
    $('#kernel').replaceChildren(...next.versions.map(version => new Option('Chrome ' + version, version)));
  }
  $('#kernel').value = next.selectedKernel;
  renderKernelSummary(next);
  for (const [id, name] of [['jsAccess', 'JS'], ['kernelAccess', '内核']]) {
    $('#' + id).textContent = name + ' · ' + next[id].label;
    $('#' + id).dataset.tone = next[id].tone;
  }
  renderSync(next);
  $('#signHint').textContent = buildHint(next);
  $('#appVersion').textContent = next.appVersion;
  for (const fieldset of document.querySelectorAll('fieldset')) fieldset.disabled = next.busy || next.syncing || next.externalBusy;
  historyPicker.refresh();
  kernelPicker.refresh();
  if ($('#branches').open && $('#branch').matches(':disabled')) $('#branches').close();
  for (const task of ['check', 'prepare', 'build']) actions(task).disabled = !next.canStart;
  moreBuild.disabled = !next.canStart;
  if (moreBuild.matches(':disabled')) closeBuildMenu();
  else positionBuildMenu();
  actions('open').disabled = !next.hasOutput;
  actions('cancel').hidden = !next.busy;
  actions('retry').hidden = next.busy || next.syncing || !next.canRetry;
  const log = $('#log');
  const logChanged = previous?.log !== next.log;
  if (logChanged) {
    renderLogContent(log, next.log);
  }
  if (next.failed && !previous?.failed) setDisclosureOpen($('#shellLogFold'), true);
  if (logChanged) log.scrollTop = log.scrollHeight;
  if ($('#history').open && previous?.history[0]?.id !== next.history[0]?.id) renderHistory();
  document.documentElement.dataset.ready = 'true';
}

function renderBranches() {
  const query = $('#search').value.toLowerCase().trim();
  const refs = state.branches.filter(ref => ref.toLowerCase().includes(query));
  $('#branchCount').textContent = refs.length + ' / ' + state.branches.length + ' 个分支';
  $('#noBranch').hidden = refs.length > 0;
  $('#results').replaceChildren(...refs.map(ref => {
    const item = document.createElement('button');
    item.className = 'branch-option';
    item.setAttribute('aria-current', String(ref === state.ref));
    item.textContent = ref.replace(/^refs\/(heads|remotes)\//, '');
    if (ref === state.current) {
      const current = document.createElement('span');
      current.textContent = '当前';
      item.append(current);
    }
    if (ref === state.ref) item.append(icon('check'));
    item.onclick = () => {
      branchDialog.close();
      send('branch', { ref });
    };
    return item;
  }));
  $('#results').scrollTop = 0;
}

function renderHistory() {
  $('#noHistory').hidden = state.history.length > 0;
  $('#records').replaceChildren(...state.history.map(entry => {
    const row = document.createElement('div');
    row.className = 'history-entry';
    const copy = document.createElement('div');
    const title = document.createElement('strong');
    title.textContent = entry.title;
    const detail = document.createElement('p');
    detail.className = 'helper';
    detail.textContent = entry.detail + ' · ' + entry.date;
    copy.append(title, detail);
    const open = document.createElement('button');
    open.textContent = '打开目录';
    open.onclick = () => send('open', { id: entry.id });
    row.append(copy, open);
    return row;
  }));
}

$('#manualAdmin').onclick = () => send('showAdmin');
$('#bumpVersion').onclick = () => {
  const input = $('#version');
  const match = /^(\d+)\.(\d+)\.(\d+)$/.exec(input.value);
  if (!match) { errorMessage(new Error('请先输入三段数字版本号')); return; }
  input.value = match[1] + '.' + match[2] + '.' + (BigInt(match[3]) + 1n);
  input.dispatchEvent(new Event('input', { bubbles: true }));
};
$('#branch').onclick = () => {
  $('#search').value = '';
  renderBranches();
  branchDialog.open();
};
$('#search').oninput = renderBranches;
$('#search').onkeydown = event => {
  if (event.isComposing || !['ArrowDown', 'Enter'].includes(event.key)) return;
  const first = $('#results').firstElementChild;
  event.preventDefault();
  if (event.key === 'Enter') first?.click();
  else first?.focus();
};
$('#results').addEventListener('keydown', moveListFocus);
$('#showHistory').onclick = () => {
  if (!state) return;
  renderHistory();
  historyDialog.open();
};
function closeBuildMenu(restoreFocus = false) {
  if (buildMenu.hidden) return;
  buildMenu.hidden = true;
  moreBuild.setAttribute('aria-expanded', 'false');
  if (restoreFocus && !moreBuild.matches(':disabled')) moreBuild.focus({ preventScroll: true });
}
function positionBuildMenu() {
  if (buildMenu.hidden) return;
  const anchor = moreBuild.getBoundingClientRect();
  const height = document.documentElement.clientHeight;
  if (anchor.bottom <= 0 || anchor.top >= height) { closeBuildMenu(); return; }
  const inset = 8, gap = 4;
  const below = height - anchor.bottom - gap - inset;
  const above = anchor.top - gap - inset;
  const placeAbove = below < buildMenu.scrollHeight + 2 && above > below;
  buildMenu.style.maxHeight = Math.max(0, placeAbove ? above : below) + 'px';
  const rightLimit = document.documentElement.clientWidth - inset - buildMenu.offsetWidth;
  buildMenu.style.left = Math.max(inset, Math.min(anchor.right - buildMenu.offsetWidth, rightLimit)) + 'px';
  buildMenu.style.top = (placeAbove ? anchor.top - gap - buildMenu.offsetHeight : anchor.bottom + gap) + 'px';
  return placeAbove;
}
function openBuildMenu(last = false) {
  if (moreBuild.matches(':disabled')) return;
  buildMenu.hidden = false;
  moreBuild.setAttribute('aria-expanded', 'true');
  const above = positionBuildMenu();
  if (buildMenu.hidden) return;
  animateMenuOpen(buildMenu, above);
  (last ? buildMenu.lastElementChild : buildMenu.firstElementChild).focus({ preventScroll: true });
}
moreBuild.onclick = () => buildMenu.hidden ? openBuildMenu() : closeBuildMenu(true);
moreBuild.onkeydown = event => {
  if (event.key !== 'ArrowDown' && event.key !== 'ArrowUp') return;
  event.preventDefault();
  openBuildMenu(event.key === 'ArrowUp');
};
buildMenu.onkeydown = event => {
  if (event.key === 'Tab' || event.key === 'Escape') {
    if (event.key === 'Escape') event.preventDefault();
    closeBuildMenu(true);
    return;
  }
  moveListFocus(event);
};
for (const name of ['pointerdown', 'focusin']) {
  document.addEventListener(name, event => {
    if (!moreBuild.contains(event.target) && !buildMenu.contains(event.target)) closeBuildMenu();
  });
}
window.addEventListener('resize', positionBuildMenu);
window.addEventListener('scroll', positionBuildMenu, true);
for (const button of document.querySelectorAll('[data-action]')) {
  button.onclick = () => {
    if (buildMenu.contains(button)) closeBuildMenu(true);
    send(button.dataset.action);
  };
}
for (const [group] of groups) {
  group.onclick = event => {
    const tab = event.target.closest('button');
    if (tab) send('edit', { field: group.dataset.group, value: tab.dataset.value });
  };
}
for (const input of document.querySelectorAll('[data-field]')) {
  input.addEventListener(input.type === 'text' ? 'input' : 'change', () => {
    const value = input.type === 'checkbox' ? String(input.checked) : input.value;
    send('edit', { field: input.dataset.field, value });
  });
}
$('#jsRecords').onchange = event => {
  if (event.target.value) send('localJS', { id: event.target.value });
  event.target.value = '';
  historyPicker.refresh();
};
document.addEventListener('keydown', event => {
  if (event.metaKey && event.key === 'Enter' && !event.repeat && !document.querySelector('dialog[open]')) {
    event.preventDefault();
    closeBuildMenu(true);
    actions('build').click();
  }
});
try {
  await connect();
  subscribe((event, data) => { if (event === 'state') render(data); });
  await send('state');
} catch (error) { errorMessage(error); }
