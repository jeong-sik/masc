import { afterEach, expect, it, vi } from 'vitest'
import { observerHeaders } from '../../fixtures/observer/headers'
import { authSession, bumpSessionEpoch, currentSessionEpoch, resetAuthStateForTests } from '../core/auth'
import { resetObserverStateForTests, startObserverStream, stopObserverStream } from '../core/observer'
import { makeSignedInSession } from '../test-support/auth-session'
import { bindMusicStudio, refreshMusicInstallation } from './music'

afterEach(() => { stopObserverStream(); resetObserverStateForTests(); vi.unstubAllGlobals(); resetAuthStateForTests() })

it('sends only to the captured private Lane port and requires a confirmed receipt for this grant', async () => {
  const workspace = { base_path: '/workspace', masc_root: '/workspace/.masc' }
  let incarnation = 'first'
  let result: Record<string, unknown> = { total: 1, offset: 0, next_offset: null, items: ['existing'] }
  const received: unknown[] = []
  authSession.value = makeSignedInSession({ role: 'admin', csrfToken: 'test-csrf' })
  vi.stubGlobal('fetch', vi.fn(async (url: string, init: RequestInit) => {
    const json = (body: unknown) => Response.json(body)
    if (url === '/health?full=1') return json({ paths: workspace })
    if (url === '/api/v1/music/capabilities') return json({ protocol: 1, installed: true, revision: 'a'.repeat(64),
      companion_revision: { state: 'matches', revision: 'a'.repeat(64) },
      workspace, lanes: [{ instance_id: 'music', incarnation }] })
    if (url !== '/api/v1/lane-addons/operator') throw new Error('Unexpected URL ' + url)
    expect(init.credentials).toBe('same-origin')
    received.push(JSON.parse(String(init.body)))
    return json({ status: 'confirmed', result })
  }))
  const epoch = currentSessionEpoch()
  await refreshMusicInstallation(epoch)
  const { keeperAccess, recordDiagnostic } = await bindMusicStudio()
  expect(await keeperAccess!.list('song', 0)).toEqual({ items: ['existing'], next_offset: null })
  result = { project_id: 'different', keeper: 'music-sensei', enabled: true }
  await expect(keeperAccess!.set('song', 'music-sensei', true)).rejects.toThrow()
  expect(received.at(-1)).toEqual({
    mode: 'invoke', instance_id: 'music', expected_incarnation: 'first',
    arguments: { action: { kind: 'set_keeper_access', project_id: 'song', keeper: 'music-sensei', enabled: true } },
  })
  result = { recorded: true }
  await recordDiagnostic!('cpr_open', 'error', 'invalid_container')
  expect(received.at(-1)).toEqual({
    mode: 'invoke', instance_id: 'music', expected_incarnation: 'first',
    arguments: { action: { kind: 'record_diagnostic', event: 'cpr_open', outcome: 'error', reason: 'invalid_container' } },
  })
  result = { recorded: false }
  await expect(recordDiagnostic!('cpr_open', 'error', 'invalid_container')).rejects.toThrow()
  incarnation = 'replacement'
  await refreshMusicInstallation(epoch)
  await expect(keeperAccess!.list('song', 0)).rejects.toThrow()
  expect(received).toHaveLength(4)
  await expect(recordDiagnostic!('track_drag', 'unsupported', 'not_implemented')).rejects.toThrow()
  expect(received).toHaveLength(4)
  const fresh = await bindMusicStudio()
  bumpSessionEpoch()
  await expect(fresh.keeperAccess!.set('song', 'music-sensei', false)).rejects.toThrow()
  expect(received).toHaveLength(4)
})

it('tells the open Studio when the server has observed its Lane again', async () => {
  const workspace = { base_path: '/workspace', masc_root: '/workspace/.masc' }
  authSession.value = makeSignedInSession({ role: 'admin', csrfToken: 'test-csrf' })
  vi.stubGlobal('fetch', vi.fn(async (url: string) => {
    if (url === '/health?full=1') return Response.json({ paths: workspace })
    if (url === '/api/v1/music/capabilities') return Response.json({ protocol: 1, installed: true, revision: 'a'.repeat(64),
      companion_revision: { state: 'matches', revision: 'a'.repeat(64) }, workspace, lanes: [{ instance_id: 'music', incarnation: 'first' }] })
    throw new Error('Unexpected URL ' + url)
  }))
  await refreshMusicInstallation(currentSessionEpoch())
  let send: (frame: object) => void = () => {}
  const frames = new ReadableStream<Uint8Array>({ start(stream) {
    send = (frame) => stream.enqueue(new TextEncoder().encode('event: message\ndata: ' + JSON.stringify(frame) + '\n\n'))
  } })
  void startObserverStream({ fetchImpl: async () => new Response(frames, { headers: observerHeaders }), autoReconnect: false })
  const { follow } = await bindMusicStudio()
  const changed = vi.fn(), other = vi.fn()
  const unfollow = follow!(changed)
  const observed = (instance_id: string) => send({ type: 'workspace_dataset_changed', dataset: 'lane_addons', instance_id, visibility: 'workspace', ts_unix: 1 })
  observed('radio')
  observed('music')
  await vi.waitFor(() => expect(changed).toHaveBeenCalledOnce())
  unfollow()
  follow!(other)
  observed('music')
  await vi.waitFor(() => expect(other).toHaveBeenCalledOnce())
  expect(changed).toHaveBeenCalledOnce()
})

it('retains the Studio writer disposition and leaves a missing receipt unconfirmed', async () => {
  const workspace = { base_path: '/workspace', masc_root: '/workspace/.masc' }
  authSession.value = makeSignedInSession({ role: 'admin', csrfToken: 'test-csrf' })
  let reply: Record<string, unknown> = { ok: false, error: 'Invalid parts', code: 'invalid', save_disposition: 'rejected' }
  vi.stubGlobal('fetch', vi.fn(async (url: string) => {
    if (url === '/health?full=1') return Response.json({ paths: workspace })
    if (url === '/api/v1/music/command') return Response.json(reply)
    throw new Error('Unexpected URL ' + url)
  }))
  const { command } = await bindMusicStudio()
  await expect(command({ op: 'save' })).rejects.toMatchObject({ code: 'invalid', studioSaveDisposition: 'rejected' })
  reply = { ok: false, error: 'Could not confirm save', code: 'unavailable' }
  await expect(command({ op: 'save' })).rejects.toMatchObject({ code: 'unavailable', studioSaveDisposition: undefined })
})
