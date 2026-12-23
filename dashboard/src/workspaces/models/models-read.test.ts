// @vitest-environment jsdom

import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { resourceCache } from '../../core/resource-cache'
import { makeSignedInSession } from '../../test-support/auth-session'
import { makeOrder, makeSettings, makeStep } from '../../test-support/model-settings'
import { lookAgain, modelsLine, modelsRead } from './models-read'
import { setContextCap } from './order-edits'
import { isUnheard } from './save-line'
import { useAsDefault } from './who-uses-edits'

const answer = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } })
const settings = (revision: string) => makeSettings({ revision, orders: ['main', 'quick'].map((name) => makeOrder(name, [makeStep('codex', 'sol')])) })

beforeEach(() => {
  authSession.value = makeSignedInSession({ role: 'admin' })
})

afterEach(() => {
  vi.unstubAllGlobals()
  modelsLine.clear()
  resourceCache.clearAll()
  resetAuthStateForTests()
  resetRelayEnvironmentForTest()
})

it('sends a change again on what a newer read brings, when that one took the place of its own', async () => {
  const sentOn: unknown[] = []
  let reads = 0
  let isOut = () => {}
  const out = new Promise<void>((resolve) => { isOut = resolve })
  vi.stubGlobal('fetch', vi.fn((url: RequestInfo | URL, init?: RequestInit) => {
    if (init?.method === 'POST') {
      const { expected_revision: revision } = JSON.parse(String(init.body))
      sentOn.push(revision)
      return Promise.resolve(revision === 'r2'
        ? answer({ ok: true, revision: 'r3', undo: null, keys_left: ['work'], warnings: [] })
        : answer({ ok: false, error: 'moved', code: 'revision_conflict' }, 409))
    }
    if (!String(url).includes('modelsScreenQuery')) return Promise.resolve(answer({}))
    reads += 1
    if (reads !== 2) return Promise.resolve(answer({ data: { modelSettings: settings(reads === 1 ? 'r1' : 'r2') } }))
    isOut()
    return new Promise<Response>(() => {})
  }))
  await modelsRead.refresh('mount')

  const saved = modelsLine.save(useAsDefault(settings('r1'), 'quick'))
  await out
  // The change stream is back, and with it every read is made again.
  resourceCache.invalidateAll()
  void modelsRead.refresh('sse')

  expect((await saved).kind).toBe('saved')
  expect(sentOn).toEqual(['r1', 'r2'])
  // What the server says it left behind is told in both languages.
  expect(modelsLine.undo.value?.warnings.map(({ ko, en }) => [ko, en].map((words) => words.includes('work')))).toEqual([[true, true]])
})

it.each<[string, unknown, unknown]>([
  ['stays when the next save changed nothing', [], [{ change: 'set_default', order: 'main' }]],
  ['goes with the next save when that one cannot be taken back', null, [{ change: 'set_context_cap', tokens: 1 }]],
])('has a way back that %s', async (_, undo, lastSent) => {
  const undos = [[{ change: 'set_default', order: 'main' }], undo]
  const sent: unknown[] = []
  vi.stubGlobal('fetch', vi.fn((url: RequestInfo | URL, init?: RequestInit) => {
    if (init?.method === 'POST') {
      sent.push(JSON.parse(String(init.body)).changes)
      return Promise.resolve(answer({ ok: true, revision: 'r2', undo: undos.shift() ?? null, keys_left: [], warnings: [] }))
    }
    if (!String(url).includes('modelsScreenQuery')) return Promise.resolve(answer({}))
    return Promise.resolve(answer({ data: { modelSettings: sent.length === 0 ? settings('r1') : { ...settings('r2'), defaultOrder: 'quick' } } }))
  }))
  await modelsRead.refresh('mount')
  await modelsLine.save(useAsDefault(settings('r1'), 'quick'))
  await modelsLine.save(setContextCap(1))
  await modelsLine.takeBack()
  expect(sent.at(-1)).toEqual(lastSent)
})

it('does not say that a change was not saved when the reads after it hang and fail', async () => {
  const out: { readonly fail: () => void; readonly answer: (settings: unknown) => void }[] = []
  let isSent = false
  vi.stubGlobal('fetch', vi.fn((url: RequestInfo | URL, init?: RequestInit) => {
    if (init?.method === 'POST') {
      isSent = true
      return Promise.reject(new TypeError('Failed to fetch'))
    }
    if (!String(url).includes('modelsScreenQuery')) return Promise.resolve(answer({}))
    if (!isSent) return Promise.resolve(answer({ data: { modelSettings: settings('r1') } }))
    return new Promise<Response>((resolve, reject) => {
      out.push({ fail: () => reject(new TypeError('Failed to fetch')), answer: (modelSettings) => resolve(answer({ data: { modelSettings } })) })
    })
  }))
  await modelsRead.refresh('mount')
  const saved = modelsLine.save(useAsDefault(settings('r1'), 'quick'))
  for (const nth of [0, 1]) {
    await vi.waitUntil(() => out.length > nth)
    // Another read waits for this one, so that its failure is not told.
    lookAgain()
    out[nth]?.fail()
  }
  await vi.waitUntil(() => isUnheard(modelsLine.now.peek()))
  await vi.waitUntil(() => out.length > 2)
  out[2]?.answer({ ...settings('r2'), defaultOrder: 'quick' })
  expect((await saved).kind).toBe('saved')
})
