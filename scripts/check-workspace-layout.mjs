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
    kernelAccess: {tone:'read',label:'已读取 16:43'}, architecture:'both', allPlatforms:false, notifyOnSync:false,
    official: false, canStart: true, appVersion: '0.8.0',
    log: '本地签名，跳过公证。', history: [{title:'8.12.23',detail:branch,date:'12/11',id:'h'}]
  };
  window.patchFixture = patch => {
    Object.assign(state, patch);
    window.__adsWorkReceive({ type: 'event', event: 'state', data: structuredClone(state) });
  };
  window.webkit = { messageHandlers: { adswork: { postMessage({ id, action, args }) {
    if (name === 'shell' && action === 'edit') {
      const { field, value } = args;
      if (field === 'architecture') state.architecture = value;
      if (['allPlatforms', 'notifyOnSync'].includes(field)) state[field] = value === 'true';
    }
    const data = action === 'buildFiles' ? { buildDirectory: { path: '/Work/mix_client/build', entryCount: 0, files: [] } } : { snapshot: structuredClone(state) };
    queueMicrotask(() => window.__adsWorkReceive({ id, ok: true, data }));
  } } } };
}
function inspect([card, label, field, primary]) {
  const rect = selector => document.querySelector(selector).getBoundingClientRect();
  const visible = selector => [...document.querySelectorAll(selector)].filter(e => {
    const closed = e.closest('details:not([open])');
    return e.getClientRects().length && (!closed || e === closed || closed.querySelector(':scope > summary').contains(e));
  });
  const errors = [];
  const near = (x,y) => Math.abs(x-y) <= 1;
  const bounds = rect(card);
  if (document.documentElement.scrollWidth > innerWidth) errors.push('页面横向滚动');
  if (!near(rect('.page-title').left, rect(label).left)) errors.push('页标题与表单左边线');
  if (!near(rect(label).left, bounds.left) || !near(rect(primary).right, bounds.right)) errors.push('标题、表单与分隔线共用左右边线');
  for (const e of visible('.search-row,.table-scroll,.selection-toolbar,.file-details,.build-directory-toolbar,.workspace-log,footer')) {
    const r = e.getBoundingClientRect();
    if (!near(r.left, bounds.left) || !near(r.right, bounds.right)) errors.push('内容未与页面边线对齐 ' + (e.id || e.className));
  }
  for (const e of visible('.workspace > *, .section-heading + .card')) {
    const r = e.getBoundingClientRect();
    if (!near(r.left,bounds.left) || !near(r.right,bounds.right)) errors.push('卡片边线 ' + (e.id || e.className));
  }
  for (const e of visible('.section-heading')) {
    const body = e.nextElementSibling;
    const first = body.firstElementChild.getBoundingClientRect();
    if (!near(first.top - e.getBoundingClientRect().bottom, 12)) errors.push('标题下方间距');
    if (!near(e.querySelector('h2').getBoundingClientRect().left,rect(label).left)) errors.push('标题与表单左边线');
    if (getComputedStyle(e).backgroundColor !== getComputedStyle(body).backgroundColor) errors.push('分区标题与内容背景');
    if (getComputedStyle(e).borderInlineStartWidth !== '0px') errors.push('分区标题出现侧边框');
  }
  for (const row of visible('.source-top,.path-row,.remote-form > .host-row,.shell-field')) {
    const [caption, control] = row.children;
    if (!caption || !control) continue;
    const expectedLabel = row.matches('.field-pair > :nth-child(2)') ?
      row.getBoundingClientRect().left : rect(label).left;
    if (!near(caption.getBoundingClientRect().left, expectedLabel)) errors.push('表单标签左边线 ' + caption.textContent);
    const expectedControl = expectedLabel + rect(field).left - rect(label).left;
    if (!near(control.getBoundingClientRect().left, expectedControl)) errors.push('表单控件左边线 ' + caption.textContent);
  }
  for (const log of visible('.workspace-log')) {
    const r = log.getBoundingClientRect();
    if (!near(r.left,rect(label).left) || !near(r.right,rect(primary).right)) errors.push('展开的日志内容未对齐页面边线');
  }
  for (const content of visible('.disclosure-content,.build-directory-card')) {
    const style = getComputedStyle(content);
    if (style.paddingBlockStart !== '12px' || style.paddingBlockEnd !== '12px') errors.push('展开区上下留白应为 12px');
  }
  for (const form of visible('.add-card,.source-panel,.remote-form,.project-card,.build-card,.resource-toggle[aria-expanded=true] + .resource-fields')) {
    if (getComputedStyle(form).rowGap !== '12px') errors.push('表单行间距应为 12px ' + (form.id || form.className));
  }
  for (const detail of visible('.file-details')) {
    const trigger = detail.querySelector('.disclosure-inline');
    const [icon, arrow] = trigger.querySelectorAll('.icon');
    const triggerRect = trigger.getBoundingClientRect();
    const panelRect = detail.closest('.selection-panel').getBoundingClientRect();
    const body = detail.open ? detail.lastElementChild : trigger;
    const upperGap = triggerRect.top - detail.getBoundingClientRect().top - parseFloat(getComputedStyle(detail).borderTopWidth);
    const lowerGap = panelRect.bottom - body.getBoundingClientRect().bottom;
    if (!near(upperGap, lowerGap) || upperGap < 8) errors.push('文件详情距上下分隔线的留白');
    if (!near(icon.getBoundingClientRect().left - triggerRect.left, triggerRect.right - arrow.getBoundingClientRect().right)) {
      errors.push('文件详情图标与箭头内边距');
    }
  }
  for (const e of visible('.source-badge, .count-badge, .small-count, .access > span')) {
    if (getComputedStyle(e).backgroundColor !== 'rgba(0, 0, 0, 0)') errors.push('行内状态或数量应使用文字');
  }
  for (const e of visible('details > summary .chevron')) {
    const inline = e.closest('.disclosure-inline');
    const edge = inline ? inline.getBoundingClientRect().right - parseFloat(getComputedStyle(inline).paddingInlineEnd)
      - parseFloat(getComputedStyle(inline).borderInlineEndWidth) : rect(primary).right;
    const fold = e.closest('details');
    const summary = e.closest('summary');
    const arrow = e.getBoundingClientRect();
    const title = summary.firstElementChild.getBoundingClientRect();
    const centerY = r => (r.top + r.bottom) / 2;
    if (!near(arrow.right, edge)) errors.push('折叠箭头 ' + fold.id);
    if (!near(centerY(arrow), inline ? centerY(inline.getBoundingClientRect()) : centerY(title))) errors.push('折叠箭头与标题垂直对齐 ' + fold.id);
    if (inline && inline.getBoundingClientRect().width > 240) errors.push('短标题操作范围过宽');
    if (!inline && !fold.open) {
      const row = fold.closest('.workspace > *');
      const next = visible('.workspace > *').find((_, index, rows) => rows[index - 1] === row);
      const nextDivider = next?.getBoundingClientRect().top;
      const topDivider = row.getBoundingClientRect().top;
      if (nextDivider && !near(centerY(title), (topDivider + nextDivider) / 2)) errors.push('折叠标题在分隔线之间居中 ' + fold.id);
    }
  }
  for (const fold of visible('.project-disclosure')) {
    const preview = fold.querySelector('.project-preview');
    const trigger = preview.querySelector('.disclosure-inline');
    const caption = fold.querySelector('.project-caption').getBoundingClientRect();
    const title = trigger.getBoundingClientRect();
    const editor = document.querySelector('.project-editor input');
    const left = preview.getBoundingClientRect().left;
    if (!near(left,rect(field).left) || (fold.open && !near(left,editor.getBoundingClientRect().left))) errors.push('项目目录预览与路径输入框未对齐');
    if (!near(caption.left,rect(label).left)) errors.push('项目目录标签未对齐');
    if (innerWidth > 740 && !near(caption.top + caption.height / 2, title.top + title.height / 2)) errors.push('项目目录标签与控件中心线未对齐');
    const fieldGap = parseFloat(getComputedStyle(fold).getPropertyValue('--field-gap'));
    if (fold.previousElementSibling?.getClientRects().length &&
      !near(fold.getBoundingClientRect().top - fold.previousElementSibling.getBoundingClientRect().bottom, fieldGap)) errors.push('项目目录与上一行间距');
    if (fold.open &&
      !near(editor.closest('.project-editor').getBoundingClientRect().top - fold.querySelector('summary').getBoundingClientRect().bottom, fieldGap)) errors.push('目录展开前后行距');
    if (!near(left, title.left)) errors.push('目录触发区与控件列左边线');
  }
  for (const e of visible('.shell-field,.field-controls,.path-row,.action-row,.work-context,.log-tools,.segmented,.build-directory-toolbar,.backup-row,.host-row,.project-editor,.project-preview,details > summary')) {
    if (e.scrollWidth > e.clientWidth + 1) errors.push('溢出 ' + (e.id || e.className));
  }
  const cards = visible('.workspace > *');
  for (let i=1; i<cards.length; i++) {
    if (!near(cards[i].getBoundingClientRect().top, cards[i-1].getBoundingClientRect().bottom)) errors.push('模块分隔线未接在上一块内容后');
  }
  const metrics = [rect('.app-header').height, bounds.left, bounds.right, rect(label).left, rect(field).left, rect(field).height,
    rect(primary).right, rect(primary).height, rect('.workspace > details > summary').height, rect('.section-heading h2').height];
  if (metrics[5] !== 32 || metrics[7] !== 32 || metrics[8] !== 48) errors.push('控件或折叠栏高度 ' + metrics);
  return { metrics, errors };
}
function menuUsesSharedInsets(menu) {
  const style = getComputedStyle(menu);
  const bounds = menu.getBoundingClientRect();
  const innerLeft = bounds.left + parseFloat(style.borderLeftWidth) + 4;
  return ['paddingTop','paddingRight','paddingBottom','paddingLeft'].every(edge => style[edge] === '4px') &&
    [...menu.querySelectorAll('button')].filter(button => button.getClientRects().length > 0).every(button => {
      const row = getComputedStyle(button);
      return row.paddingInlineStart === '10px' && row.paddingInlineEnd === '10px' &&
        Math.abs(button.getBoundingClientRect().left - innerLeft) <= 1 && button.offsetHeight >= 32;
    });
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
          document.querySelector('#customResources')?.click();
        });
        const {metrics, errors} = await page.evaluate(inspect, selectors);
        baseline ??= metrics;
        if (metrics.some((v,i) => Math.abs(v-baseline[i]) > 1)) errors.push('跨页尺寸 ' + metrics + ' 对照 ' + baseline);
        report[state] = metrics;
        report.errors.push(...errors.map(e => state + ' ' + e));
        if (width === 1100 && state !== 'closed-again') await page.screenshot({path:path.join(output,name+'-'+state+'.png'),fullPage:true});
      }
      if (width === 1100) {
        const rows = page.locator('details > summary:visible');
        const count = await rows.count();
        if (count !== {index:6, server:3, shell:2}[name]) report.errors.push('未遍历所有可见折叠项');
        for (const row of await rows.all()) {
          await row.hover();
          const result = await row.evaluate(el => {
            const target = el.querySelector('.disclosure-inline') || el.querySelector('.chevron');
            const transparent = 'rgba(0, 0, 0, 0)';
            const style = getComputedStyle(target);
            return getComputedStyle(el).backgroundColor === transparent &&
              style.backgroundColor !== transparent && target.getBoundingClientRect().width < 240 &&
              (!target.matches('.disclosure-inline') || style.boxShadow === 'none');
          });
          if (!result) report.errors.push('折叠项应只局部高亮 ' + await row.textContent());
        }
        if (name === 'index') {
          await page.locator('.file-details > summary').hover();
          await page.locator('#selection').screenshot({path:path.join(output,'file-details-hover.png')});
        }
        const entry = page.locator(name === 'server' ? '#connectionDisclosure' : '.project-disclosure');
        const trigger = entry.locator('summary');
        const capture = file => page.locator(name === 'index' ? '[aria-labelledby=addTitle]' :
          name === 'server' ? '#connectionDisclosure' : '[aria-labelledby=projectTitle]').screenshot({path: path.join(output, file + '.png')});
        await trigger.hover();
        await capture(name + '-hover');
        await trigger.click();
        await page.mouse.move(1,1);
        await capture(name + '-expanded');
        if (await trigger.getAttribute('aria-expanded') !== 'true') report.errors.push('点击展开');
        await trigger.press('Space');
        if (await trigger.getAttribute('aria-expanded') !== 'false') report.errors.push('空格收起');
        await trigger.press('Enter');
        if (await trigger.getAttribute('aria-expanded') !== 'true') report.errors.push('回车展开');
        await trigger.press('Space');
      }
      if (name !== 'server') {
        const ok = await page.evaluate(() => {
          const input = document.querySelector('.project-editor input');
          const preview = document.querySelector('#projectName');
          const original = input.value;
          function setPath(project) {
            if (input.readOnly) return window.patchFixture({ project });
            input.value = project;
            input.dispatchEvent(new Event('input'));
          }
          const folder = 'mix_' + 'release_'.repeat(24);
          const path = input.readOnly ? '/Work/' + folder : 'D:\\Work\\' + folder;
          setPath(path);
          const arrow = document.querySelector('.project-preview .chevron').getBoundingClientRect();
          const fits = preview.textContent === folder && preview.title === path &&
            preview.scrollWidth > preview.clientWidth && preview.clientWidth > 0 &&
            arrow.left >= preview.getBoundingClientRect().right && arrow.right < innerWidth &&
            document.documentElement.scrollWidth <= innerWidth;
          setPath(original);
          return fits && preview.title === original;
        });
        if (!ok) report.errors.push('长目录名省略、完整路径或箭头位置');
      }
      if (name === 'server') {
        // Keep a long history anchored to its field, including just above the window edge.
        await page.setViewportSize({width, height: 300});
        await page.locator('#branch').evaluate(e => e.scrollIntoView({block: 'end'}));
        await page.locator('#toggleRecentBranches').evaluate(e => e.click());
        const menu = await page.locator('#recentBranches').boundingBox();
        const field = await page.locator('#branch').boundingBox();
        if (!menu || menu.y < 0 || menu.y+menu.height > field.y || Math.abs(field.x+field.width-menu.x-menu.width)>1) report.errors.push('最近分支向上展开');
        if (!await page.locator('#recentBranches').evaluate(menuUsesSharedInsets)) report.errors.push('最近分支菜单内边距');
        if (width === 1100) await page.locator('#recentBranches').screenshot({path:path.join(output,'recent-branches.png')});
        await page.keyboard.press('Escape');
        await page.setViewportSize({width,height});
      }
      async function auditMenu(triggerSelector, menuSelector, alignEnd = false) {
        const trigger = page.locator(triggerSelector);
        const menu = page.locator(menuSelector);
        await trigger.evaluate(e => e.scrollIntoView({block: 'center'}));
        await trigger.press('ArrowDown');
        const a = await trigger.boundingBox();
        const b = await menu.boundingBox();
        if (!a || !b) { report.errors.push('无法用键盘展开菜单 ' + menuSelector); return; }
        const alignRight = alignEnd ? a.x + a.width - b.width >= 8 : a.x + b.width > width - 8;
        const align = alignRight ? Math.abs(a.x + a.width - b.x - b.width) : Math.abs(a.x - b.x);
        const gap = Math.max(a.y - b.y - b.height, b.y - a.y - a.height);
        if (b.x < 0 || b.x + b.width > width || b.y < 0 || b.y + b.height > height || align > 1 || Math.abs(gap - 4) > 1)
          report.errors.push('菜单未对齐触发控件 ' + menuSelector);
        if (!await menu.evaluate(menuUsesSharedInsets)) report.errors.push('菜单内边距 ' + menuSelector);
        if (width === 1100) await menu.screenshot({path:path.join(output,menuSelector.slice(1)+'.png')});
        await page.keyboard.press('Escape');
        if (await menu.isVisible() || !(await trigger.evaluate(e => e === document.activeElement))) report.errors.push('菜单 Escape 与焦点 ' + menuSelector);
      }
      if (name === 'index') {
        for (const selector of ['#tab-download', '#tab-file', '#tab-build']) {
          await page.locator(selector).click();
          const {errors} = await page.evaluate(inspect, selectors);
          report.errors.push(...errors.map(error => selector + ' ' + error));
        }
        await page.locator('#backupDisclosure summary').click();
        await auditMenu('#backupPicker', '#backupMenu');
        await page.evaluate(() => patchFixture({logs:''}));
        await page.locator('#logDisclosure summary').click();
        if (await page.locator('#logDisclosure .log-tools').isVisible()) report.errors.push('空日志保留无效工具栏');
        if (width === 1100) await page.locator('#logDisclosure').screenshot({path:path.join(output,'empty-log.png')});
      } else if (name === 'shell') {
        await auditMenu('#moreBuild', '#buildMenu', true);
        await page.locator('#customResources').click();
        const architectures = page.getByRole('radiogroup', { name:'目标架构' });
        await architectures.getByRole('radio', { name:'双架构' }).press('ArrowLeft');
        if (await architectures.getByRole('radio', { checked:true }).textContent() !== 'Intel') report.errors.push('架构方向键选择');
        const scope = page.getByRole('radiogroup', { name:'内核范围' });
        if (await page.locator('#kernelScopeHint').isVisible()) report.errors.push('默认 Mac 范围显示全部平台的说明');
        await scope.getByRole('radio', { name:'全部平台' }).click();
        if (await scope.getByRole('radio', { checked:true }).textContent() !== '全部平台' ||
            await architectures.getByRole('radio', { checked:true }).textContent() !== 'Intel') report.errors.push('内核范围影响目标架构');
        if (!await page.locator('#kernelScopeHint').isVisible() ||
            await page.evaluate(() => document.documentElement.scrollWidth > innerWidth)) report.errors.push('全平台范围的说明不完整或越界');
        const notify = page.getByRole('switch', { name:'同步完成时通知' });
        await notify.press('Space');
        if (!await notify.isChecked()) report.errors.push('空格无法开启通知');
        await notify.press('Space');
        if (await notify.isChecked()) report.errors.push('空格无法关闭通知');
        await notify.blur();
        if (width === 1100) await page.screenshot({path:path.join(output,'shell-options.png'), fullPage:true});
        await page.evaluate(() => patchFixture({ jsMode:'local', jsFile:'/Work/JS/v2.9.1.8_main.min.js',
          jsRecords:[{id:'a',label:'v2.9.1.8 · 本地打包'},{id:'b',label:'v2.9.1.4 · 提测'}], kernelMode:'chosen' }));
        await auditMenu('#jsRecordsPicker', '#jsRecordsMenu');
        await auditMenu('#kernelPicker', '#kernelMenu');
      }
      const modals = name === 'shell' ? [['#branch','#branches'],['#showHistory','#history']] : name === 'server' ? [['#openBranches','#branchDialog']] : [];
      for (const [trigger,dialog] of modals) {
        await page.locator(trigger).click();
        const r = await page.locator(dialog).boundingBox();
        if (!r || r.x < 0 || r.y < 0 || r.x+r.width>width+1 || r.y+r.height>height+1) report.errors.push('弹窗越界 ' + dialog);
        const aligned = await page.locator(dialog).evaluate(element => {
          const rect = item => item.getBoundingClientRect();
          const heading = rect(element.querySelector('h2'));
          const close = rect(element.querySelector('.dialog-close'));
          const body = rect(element.querySelector('.search-field,#records'));
          const footer = element.querySelector('.dialog-actions');
          const near = (a,b) => Math.abs(a-b) <= 1;
          const edge = rect(element);
          const header = rect(element.querySelector('.dialog-heading'));
          const last = rect(footer || element.querySelector('.branch-list-pane,#records'));
          const inset = innerWidth <= 740 ? 16 : 24;
          return near(heading.left - edge.left,inset + 1) && near(edge.right - close.right,inset + 1) &&
            near(header.top - edge.top,inset + 1) && near(edge.bottom - last.bottom,inset + 1) &&
            near(body.top - header.bottom,12) && near(heading.left,body.left) && near(close.right,body.right) &&
            near(heading.top + heading.height / 2, close.top + close.height / 2) &&
            (!footer || (near(rect(footer).left,body.left) && near(rect(footer).right,body.right)));
        });
        if (!aligned) report.errors.push('弹窗标题、内容、按钮未对齐 ' + dialog);
        const search = page.locator(dialog + ' input[type=search]');
        if (await search.count()) {
          const before = await search.boundingBox();
          await search.fill('no-branch-matches-this-query');
          const after = await search.boundingBox();
          if (!before || !after || Math.abs(before.y-after.y)>1) report.errors.push('分支搜索框在筛选时移动 ' + dialog);
          await search.fill('');
        }
        if (width===1100) await page.locator(dialog).screenshot({path:path.join(output,dialog.slice(1)+'.png')});
        if (dialog === '#history') {
          if (!await page.locator('#historyTitle').evaluate(e => e === document.activeElement && getComputedStyle(e).outlineStyle === 'none')) report.errors.push('打包历史初始焦点');
          await page.keyboard.press('Tab');
          const close = page.locator('#history .dialog-close');
          if (!await close.evaluate(e => e === document.activeElement &&
            getComputedStyle(e).outlineColor === 'rgba(0, 0, 0, 0)' &&
            getComputedStyle(e).backgroundColor !== 'rgba(0, 0, 0, 0)')) report.errors.push('关闭按钮键盘高亮');
        }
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
