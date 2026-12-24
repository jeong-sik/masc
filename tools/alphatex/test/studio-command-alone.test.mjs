import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { mkdtemp, mkdir, realpath, rm } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import test from 'node:test'
import { fileURLToPath } from 'node:url'
import * as alphaTab from '@coderline/alphatab'
import { build } from 'esbuild'
import { readScore } from '../score-reader.mjs'

test('one file with the Studio command opens a Guitar Pro score where no package is installed', async t => {
  // The command knows itself by its real path; the temporary folder of macOS is a link.
  const folder = await realpath(await mkdtemp(join(tmpdir(), 'studio-command-alone-')))
  t.after(() => rm(folder, { recursive: true, force: true }))
  const command = join(folder, 'studio-command.mjs'), projects = join(folder, 'projects')
  await mkdir(projects)
  await build({
    entryPoints: [fileURLToPath(new URL('../studio-command.mjs', import.meta.url))], outfile: command, bundle: true,
    format: 'esm', platform: 'node', target: 'node22', logLevel: 'silent',
    // Packages written with require ask for Node's own modules that way.
    banner: { js: "import { createRequire as requireFrom } from 'node:module'; const require = requireFrom(import.meta.url);" },
  })
  const run = request => {
    const { stdout, stderr } = spawnSync(process.execPath, [command, '--project-root', projects],
      { cwd: folder, input: JSON.stringify(request), encoding: 'utf8' })
    assert.equal(stderr, '')
    const answer = JSON.parse(stdout)
    assert.equal(answer.ok, true, answer.error)
    return answer.value
  }
  const { score } = readScore(String.raw`\title "Band" \track "Bass" :4 3.3 r r r | 5.3 r r r`)
  const data = Buffer.from(new alphaTab.exporter.Gp7Exporter().export(score)).toString('base64')
  const song = run({ op: 'import', data, name: 'bass.gp' })
  assert.deepEqual(song.tracks.map(track => track.name), ['Bass'])
  assert.equal(song.tracks[0].notes.length, 2)
  assert.equal(run({ op: 'export', id: song.id, format: 'original' }).data, data)
})
