// @vitest-environment jsdom

import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { resourceCache } from '../../core/resource-cache'
import { makeSignedInSession } from '../../test-support/auth-session'
import { makeOrder, makeSettings, makeStep } from '../../test-support/model-settings'
import { modelsLine, modelsRead } from './models-read'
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

it('sends an edit again on what a newer read brings, when that one took the place of its own', async () => {
  const sentOn: unknown[] = []
  let reads = 0
  let isOut = () => {}
  const out = new Promise<void>((resolve) => { isOut = resolve })
  vi.stubGlobal('fetch', vi.fn((url: RequestInfo | URL, init?: RequestInit) => {
    if (init?.method === 'POST') {
      const { expected_revision: revision } = JSON.parse(String(init.body))
      sentOn.push(revision)
      return Promise.resolve(revision === 'r2'
        ? answer({ ok: true, revision: 'r3', undo: [], warnings: [] })
        : answer({ ok: false, error: 'moved', code: 'revision_conflict' }, 409))
    }
    if (!String(url).includes('modelsScreenQuery')) return Promise.resolve(answer({}))
    reads += 1
    if (reads !== 2) return Promise.resolve(answer({ data: { modelSettings: settings(reads === 1 ? 'r1' : 'r2') } }))
    isOut()
    return new Promise<Response>(() => {})
  }))
  await modelsRead.refresh('mount')

  const saved = modelsLine.add(useAsDefault(settings('r1'), 'quick'))
  await out
  // The change stream is back, and with it every read is made again.
  resourceCache.invalidateAll()
  void modelsRead.refresh('sse')

  expect((await saved).kind).toBe('saved')
  expect(sentOn).toEqual(['r1', 'r2'])
})
