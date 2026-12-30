import { cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import type { ConfigFieldSpec } from '../../api/config-schema'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { fetchRelayQuery } from '../../core/relay-environment'
import { resourceCache } from '../../core/resource-cache'
import { html } from '../../lib/html'
import { err, ok } from '../../lib/result'
import { makeSignedInSession } from '../../test-support/auth-session'
import { KeeperChatApprovalCard } from './keeper-chat-approval-card'
import { KeeperConfigSections } from './keeper-config-sections'
import { loadKeeperToolApprovalModes } from './keeper-tool-approval-modes'

vi.mock(import('../../core/relay-environment'), async (importOriginal) => ({
  ...(await importOriginal()),
  fetchRelayQuery: vi.fn(),
}))

describe('whether a Keeper asks in its chat', () => {
  /** What the server holds. */
  let overrides: { keeper: string; mode: 'YOLO' }[]
  let posted: unknown[]
  let answer: () => Response

  beforeEach(async () => {
    resetAuthStateForTests()
    resourceCache.clearAll()
    authSession.value = makeSignedInSession({ role: 'admin', csrfToken: 'csrf' })
    overrides = []
    posted = []
    vi.mocked(fetchRelayQuery).mockImplementation(async () =>
      ok({ keeperToolApprovalModes: { defaultMode: 'AUTO', overrides: [...overrides], restoreError: null } }) as never)
    vi.stubGlobal('fetch', async (_input: RequestInfo | URL, init?: RequestInit) => {
      posted.push(JSON.parse(String(init?.body)))
      return answer()
    })
    await loadKeeperToolApprovalModes('mount')
  })

  afterEach(() => {
    cleanup()
    vi.unstubAllGlobals()
    vi.mocked(fetchRelayQuery).mockReset()
    resourceCache.clearAll()
  })

  const select = (view: ReturnType<typeof render>) => view.getByRole('combobox') as HTMLSelectElement
  const json = (body: unknown, status = 200) =>
    new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } })

  it('saves the choice at once and shows what the server holds then', async () => {
    answer = () => {
      overrides = [{ keeper: 'alpha', mode: 'YOLO' }]
      return json({ keeper: 'alpha', mode: 'yolo' })
    }
    const view = render(html`<${KeeperChatApprovalCard} keeperName="alpha" clientToolsUnlimited=${false} />`)
    expect(select(view).value).toBe('auto')
    fireEvent.change(select(view), { target: { value: 'yolo' } })
    await waitFor(() => expect(select(view).value).toBe('yolo'))
    expect(posted).toEqual([{ name: 'alpha', mode: 'yolo' }])
    expect(view.queryByRole('alert')).toBeNull()
  })

  it.each([
    { ok: true },
    { keeper: 'other', mode: 'yolo' },
    { keeper: 'alpha', mode: 'auto' },
    { keeper: 'alpha', mode: 'yolo', ok: false },
    { keeper: 'alpha', mode: 'yolo', audit_error: false },
  ])('rechecks uncertain responses and never sends twice for %j', async body => {
    answer = () => json(body)
    const view = render(html`<${KeeperChatApprovalCard} keeperName="alpha" clientToolsUnlimited=${false} />`)
    const reads = vi.mocked(fetchRelayQuery).mock.calls.length
    fireEvent.change(select(view), { target: { value: 'yolo' } })
    await waitFor(() => expect(view.getByRole('alert')).toBeTruthy())
    expect(vi.mocked(fetchRelayQuery).mock.calls.length).toBeGreaterThan(reads)
    expect(select(view).value).toBe('auto')
    expect(posted).toEqual([{ name: 'alpha', mode: 'yolo' }])
  })

  it('retains the changed mode and warns when the audit append failed', async () => {
    answer = () => {
      overrides = [{ keeper: 'alpha', mode: 'YOLO' }]
      return json({ keeper: 'alpha', mode: 'yolo', audit_error: 'disk full' })
    }
    const view = render(html`<${KeeperChatApprovalCard} keeperName="alpha" clientToolsUnlimited=${false} />`)
    fireEvent.change(select(view), { target: { value: 'yolo' } })
    await waitFor(() => expect(view.getByRole('alert')).toBeTruthy())
    expect(select(view).value).toBe('yolo')
    expect(posted).toHaveLength(1)
    view.rerender(html`<${KeeperChatApprovalCard} keeperName="beta" clientToolsUnlimited=${false} />`)
    expect(view.queryByRole('alert')).toBeNull()
    expect(select(view).value).toBe('auto')
  })

  it('keeps the choice in force and says why when the server refuses', async () => {
    answer = () => json({ error: { code: 'not_found', message: 'keeper not registered' } }, 404)
    const view = render(html`<${KeeperChatApprovalCard} keeperName="alpha" clientToolsUnlimited=${false} />`)
    fireEvent.change(select(view), { target: { value: 'yolo' } })
    await waitFor(() => expect(view.getByRole('alert')).toBeTruthy())
    expect(select(view).value).toBe('auto')
    expect(select(view).disabled).toBe(false)
  })

  it('says before the choice is made that it also frees the tools of the client', () => {
    const view = render(html`<${KeeperChatApprovalCard} keeperName="alpha" clientToolsUnlimited=${false} />`)
    expect(view.queryByTestId('keeper-chat-approval-frees-client-tools')).toBeNull()
    view.rerender(html`<${KeeperChatApprovalCard} keeperName="alpha" clientToolsUnlimited=${true} />`)
    expect(select(view).value).toBe('auto')
    expect(view.getByTestId('keeper-chat-approval-frees-client-tools')).toBeTruthy()
  })

  it('says that the value on screen is an earlier one when it could not be read back', async () => {
    answer = () => {
      vi.mocked(fetchRelayQuery).mockResolvedValue(err({ kind: 'network', status: null, code: null, message: 'offline', retryable: true }) as never)
      return json({ keeper: 'alpha', mode: 'yolo' })
    }
    const view = render(html`<${KeeperChatApprovalCard} keeperName="alpha" clientToolsUnlimited=${false} />`)
    fireEvent.change(select(view), { target: { value: 'yolo' } })
    await waitFor(() => expect(view.getByRole('alert')).toBeTruthy())
    expect(view.getByTestId('read-again')).toBeTruthy()
  })

  it.each([
    { chosen: 'full', asksInChat: true, held: true },
    { chosen: 'full', asksInChat: false, held: false },
    { chosen: 'read', asksInChat: true, held: false },
  ])('says that the tools of the client are held back: $chosen, asks $asksInChat', ({ chosen, asksInChat, held }) => {
    const field: ConfigFieldSpec = {
      table: 'keeper.tools', key: 'native', full_key: 'keeper.tools.native', env: null,
      kind: { type: 'enum', values: ['none', 'read', 'full'] }, current_value: chosen, default_value: null,
      provenance: 'keeper', value_state: 'written_unshipped', shipped_value: null, reload_scope: 'next_turn',
      secret: false, writable: true, description: '', entity: null,
    }
    const view = render(html`<${KeeperConfigSections}
      categories=${[{ id: 'sandbox_infra', title: '', field_count: 1, fields: [field] }]}
      askedFor=${null} broughtTo=${{ current: null }} disabled=${false} showKeys=${false}
      asksInChat=${asksInChat} drafts=${{}} problems=${[]} onEdit=${vi.fn()}
    />`)
    expect(view.queryByTestId('keeper-native-held-back') !== null).toBe(held)
  })
})
