import test from 'node:test'
import assert from 'node:assert/strict'
import { bindArrangementPort } from '../studio-web/arrangement-port.mjs'

test('proposal delivery awaits the exact durable Keeper receipt and retries with the same operation', async t => {
  const origin = 'https://music.example'
  const revision = 'a'.repeat(64)
  const url = origin + '/ws/band/api/v1/music/assets/' + revision + '/studio.mjs'
  const oldLocation = globalThis.location
  globalThis.location = new URL(origin)
  t.after(() => { if (oldLocation) globalThis.location = oldLocation; else delete globalThis.location })
  const request = { project_id: 'song', request_id: 'take-1', keeper: 'band-keeper', state: 'requested' }
  let workspace = { base_path: '/band', masc_root: '/band/.masc' }
  let incarnation = 'lane', responseFor = 'other', chatState = 'Running'
  const deliveries = []
  t.mock.method(globalThis, 'fetch', async (path, init) => {
    assert.equal(init.credentials, 'same-origin')
    assert.equal(init.redirect, 'error')
    assert.ok(path.startsWith('/ws/band/'))
    switch (path.slice('/ws/band'.length)) {
      case '/auth/session': return Response.json({ user_id: 'musician', csrf_token: 'test' })
      case '/api/v1/music/capabilities': return Response.json({ protocol: 1, installed: true, revision, workspace,
        lanes: [{ instance_id: 'music', incarnation }] })
      case '/api/v1/lane-addons/operator': {
        const body = JSON.parse(init.body)
        assert.equal(body.expected_incarnation, 'lane')
        assert.equal(init.headers['X-Masc-CSRF-Token'], 'test')
        assert.deepEqual(body.arguments.action, { kind: 'get_arrangement', project_id: 'song', request_id: 'take-1' })
        return Response.json({ status: 'confirmed', result: request })
      }
      case '/api/v1/keepers/chat/stream': {
        const body = JSON.parse(init.body)
        assert.deepEqual(body.expected_workspace, workspace)
        assert.equal(body.name, request.keeper)
        deliveries.push(body)
        const frame = { type: 'RUN_STARTED', threadId: 'keeper:' + request.keeper,
          metadata: { masc: { operationId: responseFor ?? body.request_id, state: chatState } } }
        return new Response('retry: 3000\n\ndata: ' + JSON.stringify(frame) + '\n\n', { headers: { 'Content-Type': 'text/event-stream' } })
      }
      default:
        if (path.endsWith('/chat/operations/' + deliveries.at(-1)?.request_id))
          return Response.json({ schema: 'masc.keeper_chat_operation.v1', operation_id: deliveries.at(-1).request_id, state: chatState })
        throw Error(path)
    }
  })
  const signal = new AbortController().signal
  assert.equal(bindArrangementPort(url.replace(origin, 'https://elsewhere.example'), signal), undefined)
  await assert.rejects(bindArrangementPort(url, signal).notify(request), /권한/)
  let granted = true, unavailable = false
  const access = {
    async list(id, offset, bound) {
      assert.equal(id, request.project_id)
      assert.equal(bound, signal)
      if (!offset) return { items: ['other'], next_offset: 1 }
      assert.equal(offset, 1)
      if (unavailable) throw new Error('Invalid Keeper page')
      return { items: granted ? [request.keeper] : ['another'], next_offset: null }
    },
  }
  const port = bindArrangementPort(url, signal, access)
  await assert.rejects(port.notify(request), /다른 Keeper/)
  responseFor = null
  granted = false
  await assert.rejects(port.notify(request), /초대한 Keeper/)
  granted = true
  unavailable = true
  await assert.rejects(port.notify(request), /Invalid Keeper page/)
  assert.equal(deliveries.length, 1)
  unavailable = false
  await port.notify(request)
  assert.deepEqual(deliveries[0], deliveries[1])
  assert.equal(await port.delivery(request), 'waiting')
  chatState = 'Failed'
  assert.equal(await port.delivery(request), 'ended')
  await assert.rejects(port.notify(request), /종료/)
  incarnation = 'replacement'
  await assert.rejects(port.notify(request), /연결/)
  incarnation = 'lane'
  workspace = { base_path: '/other', masc_root: '/other/.masc' }
  await assert.rejects(port.notify(request), /연결/)
  assert.equal(deliveries.length, 3)
})
