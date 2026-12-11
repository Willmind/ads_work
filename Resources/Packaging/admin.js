// Executed in an isolated WKContentWorld on the two authenticated Admin pages.
// Read visible table rows and the download fields only. Never submit an edit.
if (location.origin !== 'https://wwww9.xmp.one' || location.pathname !== '/admin/' ||
    location.hash.split('?')[0] !== route) return null;

const visible = el => el && el.getClientRects().length && getComputedStyle(el).visibility !== 'hidden';
const rows = () => [...document.querySelectorAll('table tr')].filter(visible);
const wait = ms => new Promise(resolve => setTimeout(resolve, ms));
const enabled = row => row.querySelector('[role="switch"]')?.getAttribute('aria-checked') !== 'false';
const newer = (l, r) => r.version.localeCompare(l.version, 'en', {numeric:true});
if (route === '#/version/sys-client-version') {
    const list = [];
    for (const row of rows().filter(enabled)) {
        const match = row.innerText.match(/https:\/\/version\.adspower\.net\/software\/lib_production\/v(\d+(?:\.\d+)+)_main\.min\.js([a-f0-9]{32})?/i);
        if (!match) continue;
        const md5 = row.innerText.match(/\b[a-f0-9]{32}\b/i)?.[0] || match[2];
        if (md5 && (!match[2] || md5.toLowerCase() === match[2].toLowerCase())) {
            list.push({version:match[1],url:match[0],md5});
        }
    }
    return list.length ? JSON.stringify(list.sort(newer)[0]) : null;
}
if (route !== '#/sys/kernel-manage') return null;
const parseRows = () => rows().filter(enabled).map(row => {
    const cells = [...row.cells].map(cell => cell.innerText.trim());
    const [id, type, version, platform, date] = cells;
    if (type !== 'chrome' || !/^\d+$/.test(id) || !/^\d+$/.test(version) ||
        !/^(mac|arm64|x86|x64|linux_x64)$/.test(platform) || !/^\d{8}$/.test(date)) return null;
    return {row,id,version,platform,date};
}).filter(Boolean).sort((l,r) => newer(l,r) || r.date.localeCompare(l.date));

const first = parseRows();
if (!first.length && !rows().some(r => /\bfirefox\b/i.test(r.innerText))) return null;
const version = requested || first[0]?.version;
if (!version) return null;
// Read one record per call so the native task can report actual progress and stop between platforms.
if (target === 'version') return JSON.stringify(version);
const record = first.find(item => item.version === version && item.platform === target);
if (!record) return null;
const {row,platform,date} = record;
const dialogs = () => [...document.querySelectorAll('[role="dialog"]')].filter(visible);
const byName = (parent, name) => [...parent.querySelectorAll('button,a,[role="button"]')].find(el => visible(el) && el.innerText.trim() === name);
const waitUntil = async test => {
    for (let attempt = 0; attempt < 55; attempt++) {
        const result = test();
        if (result) return result;
        await wait(120);
    }
    throw Error('等待内核详情超时，请确认登录后重试。');
};
if (dialogs().length) throw Error('请先关闭打开的弹窗再同步。');
const edit = byName(row,'编辑') || [...row.querySelectorAll('span')].find(el => visible(el) && el.innerText.trim() === '编辑');
if (!edit) throw Error('找不到内核编辑入口，请检查后台查看权限。');
edit.click();
const dialog = await waitUntil(() => dialogs().find(el => el.innerText.includes('下载链接')));
try {
    const asset = await waitUntil(() => {
        const url = dialog.innerText.match(/https:\/\/version\.adspower\.net\/software\/browsers\/chrome\/[a-z0-9_./-]+\.zip/i)?.[0];
        const md5 = [...dialog.querySelectorAll('input[disabled],input[readonly]')].find(el =>
            /MD5/i.test(el.placeholder) && /^[a-f\d]{32}$/i.test(el.value.trim()))?.value.trim();
        if (url && md5 && url.includes(version) && url.includes(date)) return {platform,version,date,url,md5};
    });
    return JSON.stringify(asset);
} finally {
    const cancel = byName(dialog,'取消') || dialog.querySelector('button[aria-label="close"]');
    if (!cancel) throw Error('请关闭内核详情窗口后重试。');
    cancel.click();
    await waitUntil(() => !dialogs().length);
    await wait(300);
}
