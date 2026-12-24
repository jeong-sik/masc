import test from 'node:test'
import assert from 'node:assert/strict'
import { chmod, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { recordStudioDiagnostic } from '../studio-diagnostics.mjs'

test('a diagnostic counts as kept only when the worker says so', async t => {
  const folder = await mkdtemp(join(tmpdir(), 'studio-diagnostics-')), { PATH } = process.env
  t.after(async () => { process.env.PATH = PATH; await rm(folder, { recursive: true, force: true }) })
  const note = () => recordStudioDiagnostic(folder, 'dashboard', 'note_drag', 'ignored', 'read_only')
  process.env.PATH = folder
  await assert.rejects(note(), { studioCode: 'unavailable' })
  const worker = async does => {
    const file = join(folder, 'masc-addon-worker')
    await writeFile(file, `#!/bin/sh\nprintf '%s\\n' "$@" > '${folder}/asked'\n/bin/cat > '${folder}/sent'\n${does}\n`)
    await chmod(file, 0o755)
  }
  await worker(`echo '{"ok":true}'`)
  assert.deepEqual(await note(), { recorded: true })
  assert.equal(await readFile(join(folder, 'asked'), 'utf8'), `music-diagnostic\n${folder}\n`)
  assert.deepEqual(JSON.parse(await readFile(join(folder, 'sent'), 'utf8')),
    { surface: 'dashboard', event: 'note_drag', outcome: 'ignored', reason: 'read_only' })
  await worker('exit 0')
  await assert.rejects(note(), { studioCode: 'unavailable' })
  await worker('exit 1')
  await assert.rejects(note(), { studioCode: 'unavailable' })
  await worker('exit 2')
  await assert.rejects(note(), { studioCode: 'invalid' })
})
