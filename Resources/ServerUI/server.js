import { connect, request, subscribe } from './bridge.js';
import { entrance, installDisclosures, toast, icon, renderStatus, renderLogContent, refreshFeedback, moveListFocus, animateMenuOpen, placeAnchoredMenu, setupDialog } from './motion.js';
const $ = selector => document.querySelector(selector);
const keys = ['host', 'port', 'username', 'privateKeyPath', 'projectPath', 'firstMenuChoice', 'secondMenuChoice', 'branch'];
const recentToggle = $('#toggleRecentBranches');
const recentMenu = $('#recentBranches');
const recentOptions = $('#recentBranchOptions');
let state;
let initialized = false;
let branchRefreshDone;
const branchDialog = setupDialog($('#branchDialog'), $('#openBranches'), $('#branchSearch'));
const setDisclosureOpen = installDisclosures();
const connection = $('#connectionDisclosure');
function settings() { return Object.fromEntries(keys.map(key => [key, $(`#${key}`).value.trim()])); }
function applyState(next, force = false) {
  if (!next) return;
  const previous = state?.settings;
  state = next;
  if (!state.busy) { branchRefreshDone?.(); branchRefreshDone = undefined; }
  for (const key of keys) {
    const input = $(`#${key}`);
    if (!initialized || force || (document.activeElement !== input && input.value === previous?.[key])) input.value = next.settings[key];
  }
  if (!initialized) setDisclosureOpen(connection, next.connectionNeedsAttention, false);
  else if (next.connectionNeedsAttention) setDisclosureOpen(connection, true);
  initialized = true;
  renderServerContext(next);
  $('#connectionSummary').textContent = next.connectionNeedsAttention ? '请完善连接配置' : '连接已配置，保存在本机';
  $('#branchListMessage').textContent = next.branchListMessage;
  const status = next.operation?.state;
  $('#remoteStatus').hidden = !next.busy && status === 'success';
  $('#remoteStatus').dataset.tone = next.busy ? 'checking' : status || (next.connectionNeedsAttention ? 'warning' : 'idle');
  $('#remoteStatus').textContent = next.busy ? '正在执行' : { success: '执行完成', failure: '操作失败', cancelled: '已停止' }[status] || (next.connectionNeedsAttention ? '待配置' : '等待操作');
  for (const input of document.querySelectorAll('.remote-form input, #branch')) input.disabled = next.busy;
  for (const button of document.querySelectorAll('[data-action]')) {
    const action = button.dataset.action;
    button.disabled = button.dataset.refreshing === 'true' || (action === 'cancel' ? next.stopping || !next.busy : action === 'copyLog' ? !next.logs : next.busy);
  }
  $('#openBranches').disabled = next.localBusy;
  recentToggle.disabled = next.busy;
  if (next.busy) closeRecentBranches();
  $('#deploy').disabled = next.busy || !$('#branch').value.trim();
  for (const id of ['cancel', 'dialogCancel']) $(`#${id}`).hidden = !next.busy || next.localBusy;
  $('[data-action=clearLog]').disabled = next.busy || !next.logs;
  renderProgress(); renderBranches(); renderLog();
  document.documentElement.dataset.ready = 'true';
}
function renderServerContext(next) {
  const supported = Array.isArray(next.deployments);
  $('#serverContext').hidden = !supported;
  if (!supported) return;
  const current = next.revision;
  $('#observedBranch').textContent = current?.branch || '等待读取';
  $('#observedCommit').textContent = current ? current.commit + ' · ' + current.time : '—';
  const target = $('#branch').value.trim();
  const sameBranch = Boolean(current?.branch && current.branch !== 'HEAD' && current.branch === target);
  const showChange = Boolean(current && target && !sameBranch);
  const pullOnly = sameBranch && next.supportsCurrentPull === true;
  $('#deploy').dataset.action = pullOnly ? 'pullCurrent' : 'deploy';
  $('#deploy span').textContent = pullOnly ? '拉取当前分支' : '切换并拉取';
  $('#branchChange').hidden = !showChange;
  $('#branchChange').textContent = showChange ? current.branch + ' → ' + target : '';
  $('#deployHistory').hidden = !next.deployments.length;
  $('#deployList').replaceChildren(...next.deployments.map(item => {
    const row = document.createElement('div');
    row.className = 'revision-row';
    for (const text of [item.branch, item.commit, item.time]) {
      const value = document.createElement('span'); value.textContent = text; row.append(value);
    }
    return row;
  }));
}

$('#branch').addEventListener('input', () => { if (state) renderServerContext(state); });
function renderProgress() {
  const section = $('#progressSection');
  const wasHidden = section.hidden;
  section.hidden = !state.operation;
  if (!state.operation) return;
  if (wasHidden) entrance(section);
  const operation = state.operation;
  renderStatus($('#operationCard'), operation.state);
  const completed = operation.state === 'success';
  $('#stage').hidden = completed && Boolean(operation.message);
  $('#stage').textContent = completed ? '完成' : operation.stage;
  $('#status').textContent = operation.message;
  $('#resultSummary').hidden = !operation.summary;
  $('#resultSummary').textContent = operation.summary || '';
  const steps = $('#stages');
  steps.hidden = completed;
  steps.replaceChildren();
  for (const stage of operation.stages) {
    const item = document.createElement('li'); item.className = 'stage-step'; item.dataset.state = stage.state;
    item.textContent = stage.title;
    if (stage.state === 'active') item.setAttribute('aria-current', 'step');
    steps.append(item);
  }
}
function renderLog() {
  const log = $('#log');
  const bottom = log.scrollHeight - log.scrollTop - log.clientHeight < 28;
  if (renderLogContent(log, state.logs) && bottom) log.scrollTop = log.scrollHeight;
}
function renderBranches() {
  const query = $('#branchSearch').value.toLowerCase().trim();
  const recent = state.recentBranches ?? [];
  const all = [...new Set([...recent, ...state.branches])];
  const results = $('#branchResults');
  results.parentElement.style.setProperty('--branch-rows', Math.max(3, Math.min(6, all.length)));
  const rank = name => {
    const index = recent.indexOf(name);
    return index === -1 ? recent.length : index;
  };
  const branches = all.filter(name => name.toLowerCase().includes(query)).sort((a, b) =>
    Number(b.toLowerCase().startsWith(query)) - Number(a.toLowerCase().startsWith(query))
    || rank(a) - rank(b) || a.localeCompare(b));
  $('#branchCount').textContent = branches.length + ' / ' + all.length + ' 个分支';
  $('#branchStatus').textContent = state.busy ? state.operation?.message || '正在执行…' : branches.length > 200 ? '显示前 200 条，请输入关键词缩小范围' : '';
  $('#branchStatus').title = $('#branchStatus').textContent;
  const empty = $('#branchEmpty');
  empty.hidden = branches.length > 0 && !state.busy;
  const failed = state.operation?.state === 'failure' && !state.busy && !all.length;
  const filtered = all.length > 0;
  empty.dataset.tone = failed ? 'failure' : '';
  empty.querySelector('use').setAttribute('href', 'icons.svg#' +
    (state.busy ? 'loader-circle' : failed ? 'circle-x' : filtered ? 'search' : 'git-branch'));
  empty.querySelector('strong').textContent = state.busy ? '正在加载，请稍候…' : failed ? '加载分支失败' : filtered ? '没有匹配的分支' : '暂无分支列表';
  empty.querySelector('p').textContent = state.busy ? '' : failed ? state.operation.message : filtered ? '试试其他关键词。' : '点击「读取分支列表」获取已有记录。';
  results.replaceChildren(); results.hidden = state.busy;
  for (const branch of branches.slice(0, 200)) {
    const option = branchOption(branch, $('#branch').value.trim(), state.revision?.branch);
    if (recent.includes(branch)) option.title = '最近使用';
    option.disabled = state.busy;
    results.append(option);
  }
}
function branchOption(branch, target, current) {
  const option = document.createElement('button');
  option.type = 'button';
  option.className = 'branch-option';
  const name = document.createElement('span');
  name.className = 'branch-name';
  name.textContent = branch;
  option.append(name);
  option.setAttribute('aria-current', String(branch === target));
  if (branch === current) {
    const badge = document.createElement('span');
    badge.textContent = '服务器当前';
    option.append(badge);
  }
  if (branch === target) option.append(icon('check'));
  option.addEventListener('click', () => { void action('selectBranch', { branch }); });
  return option;
}
function positionRecentBranches() {
  if (recentMenu.hidden) return;
  const anchor = $('.branch-field');
  const width = anchor.getBoundingClientRect().width;
  recentMenu.style.minWidth = Math.min(232, width) + 'px';
  recentMenu.style.maxWidth = Math.min(352, width, document.documentElement.clientWidth - 16) + 'px';
  const upwards = placeAnchoredMenu(recentMenu, anchor, 'end');
  if (upwards === null) closeRecentBranches();
  return upwards;
}
window.addEventListener('resize', positionRecentBranches);
window.addEventListener('scroll', positionRecentBranches);
function openRecentBranches(edge = 'first') {
  if (recentToggle.disabled || !recentMenu.hidden) return;
  const branches = state.recentBranches ?? [];
  const current = $('#branch').value.trim();
  recentOptions.replaceChildren(...branches.map(branch => branchOption(branch, current)));
  $('#recentBranchEmpty').hidden = branches.length > 0;
  recentMenu.hidden = false;
  recentToggle.setAttribute('aria-expanded', 'true');
  recentMenu.scrollTop = edge === 'last' ? recentMenu.scrollHeight : 0;
  const above = positionRecentBranches();
  if (recentMenu.hidden) return;
  animateMenuOpen(recentMenu, above);
  const option = edge === 'last' ? recentOptions.lastElementChild : recentOptions.firstElementChild;
  option?.focus({ preventScroll: true });
}
function closeRecentBranches(restoreFocus = false) {
  if (recentMenu.hidden) return;
  recentMenu.hidden = true;
  recentToggle.setAttribute('aria-expanded', 'false');
  if (restoreFocus) recentToggle.focus({ preventScroll: true });
}
async function action(name, extra = {}) {
  if (state?.busy && !['cancel', 'copyLog'].includes(name)) return;
  try {
    const result = await request(name, { settings: settings(), ...extra });
    if (result.snapshot) applyState(result.snapshot, ['choosePrivateKey', 'selectBranch'].includes(name));
    if (result.message) toast(result.message);
    if (name === 'selectBranch') branchDialog.close();
  } catch (error) { toast(error.message, 'failure'); }
}
function openBranches() {
  if (state?.localBusy) return;
  closeRecentBranches();
  renderBranches();
  branchDialog.open();
}
for (const button of document.querySelectorAll('[data-action]')) button.addEventListener('click', () => {
  if (button.hasAttribute('data-refresh') || button.dataset.action === 'status') void refreshFeedback(button, async () => {
    await action(button.dataset.action);
    if (state.busy) await new Promise(resolve => { branchRefreshDone = resolve; });
  }, () => applyState(state));
  else void action(button.dataset.action);
});
for (const key of keys) {
  const input = $(`#${key}`); input.maxLength = key === 'port' ? 5 : ['firstMenuChoice', 'secondMenuChoice'].includes(key) ? 100 : 4000;
  input.addEventListener('input', () => { void action('saveSettings'); });
  input.addEventListener('change', () => { void action('saveSettings'); });
}
$('#branch').addEventListener('input', () => { $('#deploy').disabled = state?.busy || !$('#branch').value.trim(); });
recentToggle.addEventListener('click', () => recentMenu.hidden ? openRecentBranches() : closeRecentBranches(true));
recentToggle.addEventListener('keydown', event => {
  if (!['ArrowDown', 'ArrowUp'].includes(event.key)) return;
  event.preventDefault();
  openRecentBranches(event.key === 'ArrowUp' ? 'last' : 'first');
});
recentOptions.addEventListener('click', event => {
  if (event.target.closest('button')) closeRecentBranches(true);
});
recentOptions.addEventListener('keydown', moveListFocus);
$('.branch-field').addEventListener('keydown', event => {
  if (!['Escape', 'Tab'].includes(event.key) || recentMenu.hidden) return;
  if (event.key === 'Escape') event.preventDefault();
  closeRecentBranches(true);
});
for (const eventName of ['pointerdown', 'focusin']) {
  document.addEventListener(eventName, event => {
    if (!recentMenu.contains(event.target) && !recentToggle.contains(event.target)) closeRecentBranches();
  });
}
$('#openBranches').addEventListener('click', openBranches);
$('#branchSearch').addEventListener('input', () => {
  renderBranches();
  $('#branchResults').parentElement.scrollTop = 0;
});
$('#branchSearch').addEventListener('keydown', event => {
  if (event.isComposing || !['Enter', 'ArrowDown'].includes(event.key) || state?.busy) return;
  event.preventDefault(); const first = $('#branchResults button');
  if (event.key === 'Enter') first?.click(); else first?.focus();
});
$('#branchResults').addEventListener('keydown', moveListFocus);
subscribe((event, snapshot) => { if (event === 'state') applyState(snapshot); });
try { await connect(); const result = await request('state'); applyState(result.snapshot); }
catch (error) { $('#progressSection').hidden = false; renderStatus($('#operationCard'), 'failure'); $('#stage').textContent = '无法连接应用'; $('#status').textContent = error.message; }
