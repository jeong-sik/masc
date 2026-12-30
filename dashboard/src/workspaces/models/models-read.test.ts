// @vitest-environment jsdom

import { cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { resourceCache } from '../../core/resource-cache'
import { html } from '../../lib/html'
import { makeSignedInSession } from '../../test-support/auth-session'
import { makeOrder, makeSettings, makeStep } from '../../test-support/model-settings'
import { lookAgain, modelsLine, modelsRead } from './models-read'
import { ModelsScreen } from './models-screen'
import { setContextCap } from './order-edits'
import { isUnheard } from './save-line'
import { useAsDefault } from './who-uses-edits'

const answer = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } })
const settings = (revision: string) => makeSettings({ revision, orders: ['main', 'quick'].map((name) => makeOrder(name, [makeStep('codex', 'sol')])) })

beforeEach(() => {
  authSession.value = makeSignedInSession({ role: 'admin' })
})

afterEach(() => {
  cleanup()
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
  modelsLine.clear()
  resourceCache.clearAll()
  resetAuthStateForTests()
  resetRelayEnvironmentForTest()
})

it.each([
  ['has a corrected file read in with one press', false, [{ expected_revision: 'corrected', changes: [] }]],
  ['leaves a running server with what it has', true, []],
])('%s where the settings could not be read', async (_, running, saves) => {
  const sent: unknown[] = []
  let isCorrected = false
  vi.stubGlobal('ResizeObserver', class { observe() {} disconnect() {} })
  vi.stubGlobal('fetch', vi.fn((url: RequestInfo | URL, init?: RequestInit) => {
    if (init?.method === 'POST') {
      sent.push(JSON.parse(String(init.body)))
      return Promise.resolve(answer({ ok: true, revision: 'r2', undo: null, keys_left: [], warnings: [] }))
    }
    if (!String(url).includes('modelsScreenQuery')) return Promise.resolve(answer({}))
    if (!isCorrected) return Promise.resolve(answer({ data: null, errors: [{ message: '[runtime.lanes] is no table MASC reads' }] }))
    return Promise.resolve(answer({ data: { modelSettings: sent.length === 0 ? { ...settings('r1'), running, changedRevision: 'corrected' } : settings('r2') } }))
  }))
  render(html`<${ModelsScreen} onNavigate=${() => {}} />`)
  const again = await screen.findByRole('button', { name: '다시 불러오기' })
  isCorrected = true
  fireEvent.click(again)
  await waitFor(() => expect(modelsLine.now.value).toBeNull())
  expect(sent).toMatchObject(saves)
  // One that runs takes it in only when the person asks for just that.
  await waitFor(() => expect(screen.queryAllByRole('button', { name: /불러오기/ }).length > 0).toBe(running))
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
  expect(modelsLine.told.value?.warnings.map(({ ko, en }) => [ko, en].map((words) => words.includes('work')))).toEqual([[true, true]])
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
  await modelsLine.go('back')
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

it('ends what was chosen from a file once another one is read, with no screen open, and not when a read fails', async () => {
  let revision: string | null = 'r1'
  vi.stubGlobal('fetch', vi.fn((url: RequestInfo | URL) => {
    if (!String(url).includes('modelsScreenQuery')) return Promise.resolve(answer({}))
    return revision === null ? Promise.reject(new TypeError('Failed to fetch')) : Promise.resolve(answer({ data: { modelSettings: settings(revision) } }))
  }))
  const read = (next: string | null) => {
    revision = next
    return modelsRead.refresh('manual')
  }
  await read('r1')
  const chosen = modelsLine.fileChanged.peek()
  await read(null)
  await read('r1')
  expect(modelsLine.fileChanged.peek()).toBe(chosen)
  expect(chosen.aborted).toBe(false)
  await read('r2')
  await read('r1')
  expect(chosen.aborted).toBe(true)
  expect(modelsLine.fileChanged.peek().aborted).toBe(false)
})

function trackAnswerSubscribers() {
  let active = 0
  const original = modelsRead.answers.subscribe.bind(modelsRead.answers)
  vi.spyOn(modelsRead.answers, 'subscribe').mockImplementation((fn) => {
    active += 1
    let removed = false
    const unsubscribe = original(fn)
    return () => {
      if (!removed) {
        removed = true
        active -= 1
      }
      unsubscribe()
    }
  })
  return () => active
}

it('aborts nextRead and settles an unheard save when the session epoch advances', async () => {
  const activeSubscribers = trackAnswerSubscribers()
  let phase: 'initial' | 'away' | 'next_session' = 'initial'
  let nextSessionReads = 0
  vi.stubGlobal('fetch', vi.fn((url: RequestInfo | URL, init?: RequestInit) => {
    if (init?.method === 'POST') return Promise.reject(new TypeError('Failed to fetch'))
    if (!String(url).includes('modelsScreenQuery')) return Promise.resolve(answer({}))
    if (phase === 'initial') return Promise.resolve(answer({ data: { modelSettings: settings('r1') } }))
    if (phase === 'away') return Promise.reject(new TypeError('Failed to fetch'))
    nextSessionReads += 1
    return Promise.resolve(answer({ data: { modelSettings: { ...settings('r2'), defaultOrder: 'quick' } } }))
  }))
  await modelsRead.refresh('mount')
  phase = 'away'

  const saved = modelsLine.save(useAsDefault(settings('r1'), 'quick'))
  await vi.waitUntil(() => isUnheard(modelsLine.now.peek()))
  expect(activeSubscribers()).toBe(1)

  bumpSessionEpoch()
  expect(activeSubscribers()).toBe(0)
  expect(await saved).toEqual({ kind: 'failed', message: '' })
  expect(modelsLine.now.peek()).toBeNull()

  // A new session reading settings matching the old save must neither resolve the old save nor trigger leaked subscribers.
  phase = 'next_session'
  await modelsRead.refresh('mount')
  expect(nextSessionReads).toBe(1)
  expect(activeSubscribers()).toBe(0)
  expect([modelsLine.now.peek(), modelsLine.told.peek(), modelsLine.unsaved.peek()]).toEqual([null, null, null])
})

it('unsubscribes nextRead immediately when rereading after a lost save succeeds', async () => {
  const activeSubscribers = trackAnswerSubscribers()
  let reads = 0
  vi.stubGlobal('fetch', vi.fn((url: RequestInfo | URL, init?: RequestInit) => {
    if (init?.method === 'POST') return Promise.reject(new TypeError('Failed to fetch'))
    if (!String(url).includes('modelsScreenQuery')) return Promise.resolve(answer({}))
    reads += 1
    return Promise.resolve(answer({
      data: { modelSettings: reads === 1 ? settings('r1') : { ...settings('r2'), defaultOrder: 'quick' } },
    }))
  }))
  await modelsRead.refresh('mount')
  expect((await modelsLine.save(useAsDefault(settings('r1'), 'quick'))).kind).toBe('saved')
  expect(activeSubscribers()).toBe(0)
})
