// @vitest-environment jsdom

import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { resetShellStateForTests, shellToasts } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import { KeeperDeletionRecords } from './keeper-deletion-records'

const DELETIONS = '/api/v1/dashboard/keepers/deletions'
const RUNTIME_RETRY = '/api/v1/dashboard/keepers/deletions/retry'
const CONFIGURATION_RETRY = '/api/v1/dashboard/keepers/configuration-deletions/retry'

// A runtime purge whose lanes stopped and whose file cleanup is recorded as
// `completion`: `pending` and `delivery_failed` can be retried, `delivered` is done.
const runtimeRow = (keeper: string, operationId: string, completion: 'pending' | 'delivery_failed' | 'delivered') => ({
  completed: completion === 'delivered',
  can_retry: completion !== 'delivered',
  phase: 'finalized',
  failure: completion === 'delivery_failed' ? 'cleanup failed' : null,
  operation: {
    keeper_name: keeper,
    operation_id: operationId,
    phase: { kind: 'finalized', evidence: { completion: { kind: completion, action: 'dashboard_keeper_purged' } } },
  },
})

const configurationRow = (keeper: string, operationId: string) => ({
  kind: 'configuration_removal',
  operation_id: operationId,
  keeper_name: keeper,
  source_path: `/keepers/${keeper}.toml`,
  source_sha256: 'ab'.repeat(32),
  state: { kind: 'cleanup_required', error: 'schedule store busy' },
})

const inventory = (operations: readonly unknown[], configurationRemovals: readonly unknown[] = []) => ({
  operations, errors: [], configuration_removals: configurationRemovals, configuration_errors: [],
})

const receipt = (keeper: string, operationId: string) => ({
  ok: true, accepted: true, target_kind: 'keeper', keeper_name: keeper, operation_id: operationId,
})

interface SentRequest {
  readonly method: string
  readonly path: string
  readonly body: unknown
}

// Answers the deletion routes from `answer` and records every request in order.
function serve(answer: (request: SentRequest) => unknown): SentRequest[] {
  const sent: SentRequest[] = []
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const request = {
      method: init?.method ?? 'GET',
      path: new URL(String(input), 'http://localhost').pathname,
      body: typeof init?.body === 'string' ? JSON.parse(init.body) : null,
    }
    sent.push(request)
    return Response.json(answer(request))
  }))
  return sent
}

const reads = (sent: readonly SentRequest[]) => sent.filter((request) => request.method === 'GET' && request.path === DELETIONS).length
const retries = (sent: readonly SentRequest[]) => sent.filter((request) => request.method === 'POST')

describe('the Keeper deletion records under the roster', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    resetShellStateForTests()
    authSession.value = makeSignedInSession({ role: 'admin', csrfToken: 'csrf-deletions' })
  })

  afterEach(() => {
    cleanup()
    resetShellStateForTests()
    vi.unstubAllGlobals()
    vi.restoreAllMocks()
  })

  it('retries the runtime cleanup of the operation on its row, then reads the records again', async () => {
    const sent = serve((request) => request.method === 'POST'
      ? receipt('alpha', 'op-alpha')
      : inventory([runtimeRow('alpha', 'op-alpha', 'delivery_failed')]))
    const view = render(html`<${KeeperDeletionRecords} revision=${0} />`)
    const row = await waitFor(() => {
      const found = view.container.querySelector('[data-operation="op-alpha"]')
      expect(found).not.toBeNull()
      return found as HTMLElement
    })
    fireEvent.click(row.querySelector('button') as HTMLButtonElement)
    await waitFor(() => expect(reads(sent)).toBe(2))
    expect(retries(sent)).toEqual([
      { method: 'POST', path: RUNTIME_RETRY, body: { keeper_name: 'alpha', operation_id: 'op-alpha' } },
    ])
    expect(shellToasts.value.map((toast) => toast.tone)).toEqual(['success'])
  })

  it('sends a configuration removal to the configuration retry route', async () => {
    const sent = serve((request) => request.method === 'POST'
      ? receipt('beta', 'cfg-beta')
      : inventory([], [configurationRow('beta', 'cfg-beta')]))
    const view = render(html`<${KeeperDeletionRecords} revision=${0} />`)
    const row = await waitFor(() => {
      const found = view.container.querySelector('[data-operation="cfg-beta"]')
      expect(found).not.toBeNull()
      return found as HTMLElement
    })
    fireEvent.click(row.querySelector('button') as HTMLButtonElement)
    await waitFor(() => expect(retries(sent)).toHaveLength(1))
    expect(retries(sent)[0]).toEqual({
      method: 'POST', path: CONFIGURATION_RETRY, body: { keeper_name: 'beta', operation_id: 'cfg-beta' },
    })
  })

  it('offers no retry on a deletion the server finished', async () => {
    serve(() => inventory([runtimeRow('gamma', 'op-gamma', 'delivered')]))
    const view = render(html`<${KeeperDeletionRecords} revision=${0} />`)
    const row = await waitFor(() => {
      const found = view.container.querySelector('[data-operation="op-gamma"]')
      expect(found).not.toBeNull()
      return found as HTMLElement
    })
    expect(row.getAttribute('data-completed')).toBe('true')
    expect(row.querySelector('button')).toBeNull()
  })

  it('does not report a retry as started when the server answers for another operation', async () => {
    const sent = serve((request) => request.method === 'POST'
      ? receipt('alpha', 'op-other')
      : inventory([runtimeRow('alpha', 'op-alpha', 'pending')]))
    const view = render(html`<${KeeperDeletionRecords} revision=${0} />`)
    const row = await waitFor(() => {
      const found = view.container.querySelector('[data-operation="op-alpha"]')
      expect(found).not.toBeNull()
      return found as HTMLElement
    })
    fireEvent.click(row.querySelector('button') as HTMLButtonElement)
    await waitFor(() => expect(reads(sent)).toBe(2))
    expect(shellToasts.value.map((toast) => toast.tone)).toEqual(['error'])
  })

  it('draws nothing when the server holds no deletion record', async () => {
    const sent = serve(() => inventory([]))
    const view = render(html`<${KeeperDeletionRecords} revision=${0} />`)
    await waitFor(() => expect(reads(sent)).toBe(1))
    expect(view.container.querySelector('[data-testid="keeper-deletions"]')).toBeNull()
  })

  it('shows a records read the server refused', async () => {
    vi.stubGlobal('fetch', vi.fn(async () => Response.json({ error: 'store unreadable' }, { status: 500 })))
    const view = render(html`<${KeeperDeletionRecords} revision=${0} />`)
    await waitFor(() => expect(view.container.querySelector('[data-testid="keeper-deletions"] [role="alert"]')).not.toBeNull())
  })

  it('reads the records again when the workspace deletes a Keeper', async () => {
    const sent = serve(() => inventory([runtimeRow('alpha', 'op-alpha', 'pending')]))
    const view = render(html`<${KeeperDeletionRecords} revision=${0} />`)
    await waitFor(() => expect(reads(sent)).toBe(1))
    view.rerender(html`<${KeeperDeletionRecords} revision=${1} />`)
    await waitFor(() => expect(reads(sent)).toBe(2))
  })
})
