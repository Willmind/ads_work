import { readFile, mkdir, copyFile, cp, writeFile, readdir, stat } from 'node:fs/promises';
import { createHash } from 'node:crypto';
import { execFileSync } from 'node:child_process';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

// Packaging only; never claims Windows-native QA was executed on this host.
const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../..');
const version = (await readFile(path.join(root, 'windows/Directory.Build.props'), 'utf8')).match(/<Version>([0-9.]+)<\/Version>/)[1];
const publish = path.resolve(process.argv[2] || path.join(root, `.build/windows-publish-${version}`));
const name = `AdsWork-Tools-Windows-x64-${version}`;
const dist = path.join(root, 'dist');
const packageDir = path.join(dist, name);
const zip = path.join(dist, `${name}.zip`);
for (const output of [packageDir, zip]) {
  try { await stat(output); throw new Error(`Refusing to overwrite existing release: ${output}`); }
  catch (error) { if (error.code !== 'ENOENT') throw error; }
}
const files = ['AdsWorkJsManager.exe', 'WebView2Loader.dll', 'MicrosoftEdgeWebview2Setup.exe'];
const sha256 = data => createHash('sha256').update(data).digest('hex');
const installerHash = (await readFile(path.join(root, 'windows/JsLocalManager/RuntimeInstaller.cs'), 'utf8')).match(/[0-9a-f]{64}/)[0];
if (sha256(await readFile(path.join(publish, files[2]))) !== installerHash) throw new Error('WebView2 bootstrapper hash mismatch');
for (const file of files.slice(0, 2)) {
  const binary = await readFile(path.join(publish, file));
  const pe = binary.readUInt32LE(0x3c);
  if (binary.toString('ascii', pe, pe + 4) !== 'PE\0\0' || binary.readUInt16LE(pe + 4) !== 0x8664)
    throw new Error(`Not a Windows x64 PE: ${file}`);
}
await mkdir(packageDir);
for (const file of files) await copyFile(path.join(publish, file), path.join(packageDir, file));
for (const file of ['README.md', 'VERIFICATION.md']) await copyFile(path.join(root, 'windows', file), path.join(packageDir, file));
await cp(path.join(root, 'windows/Licenses'), path.join(packageDir, 'Licenses'), { recursive: true });
await copyFile(path.join(root, 'Shared/WebUI/lucide.LICENSE.txt'), path.join(packageDir, 'Licenses/Lucide.LICENSE.txt'));
async function inventory(folder, prefix = '') {
  const result = [];
  for (const entry of await readdir(folder, { withFileTypes: true })) {
    const name = prefix + entry.name;
    if (entry.isSymbolicLink()) throw new Error('Release must not contain symbolic links');
    if (entry.isDirectory()) result.push(...await inventory(path.join(folder, entry.name), name + '/'));
    else if (entry.isFile()) result.push(name);
  }
  return result;
}
const releaseFiles = (await inventory(packageDir)).sort();
if (releaseFiles.some(file => /\.pem$|settings\.json$|known-hosts\.json$|\.png$|\.pdb$/i.test(file))) throw new Error('Unexpected private/test/debug file in release');
const sums = await Promise.all(releaseFiles.map(async file => `${sha256(await readFile(path.join(packageDir, file)))}  ${file}`));
await writeFile(path.join(packageDir, 'SHA256SUMS.txt'), sums.join('\n') + '\n');
execFileSync('/usr/bin/zip', ['-X', '-q', '-r', zip, name], { cwd: dist, stdio: 'inherit' });
const zipHash = sha256(await readFile(zip));
await writeFile(zip + '.sha256', `${zipHash}  ${path.basename(zip)}\n`);
console.log(JSON.stringify({ zip, files: releaseFiles.length + 1, sha256: zipHash, windowsNativeQA: 'Not run on this Mac; see VERIFICATION.md' }, null, 2));
