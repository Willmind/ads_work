import { connect, request, subscribe } from './bridge.js';
import { entrance, resizeCard, toast, renderStatus, renderLogContent, installDisclosures, updateProjectName, createTabs, createSelectPicker, refreshFeedback } from './motion.js';
import { createBuildDirectory } from './build-directory.js';
const $ = selector => document.querySelector(selector);
let state = { records: [], backups: [], busy: false, logs: '', operation: null };
let selectedId;
let mode = 'build';
let initialized = false;
let refreshingWorkspace = false;
const adsPowerStatus = $('#adsPowerStatus');
const workspaceButton = $('#refreshWorkspaceStatus');
const workspaceFeedback = $('#workspaceStatusFeedback');
installDisclosures();
const moveTabIndicator = createTabs(document.querySelector('.segmented'));
const backupPicker = createSelectPicker($('#backups'));
const moveSourceIndicator = createTabs($('#buildSourcePicker'));
const inputs = ['libraryPath', 'projectPath', 'newNote', 'downloadUrl', 'downloadMd5', 'editVersion', 'editNote'];
const date = value => new Intl.DateTimeFormat('zh-CN', { month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', hour12: false }).format(new Date(value));
const buildDirectory = createBuildDirectory({ getProjectPath: () => $('#projectPath').value, isBusy: () => state.busy, formatDate: date, notify: toast });
function settings() { return { projectPath: $('#projectPath').value.trim(), libraryPath: $('#libraryPath').value.trim() }; }
function filtered() {
  const keywords = $('#search').value.toLowerCase().trim().split(/\s+/).filter(Boolean);
  return state.records.filter(record => keywords.every(keyword => [record.version, record.note, record.branch, record.fileName, record.sourceLabel].join(' ').toLowerCase().includes(keyword)));
}
function applyState(next, updatePaths = false) {
  if (!next) return;
  const oldSettings = state.settings;
  const oldBusy = state.busy;
  state = next;
  $('#localContext').hidden = !next.branchSummary && !next.canRefreshWorkspaceStatus;
  $('#installedVersion').textContent = next.installedVersion || '—';
  adsPowerStatus.hidden = workspaceButton.hidden = !next.canRefreshWorkspaceStatus;
  $('#workspaceBadge').hidden = !!next.canRefreshWorkspaceStatus;
  if (oldSettings && (oldSettings.projectPath !== next.settings.projectPath || oldSettings.libraryPath !== next.settings.libraryPath)) {
    setWorkspaceFeedback('', '');
  }
  $('[data-action=useForShell]').hidden = !next.canUseForShell;
  if (!initialized || updatePaths || JSON.stringify(oldSettings) !== JSON.stringify(next.settings)) {
    $('#projectPath').value = state.settings.projectPath;
    $('#libraryPath').value = state.settings.libraryPath;
  }
  updateBuildSource();
  initialized = true;
  document.documentElement.dataset.ready = "true";
  if (next.selectedId && next.records.some(record => record.id === next.selectedId)) selectedId = next.selectedId;
  renderRecords(); renderBackups(); renderOperation(); setBusy();
  renderLogContent($('#log'), state.logs);
  buildDirectory.setActive(next.workspaceActive !== false);
  if (oldSettings?.projectPath !== next.settings.projectPath || (oldBusy && !next.busy)) void buildDirectory.refresh();
}
function renderRecords() {
  const records = filtered();
  const body = $('#records'); body.replaceChildren();
  if (!records.some(record => record.id === selectedId)) selectedId = records[0]?.id;
  $('#recordCount').textContent = records.length === state.records.length ? `${records.length} 条` : `${records.length} / ${state.records.length} 条`;
  $('#tableWrap').hidden = records.length === 0;
  $('#emptyState').hidden = records.length !== 0;
  $('#emptyState use').setAttribute('href', state.records.length ? 'icons.svg#search' : 'icons.svg#layers');
  $('#emptyTitle').textContent = state.records.length ? '没有匹配的记录' : '还没有保存的 JS';
  $('#emptyDescription').textContent = state.records.length ? '试试其他版本、备注或分支关键词。' : '打包、下载或导入后，每个版本都会保留在这里。';
  for (const record of records) {
    const row = document.createElement('tr');
    row.tabIndex = 0; row.dataset.id = record.id; row.setAttribute('aria-selected', String(record.id === selectedId));
    for (const [key, text] of [['version', record.version], ['note', record.note || '—'], ['source', record.sourceLabel], ['branch', record.branch || '—'], ['date', date(record.createdAt)]]) {
      const cell = document.createElement('td');
      if (key === 'source') { const badge = document.createElement('span'); badge.className = 'source-badge'; badge.textContent = text; cell.append(badge); }
      else cell.textContent = text;
      if (key === 'version' && state.installedHash && state.installedHash === record.sha256) {
        const marker = document.createElement('small'); marker.className = 'installed-mark';
        marker.textContent = '已安装'; cell.append(marker);
      }
      cell.title = text; row.append(cell);
    }
    row.addEventListener('click', () => select(record.id));
    row.addEventListener('keydown', event => {
      if (['Enter', ' '].includes(event.key)) { event.preventDefault(); select(record.id); }
      if (['ArrowDown', 'ArrowUp'].includes(event.key)) {
        event.preventDefault(); const index = records.indexOf(record) + (event.key === 'ArrowDown' ? 1 : -1);
        if (records[index]) { select(records[index].id); $('#records').children[index]?.focus(); }
      }
    });
    body.append(row);
  }
  renderSelection();
}
function select(id) {
  if (state.busy) return;
  selectedId = id;
  for (const row of $('#records').children) row.setAttribute('aria-selected', String(row.dataset.id === id));
  renderSelection(); entrance($('#selection'));
}
function renderSelection() {
  const record = state.records.find(item => item.id === selectedId);
  const selection = $('#selection');
  selection.hidden = !record;
  if (!record || selection.dataset.id !== record.id) setRecordEditor(false);
  if (!record) return;
  $('#selectedVersion').textContent = record.version;
  // Preserve a draft while an unrelated status/progress event arrives.
  const metadata = JSON.stringify([record.id, record.version, record.note]);
  if (selection.dataset.metadata !== metadata) {
    $('#editVersion').value = record.version;
    $('#editNote').value = record.note;
    selection.dataset.metadata = metadata;
  }
  selection.dataset.id = record.id;
  $('#fileDetails').textContent = `${record.fileName} · ${(record.size / 1048576).toFixed(2)} MB\nMD5: ${record.md5}\nSHA-256: ${record.sha256}`;
}
function setRecordEditor(open) {
  $('#recordEditor').hidden = !open;
  const trigger = $('#editMetadata');
  trigger.setAttribute('aria-expanded', String(open));
  trigger.textContent = open ? '收起编辑' : '编辑记录';
}
$('#editMetadata').addEventListener('click', () => {
  const open = $('#recordEditor').hidden;
  setRecordEditor(open);
  if (open) $('#editNote').focus();
});
$('#recordEditor').addEventListener('keydown', event => {
  if (event.key !== 'Escape' || event.isComposing || state.busy) return;
  event.preventDefault();
  setRecordEditor(false);
  $('#editMetadata').focus();
});
function renderBackups() {
  const previous = $('#backups').value;
  $('#backups').replaceChildren();
  for (const backup of state.backups) {
    const option = document.createElement('option'); option.value = backup.id;
    option.textContent = `${date(backup.createdAt)} · ${backup.label}`; $('#backups').append(option);
  }
  if (state.backups.some(backup => backup.id === previous)) $('#backups').value = previous;
  $('#backupCount').textContent = String(state.backups.length);
  $('#backupEmpty').hidden = state.backups.length > 0;
  $('#backupControls').hidden = state.backups.length === 0;
  updateBackupActions();
}
function updateBackupActions() {
  const latest = state.backups[0];
  $('[data-action="restoreLatest"]').hidden = !latest || latest.id === $('#backups').value;
}
$('#backups').addEventListener('change', updateBackupActions);
function renderOperation() {
  const operation = state.operation;
  const wasHidden = $('#operationCard').hidden;
  $('#operationCard').hidden = !operation;
  if (operation && wasHidden) entrance($('#operationCard'));
  if (!operation) return;
  renderStatus($('#operationCard'), operation.state);
  $('#stage').textContent = operation.stage;
  $('#status').textContent = operation.message;
  $('#cancel').hidden = !state.busy;
}
function updateBuildSource() {
  const project = $('#projectPath').value.trim();
  const projectChanged = state.settings && project !== state.settings.projectPath;
  updateProjectName(project);
  $('#localBranch').textContent = projectChanged ? '正在编辑项目目录' : state.branchSummary || '—';
  const hint = $('#buildSourceHint');
  hint.hidden = mode !== 'build';
  if (hint.hidden) return;
  const latest = state.canBuildLatest && $('#buildLatest').getAttribute('aria-checked') === 'true';
  $('#addPrimary').dataset.action = latest ? 'buildLatest' : 'buildSave';
  $('#addPrimary span').textContent = latest ? '拉取并打包保存' : '打包保存';
  $('#buildInstall').hidden = latest;
  let description = state.localBuildHint || '将从当前工作区打包。';
  if (projectChanged) description = '确定项目目录后将重新读取打包来源。';
  if (latest) description = '开始时将拉取 origin 默认分支的最新提交，在独立副本中打包。';
  if (hint.textContent !== description) hint.textContent = description;
}
$('#buildSourcePicker').addEventListener('click', event => {
  const choice = event.target.closest('[role=radio]');
  if (!choice || state.busy) return;
  for (const button of event.currentTarget.querySelectorAll('[role=radio]')) {
    button.setAttribute('aria-checked', String(button === choice));
    button.tabIndex = button === choice ? 0 : -1;
  }
  moveSourceIndicator();
  updateBuildSource();
});
$('#projectPath').addEventListener('input', updateBuildSource);

function setBusy() {
  $('#latestGroup').hidden = $('#buildLatest').hidden = mode !== 'build' || !state.canBuildLatest;
  for (const button of document.querySelectorAll('button:not([role=option])')) {
    if (button.dataset.action === 'cancel') { button.disabled = !!state.stopping; continue; }
    button.disabled = state.busy || button.dataset.refreshing === 'true';
  }
  workspaceButton.disabled = state.busy || refreshingWorkspace;
  adsPowerStatus.dataset.tone = state.adsPowerRunning ? 'warning' : 'ready';
  const processStatus = state.adsPowerRunning ? 'AdsPower 运行中' : 'AdsPower 已退出';
  if (adsPowerStatus.textContent !== processStatus) adsPowerStatus.textContent = processStatus;
  workspaceButton.querySelector('span').textContent = refreshingWorkspace ? '刷新中…' : '刷新状态';
  for (const id of inputs) $(`#${id}`).disabled = state.busy;
  $('[data-action=copyLog]').disabled = !state.logs;
  $('#backups').disabled = state.busy;
  if (!$('#latestGroup').hidden) moveSourceIndicator();
  backupPicker.refresh();
  $('#search').disabled = state.busy;
  $('#addPrimary').disabled = state.busy || (mode === 'download' && !$('#downloadUrl').value.trim());
  buildDirectory.setBusy();
}
function setMode(next) {
  if (state.busy) return;
  const previousHeight = $('.add-card').getBoundingClientRect().height;
  const changed = mode !== next;
  mode = next;
  for (const button of document.querySelectorAll('[data-mode]')) {
    const active = button.dataset.mode === next;
    button.setAttribute('aria-selected', String(active)); button.tabIndex = active ? 0 : -1;
    $(`#panel-${button.dataset.mode}`).hidden = !active;
  }
  const primary = $('#addPrimary');
  const names = { build: ['buildSave', '打包保存', 'package'], download: ['download', '下载并保存', 'download'], file: ['import', '选择 JS 并导入', 'file-input'] };
  primary.dataset.action = names[next][0]; primary.querySelector('span').textContent = names[next][1];
  primary.querySelector('use').setAttribute('href', `icons.svg#${names[next][2]}`);
  $('#buildInstall').hidden = next !== 'build'; updateBuildSource(); setBusy();
  moveTabIndicator();
  if (changed) { resizeCard($('.add-card'), previousHeight); entrance($(`#panel-${next}`)); }
}
function setWorkspaceFeedback(kind, message) {
  workspaceFeedback.dataset.state = kind;
  workspaceFeedback.textContent = message;
}
function workspaceValues(snapshot) {
  return [snapshot.adsPowerRunning, snapshot.installedHash, snapshot.installedVersion, snapshot.branchSummary];
}
async function refreshWorkspace(event) {
  if (refreshingWorkspace || state.busy || !state.canRefreshWorkspaceStatus) return;
  const trigger = event.currentTarget;
  const restoreFocus = document.activeElement === trigger;
  const before = workspaceValues(state);
  const paths = state.settings;
  refreshingWorkspace = true;
  setWorkspaceFeedback('loading', '正在检测…');
  setBusy();
  try {
    const result = await refreshFeedback(workspaceButton, async () => {
      const result = await request('refreshWorkspaceStatus');
      if (!result?.snapshot) throw new Error('未收到工作区状态，请重试。');
      applyState(result.snapshot);
      return result;
    });
    if (paths.projectPath !== state.settings.projectPath || paths.libraryPath !== state.settings.libraryPath) {
      setWorkspaceFeedback('warning', '目录已更改，请重新刷新状态。');
    } else if (result.message) {
      setWorkspaceFeedback('warning', result.message);
    } else {
      const changed = workspaceValues(result.snapshot).some((value, index) => value !== before[index]);
      setWorkspaceFeedback(changed ? 'updated' : 'unchanged', changed ? '已刷新 · 状态已更新' : '已刷新 · 状态无变化');
    }
  } catch (error) {
    setWorkspaceFeedback('error', `刷新失败：${error.message}`);
  } finally {
    refreshingWorkspace = false;
    setBusy();
    if (restoreFocus && document.activeElement === document.body && !trigger.disabled && !trigger.hidden) {
      trigger.focus({ preventScroll: true });
    }
  }
}
workspaceButton.addEventListener('click', refreshWorkspace);
async function action(name) {
  if (state.busy && name !== 'cancel' && name !== 'copyLog') return;
  const args = { settings: settings(), id: selectedId, note: $('#newNote').value };
  if (name === 'download') { args.url = $('#downloadUrl').value.trim(); args.md5 = $('#downloadMd5').value.trim(); }
  if (name === 'updateMetadata') { args.version = $('#editVersion').value; args.note = $('#editNote').value; }
  if (name === 'restore') args.id = $('#backups').value;
  if (name === 'restoreLatest') { name = 'restore'; args.id = state.backups[0]?.id; }
  try {
    const result = await request(name, args);
    if (result?.snapshot) applyState(result.snapshot, ['chooseProject', 'chooseLibrary', 'saveSettings'].includes(name));
    if (result?.message) toast(result.message);
  } catch (error) { toast(error.message, 'failure'); }
}
for (const button of document.querySelectorAll('[data-action]')) button.addEventListener('click', () => {
  if (button.hasAttribute('data-refresh')) void refreshFeedback(button, () => action(button.dataset.action), setBusy);
  else void action(button.dataset.action);
});
for (const button of document.querySelectorAll('[data-mode]')) {
  button.addEventListener('click', () => setMode(button.dataset.mode));
}
$('#search').addEventListener('input', renderRecords);
$('#downloadUrl').addEventListener('input', setBusy);
$('#projectPath').addEventListener('change', () => { void action('saveSettings'); });
$('#libraryPath').addEventListener('change', () => { void action('saveSettings'); });
subscribe((event, data) => {
  if (event === 'state') applyState(data);
  if (event === 'progress') {
    state.busy = data.busy; state.stopping = data.stopping; state.operation = data.operation;
    state.logs = data.logs; renderOperation(); setBusy();
    renderLogContent($('#log'), data.logs);
  }
});
try { await connect(); const result = await request('state'); applyState(result.snapshot); buildDirectory.start(); }
catch (error) { $('#stage').textContent = '无法连接本地功能'; $('#status').textContent = error.message; $('#operationCard').hidden = false; renderStatus($('#operationCard'), 'failure'); }
