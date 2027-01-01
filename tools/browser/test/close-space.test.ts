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
import { TabFocus } from '../src/focus.ts'
import { Host } from '../src/host.ts'
import { home } from '../src/place.ts'
import { Protocol } from '../src/protocol.ts'
import type { Stored } from '../src/space.ts'

type FocusReply = (applied: boolean) => void
type Close = (target: string) => 'closed' | 'accepted' | 'refused' | 'error'

async function open(t: TestContext, headless = true) {
  const place = home(await mkdtemp(join(tmpdir(), 'tabs-')))
  let next = 0
  const attempts: string[] = []
  const focus: boolean[] = []
  const responses: {
    close: Close
    activate: (reply: () => void) => void
    focus: (enabled: boolean, reply: FocusReply) => void
  } = {
    close: () => 'closed', activate: reply => { reply() }, focus: (_enabled, reply) => { reply(true) },
  }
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
    } else if (method === 'Target.activateTarget') {
      responses.activate(() => protocol.arrived({ id, result: {} }))
    } else if (method === 'Extensions.loadUnpacked') {
      protocol.arrived({ id, error: { code: -1, message: 'no tab names in this test' } })
    } else if (method === 'Emulation.setFocusEmulationEnabled') {
      const enabled = params?.['enabled'] === true
      focus.push(enabled)
      responses.focus(enabled, applied => protocol.arrived(applied
        ? { id, result: {} } : { id, error: { code: -1, message: 'focus refused' } }))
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
  const host = await Host.start({ protocol, process: new ChildProcess(), ended: Promise.resolve() }, place, headless, { replaced: async () => false })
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
  const move = (targetId: string, url: string) => protocol.arrived({
    method: 'Target.targetInfoChanged', params: { targetInfo: { type: 'page', title: '', targetId, url } },
  })
  return { line, client, attempts, saved, responses, destroy, created, move, focus, host, place }
}

test('a missing activation answer releases control and a late answer cannot transfer it', { timeout: 12_000 }, async t => {
  const { line, responses, focus, saved } = await open(t, false)
  const asked = Promise.withResolvers<() => void>()
  responses.activate = reply => { asked.resolve(reply) }
  const request = line.call('handOffTaskSpace', [])
  const late = await asked.promise
  await assert.rejects(request, { code: 'EGO_OPERATION_FAILED', message: /Target.activateTarget/ })
  late()
  await line.call('useTaskSpace', [1])
  await line.call('listTabs', [])
  assert.equal((await saved())[0]?.ownership, 'agent')
  assert.deepEqual(focus, [true])
  responses.activate = reply => { reply() }
  await line.call('handOffTaskSpace', [])
  assert.equal((await saved())[0]?.ownership, 'agentDelegatedToUser')
  await line.call('takeOverTaskSpace', [])
  assert.deepEqual(focus, [true, false, true])
  await line.call('closeTaskSpace', [])
})

test('a popup joining its opener during a claim leaves the transfer unconfirmed', async t => {
  const { line, created, focus, responses, saved } = await open(t)
  await line.call('completeTaskSpace', [])
  const first = Promise.withResolvers<FocusReply>(), popup = Promise.withResolvers<FocusReply>()
  responses.focus = (_enabled, reply) => { first.resolve(reply) }
  const claim = line.call('claimTaskSpace', [1])
  const finish = await first.promise
  responses.focus = (_enabled, reply) => { popup.resolve(reply) }
  created('popup', 'https://example.org/popup', '1')
  const refuse = await popup.promise
  refuse(false)
  finish(true)
  await assert.rejects(claim, { code: 'EGO_OPERATION_FAILED', message: /tabs changed/ })
  assert.deepEqual(focus, [true, false, true, true])
  responses.focus = (_enabled, reply) => { reply(true) }
  await line.call('claimTaskSpace', [1])
  assert.deepEqual(focus, [true, false, true, true, true])
  assert.deepEqual((await saved())[0]?.pages.map(page => page.targetId), ['1', 'popup'])
})

test('a transfer waits for browser confirmation and prevents a conflicting change of control', async t => {
  const { line, client, focus, saved, responses, move } = await open(t)
  const peer = await client()
  await peer.call('useTaskSpace', [1])
  const asked = Promise.withResolvers<FocusReply>()
  responses.focus = (_enabled, reply) => { asked.resolve(reply) }
  let finished = false
  const completing = line.call('completeTaskSpace', []).then(() => { finished = true })
  const reply = await asked.promise
  move('1', 'https://example.org/during')
  await assert.rejects(peer.call('claimTaskSpace', [1]), { code: 'EGO_OPERATION_FAILED' })
  await assert.rejects(peer.call('closeTaskSpace', []), { code: 'EGO_OPERATION_FAILED' })
  assert.equal(finished, false)
  assert.deepEqual(focus, [true, false])
  reply(true)
  await completing
  assert.equal((await saved())[0]?.ownership, 'user')
  await assert.rejects(peer.call('listTabs', []), { code: 'EGO_TASK_SPACE_INACTIVE' })
})

test('a rejected change is not silently accepted or cached, and the person keeps control', async t => {
  const { line, focus, responses, move, saved, host } = await open(t)
  responses.focus = (_enabled, reply) => { reply(false) }
  await assert.rejects(line.call('completeTaskSpace', []), { code: 'EGO_OPERATION_FAILED', message: /focus refused/ })
  await assert.rejects(line.call('listTabs', []), { code: 'EGO_TASK_SPACE_INACTIVE' })
  assert.equal((await saved())[0]?.ownership, 'user')
  responses.focus = (_enabled, reply) => { reply(true) }
  move('1', 'https://example.org/after')
  await host.settled()
  assert.deepEqual(focus, [true, false, false])
})

test('giving a tab to a person follows an outstanding enable even if that enable failed', async () => {
  const enabled = Promise.withResolvers<number>()
  const sent: boolean[] = []
  const protocol: Protocol = new Protocol(({ params, id }) => {
    assert.ok(id !== undefined)
    const value = params?.['enabled'] === true
    sent.push(value)
    if (value) enabled.resolve(id)
    else protocol.arrived({ id, result: {} })
  })
  const focus = new TabFocus(), watched = Promise.resolve('session')
  focus.set(true, watched, protocol)
  const id = await enabled.promise
  focus.set(false, watched, protocol)
  focus.set(false, watched, protocol)
  assert.deepEqual(sent, [true])
  protocol.arrived({ id, error: { code: -1, message: 'unconfirmed' } })
  await focus.pending
  assert.deepEqual(sent, [true, false])
  focus.set(false, watched, protocol)
  assert.equal(focus.pending, undefined)
})

test('a transfer reports an unsaved owner and does not restore the former owner implicitly', async t => {
  const { line, place, saved, focus } = await open(t)
  const path = place.spaces
  place.spaces = join(place.folder, 'unavailable', 'spaces')
  await assert.rejects(line.call('completeTaskSpace', []), { code: 'EGO_OPERATION_FAILED', message: /saving failed/ })
  await assert.rejects(line.call('listTabs', []), { code: 'EGO_TASK_SPACE_INACTIVE' })
  place.spaces = path
  await line.call('claimTaskSpace', [1, 'recovered'])
  const [stored] = await saved()
  assert.deepEqual([stored?.ownership, stored?.name], ['agent', 'recovered'])
  assert.deepEqual(focus, [true, false, true])
})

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
