// Drive the host through the same socket as a script. Chromium answers
// commands and announces a tab's disappearance independently.
import assert from 'node:assert/strict'
import { ChildProcess } from 'node:child_process'
import { once } from 'node:events'
import { mkdtemp, readFile, rm } from 'node:fs/promises'
import { createConnection, createServer } from 'node:net'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { test, type TestContext } from 'node:test'
import { over, type Line } from '../src/client.ts'
import { Host } from '../src/host.ts'
import { home } from '../src/place.ts'
import { Protocol } from '../src/protocol.ts'
import type { Stored } from '../src/space.ts'

type Close = (target: string) => 'closed' | 'accepted' | 'refused' | 'error'

async function open(t: TestContext) {
  const place = home(await mkdtemp(join(tmpdir(), 'tabs-')))
  let next = 0
  const attempts: string[] = []
  const responses: { close: Close } = { close: () => 'closed' }
  const destroy = (targetId: string) => protocol.arrived({ method: 'Target.targetDestroyed', params: { targetId } })
  const created = (targetId: string, url: string, openerId?: string) => protocol.arrived({
    method: 'Target.targetCreated', params: { targetInfo: { type: 'page', title: '', targetId, url, openerId } },
  })
  const protocol: Protocol = new Protocol(({ method, params, id }) => {
    assert.ok(id !== undefined)
    if (method === 'Target.createTarget') {
      const targetId = String(++next)
      created(targetId, String(params?.['url']))
      protocol.arrived({ id, result: { targetId } })
    } else if (method === 'Target.closeTarget') {
      const targetId = String(params?.['targetId'])
      attempts.push(targetId)
      const reply = responses.close(targetId)
      if (reply === 'error') { protocol.arrived({ id, error: { code: -1, message: 'the tab stayed open' } }); return }
      if (reply === 'closed') destroy(targetId)
      protocol.arrived({ id, result: { success: reply !== 'refused' } })
    } else if (method === 'Target.attachToBrowserTarget' || method === 'Target.attachToTarget') {
      protocol.arrived({ id, result: { sessionId: String(id) } })
    } else protocol.arrived({ id, result: {} })
  })
  const host = await Host.start({ protocol, process: new ChildProcess(), ended: Promise.resolve() }, place, true, { replaced: async () => false })
  const server = createServer(socket => { void host.serve(socket) })
  const lines: Line[] = []
  t.after(async () => {
    for (const line of lines) line.close()
    await new Promise<void>(resolve => { server.close(() => resolve()) })
    await host.settled()
    await rm(place.folder, { recursive: true, force: true })
  })
  server.listen(place.socket)
  await once(server, 'listening')
  const client = async () => {
    const socket = createConnection(place.socket)
    await once(socket, 'connect')
    const line = over(socket)
    lines.push(line)
    return line
  }
  const line = await client()
  await line.call('createTaskSpace', ['draft'])
  await line.call('useTaskSpace', [1])
  const saved = async () => (JSON.parse(await readFile(place.spaces, 'utf8')) as { spaces: Stored[] }).spaces
  return { line, client, attempts, saved, responses, destroy, created, host, place }
}

test('a partial close preserves its surviving tab and its saved page', async t => {
  const { line, attempts, saved, responses, host } = await open(t)
  await line.call('createTab', ['https://example.org/a'])
  await line.call('createTab', ['https://example.org/b'])
  responses.close = target => target === '3' ? 'error' : 'closed'
  await assert.rejects(line.call('closeTaskSpace', []), { code: 'EGO_OPERATION_FAILED' })
  assert.deepEqual(attempts, ['1', '2', '3'])
  assert.deepEqual(await line.call('listTabs', []), { tabs: [
    { index: 0, active: true, title: '', targetId: '3', url: 'https://example.org/b' },
  ] })
  await host.settled()
  assert.deepEqual((await saved()).map(space => space.pages), [[{ targetId: '3', url: 'https://example.org/b' }]])
})

test('a refusal leaves the space usable and a second request can close it', async t => {
  const { line, responses, attempts, saved } = await open(t)
  responses.close = () => 'refused'
  await assert.rejects(line.call('closeTaskSpace', []), { code: 'EGO_OPERATION_FAILED' })
  await line.call('useTaskSpace', [1])
  responses.close = () => 'closed'
  await line.call('closeTaskSpace', [])
  assert.deepEqual(attempts, ['1', '1'])
  assert.deepEqual(await saved(), [])
  await assert.rejects(line.call('useTaskSpace', [1]), { code: 'EGO_TASK_SPACE_NOT_FOUND' })
})

test('acceptance does not finish a close, and another client cannot add a tab while closing', async t => {
  const { line, responses, client, attempts, saved, destroy } = await open(t)
  const peer = await client()
  await peer.call('useTaskSpace', [1])
  const asked = Promise.withResolvers<void>()
  responses.close = () => { asked.resolve(); return 'accepted' }
  let finished = false
  const closing = line.call('closeTaskSpace', []).then(() => { finished = true })
  await asked.promise
  await assert.rejects(peer.call('createTab', ['about:blank']), { code: 'EGO_OPERATION_FAILED' })
  assert.equal(finished, false)
  destroy('1')
  await closing
  assert.deepEqual(attempts, ['1'])
  assert.deepEqual(await saved(), [])
  assert.deepEqual(await peer.call('listTaskSpaces', []), { taskSpaces: [] })
})

test('a missing event cannot remove the tab or report a successful close', async t => {
  const { line, responses, attempts } = await open(t)
  responses.close = () => 'accepted'
  await assert.rejects(line.call('closeTaskSpace', []), { code: 'EGO_OPERATION_FAILED' })
  assert.deepEqual(attempts, ['1'])
  assert.deepEqual(await line.call('listTabs', []), { tabs: [
    { index: 0, active: true, title: '', targetId: '1', url: 'about:blank' },
  ] })
})

test('failure to write the space list is reported after the tabs close', async t => {
  const { line, attempts, place } = await open(t)
  place.spaces = join(place.folder, 'unavailable', 'spaces')
  await assert.rejects(line.call('closeTaskSpace', []), { code: 'EGO_OPERATION_FAILED' })
  assert.deepEqual(attempts, ['1'])
  assert.deepEqual(await line.call('listTaskSpaces', []), { taskSpaces: [] })
})

test('a page opened by a closing tab stays listed, without a close command of its own', async t => {
  const { line, responses, attempts, created } = await open(t)
  responses.close = id => { created('new', 'https://example.org/next', id); return 'closed' }
  await assert.rejects(line.call('closeTaskSpace', []), { code: 'EGO_OPERATION_FAILED' })
  assert.deepEqual(attempts, ['1'])
  assert.deepEqual(await line.call('listTabs', []), { tabs: [
    { index: 0, active: true, title: '', targetId: 'new', url: 'https://example.org/next' },
  ] })
})
