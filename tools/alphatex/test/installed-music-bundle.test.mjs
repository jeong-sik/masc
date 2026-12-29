import test from 'node:test'
import assert from 'node:assert/strict'
import { appendFile, mkdtemp, readFile, readdir, mkdir, copyFile, symlink, rename, rm } from 'node:fs/promises'
import { spawnSync } from 'node:child_process'
import { fileURLToPath } from 'node:url'
import { dirname, join } from 'node:path'
import { tmpdir } from 'node:os'

test('the installed revision follows changes to the Studio stylesheet and the GP reader', async t => {
  const repo = fileURLToPath(new URL('../../../', import.meta.url))
  const root = await mkdtemp(join(tmpdir(), 'masc-music-revision-'))
  t.after(() => rm(root, { recursive: true, force: true }))
  const copy = async path => {
    const to = join(root, path)
    await mkdir(dirname(to), { recursive: true })
    await copyFile(join(repo, path), to)
  }
  const script = 'scripts/install-alphatex.sh'
  for (const path of [script, 'tools/vst/host.py', 'tools/vst/requirements.lock', 'dashboard/src/lib/sse-wire.mjs',
    'tools/alphatex/package.json', 'tools/alphatex/pnpm-lock.yaml', 'tools/alphatex/pnpm-workspace.yaml',
    'tools/alphatex/alphatab-studio.patch', 'tools/alphatex/native/Info.plist', 'tools/alphatex/native/ICU-LICENSE.txt',
    'tools/alphatex/native/alsa/alsa.h', 'tools/alphatex/native/alsa/module.modulemap']) await copy(path)
  for (const folder of ['tools/alphatex', 'tools/alphatex/native', 'tools/alphatex/native/linux', 'tools/alphatex/studio-web']) {
    for (const file of await readdir(join(repo, folder), { withFileTypes: true })) {
      if (file.isFile() && /\.(mjs|py|swift|css)$/.test(file.name)) await copy(join(folder, file.name))
    }
  }
  const revision = folder => {
    const result = spawnSync('sh', [join(folder, script), '--revision'], { encoding: 'utf8' })
    assert.equal(result.status, 0, result.stderr)
    return result.stdout.trim()
  }
  const installed = revision(repo)
  assert.equal(revision(root), installed)
  await appendFile(join(root, 'tools/alphatex/studio-web/score-surface.css'), '\n.ms-sheet { color: navy }\n')
  const restyled = revision(root)
  assert.notEqual(restyled, installed)
  await appendFile(join(root, 'tools/alphatex/alphatab-studio.patch'), '\n')
  assert.notEqual(revision(root), restyled)
})

// Exercise copied runtime modules, rather than a checkout import or a text
// assertion that a particular filename appears in the installer.
test('declared installed music bundle loads its real editors and cannot borrow missing local modules from the checkout', async () => {
  const source = fileURLToPath(new URL('../', import.meta.url))
  const installer = await readFile(new URL('../../../scripts/install-alphatex.sh', import.meta.url), 'utf8')
  const seed = /^runtime_files='([^']+)'$/m.exec(installer)
  assert.ok(seed, 'Installer must declare its runtime files')
  // The installer ships this seed plus every top-level module and native
  // Swift source except its test harnesses (rule-based since #55652, which
  // replaced the hand-kept list). Mirror the same rule here so the bundle
  // equals a real install.
  const files = [...new Set(seed[1].split(/\s+/))]
  for (const entry of await readdir(source, { withFileTypes: true })) {
    if (entry.isFile() && /\.(mjs|py)$/.test(entry.name)) files.push(entry.name)
  }
  for (const entry of await readdir(join(source, 'native'), { withFileTypes: true }).catch(() => [])) {
    if (entry.isFile() && entry.name.endsWith('.swift') && !entry.name.startsWith('test-')) files.push(join('native', entry.name))
  }
  for (const entry of await readdir(join(source, 'studio-web'), { withFileTypes: true })) {
    if (entry.isFile() && entry.name.endsWith('.mjs')) files.push(join('studio-web', entry.name))
  }
  const root = await mkdtemp(join(tmpdir(), 'masc-installed-music-'))
  const run = () => spawnSync(process.execPath, ['--input-type=module', '--eval', `
    import assert from 'node:assert/strict';
    import {pathToFileURL} from 'node:url';
    import {join} from 'node:path';
    const root=process.argv[1];
    for(const name of ['sequencer-tui.mjs','arrangement-tui.mjs','music-workbench.mjs'])
      await import(pathToFileURL(join(root,name)));
    const {newEditor,editorCommand}=await import(pathToFileURL(join(root,'sequencer-editor.mjs')));
    let editor=newEditor();
    for(const line of ['note C4 8.3 1/3 91','select-all','quantize-notes 1/3'])
      editor=editorCommand(editor,line).editor;
    assert.deepEqual(editor.project.tracks[0].notes.map(n=>[n.start,n.duration,n.velocity]),[[8000,320,91]]);
  `, root], { cwd: root, encoding: 'utf8' })
  try {
    for (const file of files) {
      const target = join(root,file)
      await mkdir(dirname(target),{recursive:true})
      await copyFile(join(source,file),target)
    }
    // Only third-party dependencies are shared. Every relative application
    // module must resolve inside the copied runtime in a fresh Node process.
    await symlink(join(source,'node_modules'),join(root,'node_modules'),process.platform === 'win32' ? 'junction' : 'dir')
    const complete = run()
    assert.equal(complete.status,0,complete.stderr)
    for (const file of ['tick-units.mjs','note-quantize.mjs','note-overlap.mjs']) {
      await rename(join(root,file),join(root,file+'.absent'))
      const missing = run()
      assert.notEqual(missing.status,0)
      assert.match(missing.stderr,/ERR_MODULE_NOT_FOUND/)
      assert.ok(missing.stderr.includes(file),missing.stderr)
      await rename(join(root,file+'.absent'),join(root,file))
    }
  } finally { await rm(root,{recursive:true,force:true}) }
})
