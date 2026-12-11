'use strict';

// The macOS app supplies a JSON request as a file. No user input is evaluated as shell text.
const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');
const {execFileSync, spawnSync} = require('node:child_process');
const {Readable} = require('node:stream');
const {pipeline} = require('node:stream/promises');
const {Transform} = require('node:stream');

const platforms = {mac: 'mac', arm64: 'arm64', x86: 'ia32', x64: 'x64', linux_x64: 'linux'};
const builds = {
    mac: {script: 'buildGlobal', config: 'global.yml', suffix: '', binary: 'x86_64'},
    arm64: {script: 'buildGlobalArm64', config: 'globalArm64.yml', suffix: '-arm64', binary: 'arm64'}
};
const read = file => fs.readFileSync(file, 'utf8');
const json = file => JSON.parse(read(file));
const writeJSON = (file, value) => fs.writeFileSync(file, JSON.stringify(value, null, 2) + '\n');
const ensure = dir => fs.mkdirSync(dir, {recursive: true});
const exists = file => fs.existsSync(file);
const sourceFile = 'src/main/index.js';
const libFile = 'static/lib/main.min.js';
const zipPath = target => 'static/browser/' + platforms[target] + '/chrome.zip';

function assert(ok, message) {
    if (!ok) throw new Error(message);
}

function command(cwd, file, args, options = {}) {
    return execFileSync(file, args, {cwd, encoding:'utf8', maxBuffer: 100 * 1024 * 1024,
        timeout: 60000, stdio:['ignore', 'pipe', 'pipe'], ...options}).trim();
}

function run(cwd, exe, args, env = process.env) {
    const result = spawnSync(exe, args, {cwd, env, stdio:['ignore', 'inherit', 'inherit']});
    if (result.error) throw result.error;
    assert(result.status === 0, exe + ' 执行失败，请查看上面的日志。');
}

function currentRef(project) {
    return command(project, 'git', ['branch', '--show-current']);
}

function resolveCode(project, ref) {
    const root = command(project, 'git', ['rev-parse', '--show-toplevel']);
    assert(fs.realpathSync(root) === fs.realpathSync(project), '请选择 mix_application 的 Git 根目录。');
    const branch = ref || currentRef(project);
    const full = !ref ? 'HEAD' : ref;
    assert(full === 'HEAD' || /^refs\/(heads|remotes)\/.+/.test(full), '请选择本地或远端分支。');
    const sha = command(project, 'git', ['rev-parse', '--verify', '--end-of-options', full + '^{commit}']);
    assert(/^[0-9a-f]{40,64}$/.test(sha), '无法解析选中的提交。');
    return {ref: full, branch: branch.replace(/^refs\/(heads|remotes)\//, '') || 'HEAD', sha};
}

function kernelValues(source) {
    const kernel = source.match(/\bconst\s+browserKernel\s*=\s*['"\x60](\d+)['"\x60]/)?.[1];
    const key = source.match(/\bconst\s+browserKey\s*=\s*['"\x60](\d+)['"\x60]/)?.[1];
    assert(kernel && key, '当前分支没有可识别的 browserKernel / browserKey，请检查 src/main/index.js。');
    return {kernel, key};
}

function clientVersion(text) {
    return text.match(/AdsPower\s+v([\d.]+)/i)?.[1] || '未标记';
}

function inspect(project, options) {
    if (options.fetch) command(project, 'git', ['fetch', '--quiet', '--no-tags', 'origin'], {timeout: 120000});
    const info = resolveCode(project, options.ref);
    const show = name => command(project, 'git', ['show', info.sha + ':' + name]);
    const pkg = JSON.parse(show('package.json'));
    const branches = command(project, 'git', ['for-each-ref', '--format=%(refname)', 'refs/heads', 'refs/remotes'])
        .split('\n').filter(v => v && !v.endsWith('/HEAD'));
    const head = currentRef(project);
    const client = clientVersion(show(libFile).slice(0, 256));
    const kernel = kernelValues(show(sourceFile));
    let tracking = '';
    const selectedRef = info.ref === 'HEAD' && head ? 'refs/heads/' + head : info.ref;
    if (selectedRef.startsWith('refs/heads/')) {
        const upstream = command(project, 'git', ['for-each-ref', '--format=%(upstream:short) %(upstream:track)', selectedRef])
            .split('\n')[0].trim();
        tracking = upstream ? '本机远端记录 ' + upstream : '本地分支';
    } else if (info.ref.startsWith('refs/remotes/')) tracking = '远端分支记录';
    return {...info, ...kernel, tracking, branches, current:head ? 'refs/heads/' + head : 'HEAD', client,
        version:pkg.version, electron:pkg.devDependencies.electron,
        dirty:!!command(project, 'git', ['status', '--porcelain', '--untracked-files=no'])};
}

async function digest(file, algorithm = 'md5') {
    const hash = crypto.createHash(algorithm);
    for await (const chunk of fs.createReadStream(file)) hash.update(chunk);
    return hash.digest('hex');
}

function checkedURL(value) {
    const url = new URL(value);
    assert(url.origin === 'https://version.adspower.net' && !url.username && !url.password &&
        !url.hash && !url.search, '只支持版本后台的正式 HTTPS 资源地址。');
    return url;
}

function validateResource(item, target) {
    assert(item && /^[a-f\d]{32}$/i.test(item.md5), '后台缺少 ' + target + ' 对应的 MD5，请刷新资源。');
    const url = checkedURL(item.url);
    if (target === 'js') {
        const match = url.pathname.match(/^\/software\/lib_production\/v([\d.]+)_main\.min\.js([a-f\d]{32})?$/i);
        assert(match && match[1] === item.version && (!match[2] || match[2].toLowerCase() === item.md5.toLowerCase()),
            '正式 JS 链接的版本或 MD5 与后台不一致。');
    } else {
        assert(item.platform === target && /^\d{8}$/.test(item.date) && /^\d{2,4}$/.test(item.version) &&
            /^\/software\/browsers\/chrome\/.+\.zip$/i.test(url.pathname), 'Chrome 资源信息有误，请重新同步。');
        const name = url.pathname.match(/\/SunBrowser-(merge|linux|32|64|mac|arm64)-(\d+)-(\d{8})\.zip$/i);
        if (name) {
            const valid = {mac:['merge','mac'], arm64:['merge','arm64'], x86:['32'], x64:['64'], linux_x64:['linux']};
            assert(valid[target].includes(name[1].toLowerCase()) && name[2] === item.version && name[3] === item.date,
                target + ' 压缩包与后台记录不符。');
        }
    }
}

async function download(item, dest, target) {
    const limit = target === 'js' ? 100 * 1024 ** 2 : 2 * 1024 ** 3;
    const response = await fetch(checkedURL(item.url), {redirect:'error', signal:AbortSignal.timeout(900000)});
    assert(response.status === 200 && !/html|json|xml/i.test(response.headers.get('content-type') || ''),
        target + ' 下载失败，HTTP ' + response.status);
    let size = 0, last = 0;
    const meter = new Transform({
        transform(chunk, _, done) {
            size += chunk.length;
            if (size > limit) return done(new Error('文件超出预期大小，请核对链接。'));
            if (Date.now() - last > 2500) {
                console.log('下载 ' + target + ' · ' + Math.ceil(size / 1048576) + ' MB');
                last = Date.now();
            }
            done(null, chunk);
        }
    });
    await pipeline(Readable.fromWeb(response.body), meter, fs.createWriteStream(dest, {flags:'wx'}));
}

async function obtain(item, target, cache, original) {
    validateResource(item, target);
    const expected = item.md5.toLowerCase();
    const dest = path.join(cache, expected + (target === 'js' ? '.js' : '.zip'));
    for (const candidate of [dest, original]) {
        if (candidate && exists(candidate) && !fs.lstatSync(candidate).isSymbolicLink() && await digest(candidate) === expected) {
            console.log(target + ' · 已有文件 MD5 一致，跳过下载');
            return candidate;
        }
    }
    const part = dest + '.' + crypto.randomUUID() + '.part';
    try {
        await download(item, part, target);
        assert(await digest(part) === expected, target + ' 的 MD5 校验失败，请刷新后台资源。');
        fs.renameSync(part, dest);
        return dest;
    } finally {
        fs.rmSync(part, {force:true});
    }
}

function copyRegular(from, to) {
    assert(fs.lstatSync(from).isFile(), '请选择普通文件：' + from);
    ensure(path.dirname(to));
    if (exists(to)) assert(fs.lstatSync(to).isFile(), '目标文件异常：' + to);
    fs.copyFileSync(from, to, fs.constants.COPYFILE_FICLONE);
}

function updateVersions(dir, version, kernel, key) {
    assert(/^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$/.test(version), '软件版本格式应为 8.12.23 这样的三段数字。');
    assert(/^\d{2,4}$/.test(kernel) && /^\d{8}$/.test(key), '请检查 Chrome 版本和 8 位 browserKey。');
    for (const filename of ['package.json','package-lock.json']) {
        const dest = path.join(dir,filename);
        if (!exists(dest) && filename === 'package-lock.json') continue;
        const data = json(dest);
        data.version = version;
        if (data.packages?.['']) data.packages[''].version = version;
        writeJSON(dest,data);
    }
    const index = path.join(dir,sourceFile);
    const original = read(index);
    kernelValues(original);
    const next = original.replace(/(\bconst\s+browserKernel\s*=\s*['"\x60])\d+/, (_, prefix) => prefix + kernel)
        .replace(/(\bconst\s+browserKey\s*=\s*['"\x60])\d+/, (_, prefix) => prefix + key);
    const saved = kernelValues(next);
    assert(saved.kernel === kernel && saved.key === key, '未能更新内核配置。');
    fs.writeFileSync(index,next);
}

function exportSource(project, sha, dir) {
    ensure(dir);
    const archive = path.join(path.dirname(dir), 'source.tar');
    try {
        command(project,'git',['archive','--format=tar','--output=' + archive,sha], {timeout:120000});
        command(dir, '/usr/bin/tar', ['-xf',archive], {timeout:120000});
    } finally { fs.rmSync(archive,{force:true}); }
    for (const file of ['package.json','package-lock.json',sourceFile,libFile,'global.yml','globalArm64.yml',
                        ...Object.keys(platforms).map(zipPath)]) {
        let cursor = dir;
        for (const part of file.split('/')) {
            cursor = path.join(cursor,part);
            assert(!fs.lstatSync(cursor,{throwIfNoEntry:false})?.isSymbolicLink(), '打包资源路径中含有符号链接。');
        }
    }
}

function checkClient(file) {
    const size = fs.statSync(file).size;
    assert(size > 0 && size <= 100 * 1024 ** 2, '请检查 JS 文件大小。');
    command(path.dirname(file),process.execPath,['--check',file]);
    return clientVersion(read(file).slice(0,256));
}

async function prepare(dir, options, project, cache) {
    const selected = options.allPlatforms ? Object.keys(platforms) : options.targets;
    const current = kernelValues(read(path.join(dir,sourceFile)));
    const kernel = options.kernelMode === 'current' ? current.kernel : options.kernel;
    const key = options.key || current.key;
    const main = path.join(dir,libFile);
    if (options.jsMode === 'local') copyRegular(options.jsFile,main);
    else if (['latest','catalog'].includes(options.jsMode)) {
        const js = options.catalog?.js;
        const original = path.join(project,libFile);
        copyRegular(await obtain(js,'js',cache,original),main);
    } else assert(options.jsMode === 'current', '请选择 JS 来源。');
    const client = checkClient(main);
    if (['latest','catalog'].includes(options.jsMode)) assert(client === options.catalog.js.version, 'JS 文件头的版本与后台不符。');
    console.log('随包 Client · ' + client);
    const assets = {};
    const kernels = options.catalog?.kernels || [];
    if (options.kernelMode === 'latest') {
        const newest = Math.max(...kernels.map(item => Number(item.version)));
        assert(Number(kernel) === newest, 'Chrome 清单已变化，请重新选择最新版本。');
    }
    for (const target of selected) {
        const item = kernels.find(k => k.version === kernel && k.platform === target);
        const original = path.join(project,zipPath(target));
        let from = original;
        if (options.kernelMode !== 'current') {
            assert(item, '后台未找到 Chrome ' + kernel + ' 的 ' + target + ' 下载记录。');
            from = await obtain(item,target,cache,original);
        }
        assert(exists(from), '缺少 ' + zipPath(target) + '，请同步后台资源。');
        const dest = path.join(dir,zipPath(target));
        copyRegular(from,dest);
        const md5 = await digest(dest);
        if (item) assert(md5 === item.md5.toLowerCase(), target + ' 的内核与后台记录不一致，请重新下载。');
        const other = kernels.find(k => k.md5.toLowerCase() === md5 && k.version !== kernel);
        assert(!other, target + ' 内核与所选分支声明的 Chrome 版本不一致。');
        const entries = command(dir,'/usr/bin/unzip',['-Z1',dest]);
        assert(!entries.split('\n').some(p => p.startsWith('/') || p.split('/').includes('..')), 'ZIP 包含越界路径。');
        const executable = target === 'arm64' || target === 'mac' ? 'SunBrowser.app/Contents/MacOS/SunBrowser'
            : target === 'linux_x64' ? 'SunBrowser' : 'sunbrowser.exe';
        assert(entries.toLowerCase().split('\n').some(p => p.replace(/^\.\//,'') === executable.toLowerCase()), target + ' ZIP 缺少浏览器主程序。');
        if (!item) {
            console.log(target + ' · 沿用项目 ZIP，未关联后台 MD5，正在校验压缩包。');
            command(dir,'/usr/bin/unzip',['-tq',dest], {timeout:180000});
        }
        if (target === 'mac' || target === 'arm64') {
            const plist = command(dir,'/usr/bin/unzip',['-p',dest,'SunBrowser.app/Contents/Info.plist']);
            const version = command(dir,'/usr/bin/plutil',['-extract','CFBundleShortVersionString','raw','-'],{input:Buffer.from(plist),stdio:['pipe','pipe','pipe']});
            assert(version.split('.')[0] === kernel, 'Chrome 版本不符，ZIP 为 ' + version + '，配置为 ' + kernel + '。');
        }
        assets[target] = md5;
        console.log(target + ' · Chrome ' + kernel + ' 校验通过');
    }
    updateVersions(dir,options.version,kernel,key);
    console.log('桌面壳 ' + options.version + ' · Chrome ' + kernel + ' · browserKey ' + key);
    return {client, clientHash: await digest(main,'sha256'),kernel,key,assets};
}

function canReuse(project, dir) {
    try {
        const locked = json(path.join(dir,'package-lock.json')).packages;
        const installed = json(path.join(project,'node_modules/.package-lock.json')).packages;
        const root = locked[''];
        if (!['dependencies','devDependencies'].every(group =>
            Object.keys(root[group] || {}).every(name => {
                const sub = 'node_modules/' + name;
                return json(path.join(project,sub,'package.json')).version === locked[sub].version;
            }))) return false;
        return Object.keys(installed).every(key => installed[key].version === locked[key]?.version) &&
            Object.entries(locked).every(([key, info]) => !key || info.optional || !!installed[key]);
    } catch { return false; }
}

function dependencies(project, dir) {
    if (canReuse(project,dir)) {
        console.log('依赖与 lockfile 匹配，复制到独立构建目录。');
        command(dir, '/bin/cp', ['-R',path.join(project,'node_modules'),dir], {timeout:240000});
    } else {
        console.log('依赖缺失或版本有变化，在独立目录安装依赖。');
        run(dir,'npm',[exists(path.join(dir,'package-lock.json')) ? 'ci' : 'install',
            '--include=dev','--no-fund','--no-audit']);
    }
    run(dir,'npm',['ls','electron','electron-builder','sharp','--depth=0']);
}

function configureMac(dir, targets, official) {
    const file = path.join(dir,'package.json');
    const pkg = json(file);
    for (const target of targets) {
        const {script,config} = builds[target];
        const configFile = path.join(dir,config);
        const yaml = read(configFile);
        assert(pkg.scripts?.[script]?.includes(config) && pkg.scripts[script].includes('electron-builder'),
            '当前分支缺少可识别的 ' + script + ' 配置。');
        if (official) {
            assert(/^afterSign:\s*buildGlobal\/icons\/notarize\.js\s*$/m.test(yaml) &&
                exists(path.join(dir,'buildGlobal/icons/notarize.js')), '未找到项目正式公证钩子，停止正式构建。');
            continue;
        }
        assert(/^mac:\s*$/m.test(yaml), '未找到 Mac 配置，无法禁用公证。');
        // Keep locale resources in the framework's signature, without signing each data file as code.
        const locales = yaml.includes('signIgnore:') ? '' :
            "\n  signIgnore:\n    - '/Electron Framework\\.framework/(?:Versions/(?:A|Current)/)?Resources/[^/]+\\.lproj/locale\\.pak$'";
        const local = yaml.replace(/^afterSign:[^\n]*\n/gm,'')
            .replace(/^  notarize:[^\n]*\n/gm,'').replace(/^publish:[^\n]*\n(?:[ \t]+[^\n]*\n)*/gm,'')
            .replace(/^mac:[ \t]*\r?$/m,() => 'mac:\n  notarize: false' + locales);
        fs.writeFileSync(configFile,'afterSign: null\npublish: null\nforceCodeSigning: true\n' + local);
    }
    if (!official) {
        if (pkg.build) {
            pkg.build.afterSign = null;
            pkg.build.publish = null;
            if (pkg.build.mac) pkg.build.mac.notarize = false;
        }
        writeJSON(file,pkg);
        // Guard against old branches that reference the hook from another configuration.
        for (const hook of ['build/icons/notarize.js','buildGlobal/icons/notarize.js']) {
            const dest = path.join(dir,hook);
            if (exists(dest)) {
                assert(fs.lstatSync(dest).isFile() && fs.realpathSync(dest).startsWith(fs.realpathSync(dir) + '/'), '公证钩子路径异常。');
                fs.writeFileSync(dest,"module.exports = async function localOnly() {};\n");
            }
        }
    }
}

function checkArtifacts(dir, target, version, official, output) {
    const spec = builds[target];
    const folder = path.join(dir,spec.script);
    const app = path.join(folder,target === 'mac' ? 'mac' : 'mac-arm64','AdsPower Global.app');
    const plist = path.join(app,'Contents/Info.plist');
    const value = name => command(dir,'/usr/bin/plutil',['-extract',name,'raw',plist]);
    assert(value('CFBundleShortVersionString') === version,'应用内的版本号与目标版本不符。');
    command(dir,'/usr/bin/lipo',['-verify_arch',spec.binary,path.join(app,'Contents/MacOS',value('CFBundleExecutable'))]);
    command(dir,'/usr/bin/codesign',['--verify','--deep','--strict',app],{timeout:240000});
    const signature = spawnSync('/usr/bin/codesign',['-dv','--verbose=2',app],{encoding:'utf8'});
    assert(signature.status === 0 && /Authority=Developer ID Application:/.test(signature.stderr), '未检测到 Developer ID 应用签名。');
    if (official) command(dir,'/usr/bin/xcrun',['stapler','validate',app],{timeout:120000});
    const base = 'AdsPower-Global-' + version + spec.suffix;
    const required = [base + '.dmg',base + '.zip'];
    for (const name of required) {
        assert(fs.statSync(path.join(folder,name)).size > 0, name + ' 为空。');
    }
    command(folder,'/usr/bin/hdiutil',['verify',required[0]],{timeout:300000});
    command(folder,'/usr/bin/unzip',['-tq',required[1]],{timeout:300000});
    const final = path.join(output,target);
    ensure(final);
    for (const name of [...required,...required.map(n => n + '.blockmap'),'latest-mac.yml']) {
        const from = path.join(folder,name);
        if (exists(from)) copyRegular(from,path.join(final,name));
    }
    console.log(target + ' · 版本、架构、Developer ID 签名、DMG 和 ZIP 校验通过' + (official ? '，Apple 公证票据有效。' : '。'));
}

async function main(request) {
    const project = fs.realpathSync(request.project);
    const info = inspect(project,request);
    if (request.action === 'inspect') return info;
    const {action,targets,official,work,output,cache} = request;
    assert(['check','prepare','build'].includes(action), '未知任务。');
    assert(request.sha === info.sha, '所选分支已更新，请刷新分支并确认版本。');
    assert(targets.length && targets.every(k => Object.hasOwn(builds,k)), '请至少选择一个 Mac 架构。');
    assert(process.platform === 'darwin', '需要在 Mac 上执行。');
    console.log('分支 ' + info.branch + ' · ' + info.sha.slice(0,10) + ' · 已提交代码');
    console.log('Node ' + process.version + ' · npm ' + command(project,'npm',['--version']) + ' · Electron ' + info.electron);
    const dir = path.join(work,'source');
    exportSource(project,info.sha,dir);
    if (action === 'check') {
        const reusable = canReuse(project,dir);
        console.log(reusable ? '项目依赖与锁文件匹配。' : '构建时将自动安装匹配依赖。');
        for (const target of targets) {
            const zip = path.join(project,zipPath(target));
            console.log(target + (exists(zip) ? ' · 项目内核 MD5 ' + await digest(zip) : ' · 项目缺少 chrome.zip，需先选择下载资源。'));
            for (const lib of ['better_sqlite3.node','node_sqlite3.node']) {
                assert(exists(path.join(dir,'static/browser',target,lib)), target + ' 缺少 ' + lib);
            }
        }
        configureMac(dir,targets,official);
        const identities = command(dir,'/usr/bin/security',['find-identity','-v','-p','codesigning']);
        assert(identities.includes('Developer ID Application:'), '钥匙串中没有可用的 Developer ID Application 证书。');
        if (official) command(dir,'/usr/bin/xcrun',['--find','notarytool']);
        console.log('已找到 Developer ID 签名证书，' + (official ? '正式模式使用项目 afterSign 钩子。' : '本地模式已关闭公证。'));
        return {version:info.version,branch:info.branch};
    }
    ensure(cache);
    const originalJS = await digest(path.join(dir,libFile),'sha256');
    const resources = await prepare(dir,request,project,cache);
    if (action === 'build' && official && request.version === info.version) {
        assert(originalJS === resources.clientHash && resources.kernel === info.kernel && resources.key === info.key,
            '随包资源已变化，请填写新的软件版本号后再打正式包。');
    }
    const record = {branch:info.branch,sha:info.sha,version:request.version,official:!!official,
        targets,created:new Date().toISOString(),...resources,completed:[]};
    ensure(output);
    writeJSON(path.join(output,'build.json'),record);
    if (action === 'prepare' || request.allPlatforms) {
        // Retaining the previous export provides a rollback without editing the user's checkout.
        const relativeFiles = ['package.json','package-lock.json',sourceFile,libFile,...Object.keys(record.assets).map(zipPath)];
        const exportDir = action === 'prepare' ? output : path.join(output,'resources');
        for (const name of relativeFiles) {
            const from = path.join(dir,name);
            if (exists(from)) copyRegular(from,path.join(exportDir,name));
        }
        console.log('已按项目目录导出资源和版本配置，原工程与此前导出均保留。');
        if (action === 'prepare') return record;
    }
    configureMac(dir,targets,official);
    dependencies(project,dir);
    const environment = {...process.env};
    if (!official) {
        for (const name of Object.keys(environment)) {
            if (name.startsWith('APPLE_') || name.startsWith('AC_')) delete environment[name];
        }
    }
    for (const target of targets) {
        const {script} = builds[target];
        console.log('开始构建 ' + target + ' · ' + (official ? '正式签名及 Apple 公证' : '仅本地签名'));
        run(dir,'npm',['run',script,'--','--publish','never'],environment);
        console.log('正在校验 ' + target + ' 的安装包…');
        checkArtifacts(dir,target,request.version,official,output);
        record.completed.push(target);
        writeJSON(path.join(output,'build.json'),record);
    }
    return record;
}

module.exports = {inspect,prepare,updateVersions,configureMac,main,validateResource,canReuse};
if (require.main === module) {
    const options = json(process.argv[2]);
    main(options).then(result => writeJSON(options.result,result)).catch(error => {
        console.error([error.message,error.cause?.message].filter(Boolean).join(' · ').slice(-2000));
        process.exitCode = 1;
    });
}
