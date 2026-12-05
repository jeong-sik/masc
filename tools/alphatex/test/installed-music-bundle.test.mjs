import test from 'node:test'
import assert from 'node:assert/strict'
import { mkdtemp, readFile, readdir, mkdir, copyFile, symlink, rename, rm } from 'node:fs/promises'
import { spawnSync } from 'node:child_process'
import { fileURLToPath } from 'node:url'
import { dirname, join } from 'node:path'
import { tmpdir } from 'node:os'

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
    const bundled = spawnSync(process.execPath, [join(root, 'bundle-studio.mjs'), join(source, 'studio-web', 'studio.mjs')], { cwd: root, encoding: 'utf8' })
    assert.equal(bundled.status, 0, bundled.stderr)
    // The deployed host only needs to serve the entry module and stylesheet.
    const offline = ['audio-editor.mjs', 'piano-roll.mjs', 'cubase-project.mjs', 'cubase-archive.mjs', 'cubase-timeline.mjs', 'cubase-arrange.mjs', 'cubase-audio.mjs', 'cubase-midi.mjs', 'cubase-event-details.mjs', 'cubase-wave-summary.mjs']
    for (const name of offline) await rename(join(root, 'studio-web', name), join(root, 'studio-web', name + '.offline'))
    const entry = await readFile(join(root, 'studio-web', 'studio.mjs'))
    // A data URL has no sibling files; module initialization catches external
    // static imports. The bundle step resolves the lazy editor imports too.
    const web = await import('data:text/javascript;base64,' + entry.toString('base64'))
    assert.equal(typeof web.mountStudio, 'function')
    // The host's own modules read Cubase projects through studio-web, which
    // the installer ships; only the browser does without it.
    for (const name of offline) await rename(join(root, 'studio-web', name + '.offline'), join(root, 'studio-web', name))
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
