import assert from 'node:assert/strict'
import { EventEmitter } from 'node:events'
import { mkdtemp, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { PassThrough } from 'node:stream'
import test from 'node:test'
import { openStudioProject } from '../music-workbench.mjs'
import { studioCommand } from '../studio-command.mjs'
import { powerTabFixture } from './powertab-fixture.mjs'

async function fixture(t, embedded = false) {
  const root = await mkdtemp(join(tmpdir(), 'studio-ptb-keys-'))
  const controller = new AbortController(), modes = []
  const terminal = new EventEmitter()
  const shown = Promise.withResolvers()
  terminal.stdin = Object.assign(new PassThrough(), {
    isTTY: true, isRaw: embedded,
    setRawMode(active) { modes.push(active); this.isRaw = active },
  })
  terminal.stdout = Object.assign(new EventEmitter(), {
    isTTY: true, columns: 42, rows: 12, write() { shown.resolve() },
  })
  t.after(async () => {
    controller.abort()
    terminal.stdin.destroy()
    await rm(root, { recursive: true, force: true })
  })
  const name = '--full study.PTB', path = join(root, name)
  const bytes = powerTabFixture({ guitar: { systems: [{ upper: [{ at: 0, duration: 4, notes: [{ packed: 0 }] }] }, {}] } })
  await writeFile(path, bytes)
  const projectRoot = join(root, 'projects')
  const start = (source = path) => openStudioProject({ kind: 'studio-import', path: source },
    { projectRoot, embedded, signal: controller.signal }, terminal)
  const projects = async () => (await studioCommand(projectRoot, { op: 'list' })).projects
  const displayed = async request => {
    const prompted = await Promise.race([shown.promise.then(() => true), request.then(() => false)])
    assert.equal(prompted, true)
  }
  const closed = () => {
    assert.equal(terminal.stdin.listenerCount('keypress'), 0)
    assert.equal(terminal.stdout.listenerCount('resize'), 0)
    assert.equal(terminal.listenerCount('SIGINT'), 0)
    assert.equal(terminal.stdin.isRaw, embedded)
    assert.deepEqual(modes, embedded ? [] : [true, false])
  }
  return { name, path, bytes, start, projects, displayed, closed, controller, terminal }
}

for (const [embedded, key, firstBar, tick] of [[false, 'p', 'pickup', 960], [true, 'F', 'full', 3840]]) {
  test('uses the original bytes when choosing ' + firstBar + ' in the terminal', async t => {
    const f = await fixture(t, embedded), request = f.start()
    await f.displayed(request)
    assert.deepEqual(await f.projects(), [])
    await writeFile(f.path, 'changed on disk')
    f.terminal.stdin.emit('keypress', key, { name: key })
    const project = await request
    assert.equal(project.firstBar, firstBar)
    assert.equal(project.bars[1].tick, tick)
    assert.deepEqual(project.source, { name: f.name, data: Buffer.from(f.bytes).toString('base64') })
    assert.equal((await f.projects()).length, 1)
    f.closed()
  })
}

test('escape and navigation cancellation leave no partially imported project or key listener', async t => {
  for (const abort of [false, true]) {
    const f = await fixture(t), request = f.start()
    await f.displayed(request)
    if (abort) {
      f.controller.abort()
      await assert.rejects(request, { name: 'AbortError' })
    } else {
      f.terminal.stdin.emit('keypress', '', { name: 'escape' })
      assert.equal(await request, null)
    }
    f.terminal.stdin.emit('keypress', 'p', { name: 'p' })
    assert.deepEqual(await f.projects(), [])
    f.closed()
  }
})

test('does not infer a choice from a path or prompt for an unrelated format', async t => {
  const f = await fixture(t)
  f.terminal.stdin.isTTY = false
  await assert.rejects(f.start(), { code: 'PTB_FIRST_BAR', studioSaveDisposition: 'rejected' })
  const tex = f.path + '.atex'
  await writeFile(tex, ':1 0.1')
  const other = await f.start(tex)
  assert.equal(other.source.name, f.name + '.atex')
  assert.equal(other.firstBar, undefined)
  assert.equal(other.gpSource, undefined)
  assert.equal((await f.projects()).length, 1)
})
