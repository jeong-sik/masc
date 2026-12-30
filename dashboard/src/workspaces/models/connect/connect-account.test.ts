// @vitest-environment jsdom
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../../core/auth'
import { isCanonicalUuidV7 } from '../../../lib/uuid'
import { makeSignedInSession } from '../../../test-support/auth-session'
import { connectAccount } from './connect-account'

const before = 'a'.repeat(64)
const revision = 'b'.repeat(64)
const connecting = { service: 'glm', with: { key: 'example-test-only' } } as const
const changes = [{ change: 'set_default', order: 'main' }] as const
const row = { account: 'glm-2', orders: ['main'], jobs: [], seats: [] }

beforeEach(() => {
  authSession.value = makeSignedInSession({ role: 'admin', csrfToken: 'csrf' })
})
afterEach(() => {
  vi.unstubAllGlobals()
  resetAuthStateForTests()
})

type Sent = { connection_id: string; expected_revision: string; accounts?: unknown[] }
function answer(send: (receipt: Record<string, unknown>) => unknown = receipt => receipt, status = 200) {
  const requests: Sent[] = []
  vi.stubGlobal('fetch', vi.fn<typeof fetch>(async (_, init) => {
    const request = JSON.parse(String(init?.body)) as Sent
    requests.push(request)
    const reply = send({
      ok: true, connection_id: request.connection_id, expected_revision: request.expected_revision, revision,
      keys_left: [], warnings: [], undo: null,
      ...(request.accounts ? { accounts: [{ ...row, models: null }] } : row),
    })
    return new Response(typeof reply === 'string' ? reply : JSON.stringify(reply), {
      status, headers: { 'content-type': 'application/json' },
    })
  }))
  return requests
}

it('pairs direct and combined writes, retaining only the saved account, callers and version', async () => {
  const requests = answer()
  for (const also of [[], changes] as const) {
    const saved = await connectAccount(before, connecting, also)
    expect(saved).toEqual({ kind: 'done', value: { kind: 'saved', ...row, revision, warnings: [] } })
  }
  expect(requests).toHaveLength(2)
  expect(requests[0]).toMatchObject({ ...connecting, expected_revision: before })
  expect(requests[1]).toMatchObject({ accounts: [connecting], changes, expected_revision: before })
  expect(requests.every(sent => isCanonicalUuidV7(sent.connection_id))).toBe(true)
  expect(requests[0]?.connection_id).not.toBe(requests[1]?.connection_id)
})

it('cannot confirm a successful status without one consistent account and the requested identity', async () => {
  for (const patch of [
    { ok: false }, { error: 'unknown' }, { connection_id: undefined }, { connection_id: 'other' },
    { expected_revision: revision }, { revision: before }, { revision: '' }, { account: '' }, { account: ' glm-2' },
    { orders: ['main', 'main'] }, { jobs: [null] }, { seats: null }, { accounts: [{ ...row, models: null }] },
  ]) {
    const requests = answer(receipt => ({ ...receipt, ...patch }))
    expect((await connectAccount(before, connecting, [])).kind, JSON.stringify(patch)).toBe('unheard')
    expect(requests).toHaveLength(1)
  }
  const saved = { ...row, models: null }
  for (const patch of [
    { accounts: [] }, { accounts: [saved, saved] }, { accounts: [null] },
    { accounts: [{ ...saved, error: 'unknown' }] }, row,
  ]) {
    answer(receipt => ({ ...receipt, ...patch }))
    expect((await connectAccount(before, connecting, changes)).kind).toBe('unheard')
  }
  answer(receipt => JSON.stringify(receipt).replace('{', '{"account":"other",'))
  expect((await connectAccount(before, connecting, [])).kind).toBe('unheard')
  answer(receipt => receipt, 202)
  expect((await connectAccount(before, connecting, [])).kind).toBe('unheard')
})

it('only a file conflict can retry a credential on newer settings', async () => {
  const conflict = { code: 'revision_conflict', error: 'changed' }
  answer(() => conflict, 409)
  expect((await connectAccount(before, connecting, [])).kind).toBe('moved_on')
  for (const status of [409, 503]) {
    answer(() => ({ ...conflict, ok: true }), status)
    expect((await connectAccount(before, connecting, [])).kind).toBe('unheard')
  }
  answer(() => ({ code: 'model_settings_refused', error: 'no', refusals: [{ code: 'key_refused' }] }), 400)
  expect(await connectAccount(before, connecting, [])).toEqual({ kind: 'refused', refusals: [{ code: 'key_refused' }] })
})

it('does not transmit a key without an attempt ID', async () => {
  const requests = answer()
  vi.stubGlobal('crypto', undefined)
  expect((await connectAccount(before, connecting, [])).kind).toBe('failed')
  expect(requests).toHaveLength(0)
})
