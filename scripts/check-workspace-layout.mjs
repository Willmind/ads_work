// Offline layout contract for all three web views. No calls reach the native bridge.
import { createRequire } from 'node:module';
import { mkdir, readFile, writeFile } from 'node:fs/promises';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
const { chromium } = createRequire(import.meta.url)(process.env.PLAYWRIGHT_MODULE || 'playwright');
const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const output = process.env.UI_CHECK_OUTPUT || path.join(root, '.build/workspace-layout');
await mkdir(output, { recursive: true });
const browser = await chromium.launch({ headless: true, ...(process.env.CHROME_PATH && { executablePath: process.env.CHROME_PATH }) });
const pages = {
  index: ['.add-card', '.source-top > .field-caption', '#newNote', '#addPrimary'],
  server: ['.deploy-card', 'label[for=branch]', '#branch', '#deploy'],
  shell: ['.build-card', '#architectureLabel', '.architecture-options', '[data-action=build]']
};
const problems = [];
const reports = [];
function simulate(name) {
  const branch = 'release/desktop';
  const settings = { host: 'test.invalid', port: '22', username: 'tester', privateKeyPath: '/example/test.pem',
    projectPath: '/Work/mix_client', libraryPath: '/Work/AdsPower/lib', firstMenuChoice: '1', secondMenuChoice: '1', branch };
  const revision = { branch, commit: '7a9d237', time: '2026/12/11 16:43' };
  const state = name === 'index' ? {
    settings, branchSummary: 'feature/window · 3a5d2c68 · 工作区干净', installedVersion: 'v2.9.1.4',
    localBuildHint: '将从 feature/window · 3a5d2c68 打包。', canBuildLatest: true, canUseForShell: true, canRefreshWorkspaceStatus: true,
    logs: '已保存本地 JS。', backups: [{ id: 'b', label: '备份', createdAt: '2026-12-11T08:00Z' }],
    records: ['2.9.1.8', '2.9.1.4', '2.9.1.3'].map((version, i) => ({ id: String(i), version: 'v' + version, note: ['主分支打包验证','提测版本',''][i],
      branch: i ? branch : 'origin/master', sourceLabel: '本地打包', fileName: 'main.min.js', size: 4000, md5: 'a'.repeat(32), sha256: 'b'.repeat(64), createdAt: '2026-12-11T08:43Z' }))
  } : name === 'server' ? {
    settings, branches: [branch, 'main', 'feature/window'], recentBranches: [branch,'main','feature/window'], revision, deployments: [revision],
    connectionNeedsAttention: false, supportsCurrentPull: true, logs: '读取服务器状态完成', branchListMessage: '已同步远程 · 3 个分支',
    operation: { state: 'success', message: '读取服务器状态完成', summary: '16:43 · 耗时 2 秒',
      stages: ['连接服务器','进入项目','检查工作区','完成'].map(title => ({ title, state: 'done' })) }
  } : {
    phase: '已同步资源', outcome: 'success', syncDone: 0, syncTotal: 5, syncMessage: '', project: '/Work/mix_application', branch, ref: 'refs/heads/' + branch, current: 'refs/heads/' + branch,
    sha: '8cca967f', electron: '43.8.6', tracking: '本机远端记录 origin/' + branch, branches: ['refs/heads/' + branch,'refs/remotes/origin/main'],
    client: '2.9.1.4', catalogJS: '2.9.1.8', jsMode: 'latest', jsRecords: [], kernelMode: 'latest', kernel: '158', selectedKernel: '158',
    version: '8.12.23', key: '20261124', versions: ['158','157'], lastSync: '2026/12/11 16:43', jsAccess: {tone:'read',label:'已读取 16:43'},
    kernelAccess: {tone:'read',label:'已读取 16:43'}, arm: true, intel: true, official: false, canStart: true, appVersion: '0.8.0',
    log: '本地签名，跳过公证。', history: [{title:'8.12.23',detail:branch,date:'12/11',id:'h'}]
  };
  window.patchFixture = patch => {
    Object.assign(state, patch);
    window.__adsWorkReceive({ type: 'event', event: 'state', data: structuredClone(state) });
  };
  window.webkit = { messageHandlers: { adswork: { postMessage({ id, action }) {
    const data = action === 'buildFiles' ? { buildDirectory: { path: '/Work/mix_client/build', entryCount: 0, files: [] } } : { snapshot: structuredClone(state) };
    queueMicrotask(() => window.__adsWorkReceive({ id, ok: true, data }));
  } } } };
}
function inspect([card, label, field, primary]) {
  const rect = selector => document.querySelector(selector).getBoundingClientRect();
  const visible = selector => [...document.querySelectorAll(selector)].filter(e => e.getClientRects().length);
  const errors = [];
  const near = (x,y) => Math.abs(x-y) <= 1;
  const bounds = rect(card);
  if (document.documentElement.scrollWidth > innerWidth) errors.push('页面横向滚动');
  for (const e of visible('.workspace > *, .section-heading + .card')) {
    const r = e.getBoundingClientRect();
    if (!near(r.left,bounds.left) || !near(r.right,bounds.right)) errors.push('卡片边线 ' + (e.id || e.className));
  }
  for (const e of visible('.section-heading')) {
    const body = e.nextElementSibling;
    const first = body.firstElementChild.getBoundingClientRect();
    if (!near(first.top - e.getBoundingClientRect().bottom, 12)) errors.push('标题下方间距');
    if (!near(e.querySelector('h2').getBoundingClientRect().left,rect(label).left)) errors.push('标题与表单左边线');
    if (getComputedStyle(e).backgroundColor !== getComputedStyle(body).backgroundColor) errors.push('卡片标题背景');
  }
  for (const e of visible('details > summary .chevron')) {
    if (!near(e.getBoundingClientRect().right, rect(primary).right)) errors.push('折叠箭头 ' + e.closest('details').id);
  }
  for (const e of visible('.shell-field,.field-controls,.path-row,.action-row,.work-context,.log-tools,.segmented,.build-directory-toolbar,.backup-row,.host-row,.card > summary')) {
    if (e.scrollWidth > e.clientWidth + 1) errors.push('溢出 ' + (e.id || e.className));
  }
  const g = getComputedStyle(document.querySelector('.workspace'));
  const cards = visible('.workspace > *');
  for (let i=1; i<cards.length; i++) {
    if (!near(cards[i].getBoundingClientRect().top - cards[i-1].getBoundingClientRect().bottom,parseFloat(g.rowGap))) errors.push('模块间距');
  }
  const metrics = [rect('.app-header').height, bounds.left, bounds.right, rect(label).left, rect(field).left, rect(field).height,
    rect(primary).right, rect(primary).height, rect('.workspace > details > summary').height, rect('.section-heading h2').height, parseFloat(g.rowGap)];
  if (metrics[5] !== 32 || metrics[7] !== 32 || metrics[8] !== 44) errors.push('控件或折叠栏高度 ' + metrics);
  return { metrics, errors };
}
try {
  for (const [width,height] of [[1100,810],[960,610],[1280,880],[741,730],[740,730],[680,810],[480,720],[390,720]]) {
    let baseline;
    for (const [name, selectors] of Object.entries(pages)) {
      const page = await browser.newPage({ viewport: {width,height}, reducedMotion: 'reduce' });
      const report = { name, width, height, errors: [] };
      page.on('pageerror', e => report.errors.push(e.message));
      await page.addInitScript(simulate, name);
      await page.route('**/*', async route => {
        const url = new URL(route.request().url());
        if (url.hostname !== 'ui.test') { report.errors.push('外部请求'); return route.abort(); }
        const file = path.basename(url.pathname);
        const folder = file.startsWith('server.') ? 'Resources/ServerUI' : file.startsWith('shell.') ? 'Resources/ShellUI' : 'Shared/WebUI';
        const body = await readFile(path.join(process.env.UI_ASSETS || path.join(root,folder),file));
        const contentType = {'.js':'text/javascript','.css':'text/css','.html':'text/html','.svg':'image/svg+xml'}[path.extname(file)];
        await route.fulfill({ body, contentType });
      });
      await page.goto('https://ui.test/' + name + '.html');
      try { await page.waitForSelector('html[data-ready=true]', {timeout: 4000}); }
      catch (error) { throw new Error([name, ...report.errors, await page.locator('#toast').textContent(), error.message].join(' ')); }
      for (const state of ['closed','open','closed-again']) {
        if (state !== 'closed') await page.evaluate(() => {
          for (const e of document.querySelectorAll('details > summary')) if (e.getClientRects().length) e.click();
        });
        const {metrics, errors} = await page.evaluate(inspect, selectors);
        baseline ??= metrics;
        if (metrics.some((v,i) => Math.abs(v-baseline[i]) > 1)) errors.push('跨页尺寸 ' + metrics + ' 对照 ' + baseline);
        report[state] = metrics;
        report.errors.push(...errors.map(e => state + ' ' + e));
        if (width === 1100 && state !== 'closed-again') await page.screenshot({path:path.join(output,name+'-'+state+'.png'),fullPage:true});
      }
      if (name === 'server') {
        // Keep a long history anchored to its field, including just above the window edge.
        await page.setViewportSize({width, height: 300});
        await page.locator('#branch').evaluate(e => e.scrollIntoView({block: 'end'}));
        await page.locator('#toggleRecentBranches').evaluate(e => e.click());
        const menu = await page.locator('#recentBranches').boundingBox();
        const field = await page.locator('#branch').boundingBox();
        if (!menu || menu.y < 0 || menu.y+menu.height > field.y || Math.abs(field.x-menu.x)>1) report.errors.push('最近分支向上展开');
        await page.keyboard.press('Escape');
        await page.setViewportSize({width,height});
      }
      const modals = name === 'shell' ? [['#branch','#branches'],['#showHistory','#history']] : name === 'server' ? [['#openBranches','#branchDialog']] : [];
      for (const [trigger,dialog] of modals) {
        await page.locator(trigger).click();
        const r = await page.locator(dialog).boundingBox();
        if (!r || r.x < 0 || r.y < 0 || r.x+r.width>width+1 || r.y+r.height>height+1) report.errors.push('弹窗越界 ' + dialog);
        if (width===1100) await page.locator(dialog).screenshot({path:path.join(output,dialog.slice(1)+'.png')});
        await page.keyboard.press('Escape');
        if (!(await page.locator(trigger).evaluate(e=>e===document.activeElement))) report.errors.push('焦点未恢复 ' + trigger);
      }
      if (width === 1100) {
        const shot = (selector, file) => page.locator(selector).screenshot({path: path.join(output, file + '.png')});
        if (name === 'shell') {
          await page.evaluate(() => patchFixture({ syncing:true, phase:'正在同步资源', syncDone:2, syncMessage:'正在核对 Chrome 内核…',
            jsAccess:{tone:'read',label:'已读取'}, kernelAccess:{tone:'checking',label:'检查中'}, history:[], canStart:false }));
          const cancel = page.locator('[data-action=cancelSync]');
          await cancel.hover();
          const colors = () => cancel.evaluate(el => [getComputedStyle(el).backgroundColor, getComputedStyle(el).color].join('/'));
          if (await colors() !== 'rgb(255, 241, 239)/rgb(201, 54, 43)') report.errors.push('取消同步悬停');
          await shot('[aria-labelledby=assetsTitle]', 'sync-hover');
          await page.mouse.down();
          if (await colors() !== 'rgb(184, 46, 36)/rgb(255, 255, 255)') report.errors.push('取消同步按下');
          await page.mouse.move(1,1);
          await page.mouse.up();
          await page.evaluate(() => patchFixture({syncing:false, syncFailed:true, kernelAccess:{tone:'failure',label:'未读到版本'}, phase:'同步失败', syncMessage:'无法读取内核清单，请重试。'}));
          if (await page.locator('#phase').getAttribute('data-tone') !== 'failure') report.errors.push('同步失败状态');
          await shot('[aria-labelledby=assetsTitle]', 'sync-failed');
          await page.locator('#showHistory').click();
          await shot('#history', 'history-empty');
        } else if (name === 'index') {
          await page.evaluate(() => patchFixture({records:[],backups:[]}));
          await shot('[aria-labelledby=historyTitle]', 'js-empty');
          await page.locator('#backupDisclosure > summary').click();
          await shot('#backupDisclosure', 'backup-empty');
        } else {
          await page.locator('#openBranches').click();
          await page.locator('#branchSearch').fill('no-result-for-this-query');
          await shot('#branchDialog', 'branches-empty');
        }
        const empty = page.locator('.empty-state:visible').first();
        if (!await empty.count() || !await empty.locator('strong').textContent() || !await empty.locator('svg use').count()) report.errors.push('缺少空状态标题或图标');
      }
      if (report.errors.length) problems.push(report);
      reports.push(report);
      await page.close();
    }
  }
} finally { await browser.close(); }
await writeFile(path.join(output,'layout.json'),JSON.stringify(reports,null,2));
if (problems.length) {
  for (const p of problems) console.error(p.name,p.width,...p.errors);
  process.exitCode=1;
} else console.log('三页对齐检查通过，共 ' + reports.length + ' 组窗口与页面，每组测收起、展开和再次收起。');
