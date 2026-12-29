import { act, cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import type { ConfigPatchChange, ConfigSchemaData } from '../../api/config-schema'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { resourceCache } from '../../core/resource-cache'
import { html } from '../../lib/html'
import { ok } from '../../lib/result'
import { isStringArray } from '../../lib/type-guards'
import { makeSignedInSession } from '../../test-support/auth-session'

const { fetchSchema, postPatch } = vi.hoisted(() => ({ fetchSchema: vi.fn(), postPatch: vi.fn() }))

vi.mock(import('../../api/config-schema'), async (importOriginal) => ({
  ...(await importOriginal()), fetchConfigSchemaApi: fetchSchema, postConfigPatchApi: postPatch,
}))

import { KeeperAllowedHostsCard } from './keeper-allowed-hosts-card'

describe('where a Keeper may connect', () => {
  /** The tables of runtime.toml, by name. */
  let tables: Record<string, readonly string[]>
  let fileExists: boolean

  const file = (): ConfigSchemaData => ({
    target: 'runtime', keeper: null, file_exists: fileExists, file_sha256: JSON.stringify(tables),
    categories: [{
      id: 'sandbox_infra', title: '', field_count: 0,
      fields: Object.entries(tables).map(([table, hosts]) => ({
        table, key: 'allow', full_key: `${table}.allow`, env: null, kind: { type: 'string_list' }, current_value: hosts,
        default_value: null, provenance: 'project', value_state: 'written_unshipped', shipped_value: null,
        reload_scope: 'hot_reload', secret: false, writable: true, description: '', entity: null,
      })),
    }],
  })

  beforeEach(() => {
    resetAuthStateForTests()
    resourceCache.clearAll()
    authSession.value = makeSignedInSession({ role: 'admin', csrfToken: 'csrf' })
    tables = {}
    fileExists = true
    fetchSchema.mockReset().mockImplementation(async () => ok(file()))
    postPatch.mockReset().mockImplementation(async ({ changes }: { changes: readonly ConfigPatchChange[] }) => {
      for (const change of changes) {
        if (isStringArray(change.value)) tables = { ...tables, [change.table]: change.value }
      }
      return ok({})
    })
  })

  afterEach(() => {
    cleanup()
    resourceCache.clearAll()
  })

  const open = (keeperName: string) => render(html`<${KeeperAllowedHostsCard} keeperName=${keeperName} />`)
  const list = async (view: ReturnType<typeof render>) => await view.findByRole('textbox') as HTMLTextAreaElement
  const saveButton = (view: ReturnType<typeof render>) => view.getByRole('button', { name: '목록 저장' }) as HTMLButtonElement
  const save = (view: ReturnType<typeof render>) => fireEvent.click(saveButton(view))

  it('lets the operator read a restored file without presenting a missing file as an empty list', async () => {
    fileExists = false
    const view = open('alpha')
    const retry = await view.findByRole('button', { name: '목록 다시 읽기' })
    expect(view.queryByRole('textbox')).toBeNull()
    expect(view.queryByRole('button', { name: '목록 저장' })).toBeNull()

    fileExists = true
    tables = { 'egress.keepers.alpha': ['github.com'] }
    fireEvent.click(retry)
    expect((await list(view)).value).toBe('github.com')
    expect(postPatch).not.toHaveBeenCalled()
  })

  it('keeps a draft over an empty list if the file disappears before save and retries only after recovery', async () => {
    const view = open('alpha')
    const box = await list(view)
    fireEvent.input(box, { target: { value: 'example.com' } })
    fileExists = false
    save(view)
    const retry = await view.findByRole('button', { name: '목록 다시 읽기' })
    expect(postPatch).not.toHaveBeenCalled()
    expect((await list(view)).value).toBe('example.com')
    expect(saveButton(view).disabled).toBe(true)

    fileExists = true
    fireEvent.click(retry)
    await waitFor(() => expect(saveButton(view).disabled).toBe(false))
    expect((await list(view)).value).toBe('example.com')
    expect(postPatch).not.toHaveBeenCalled()
    save(view)
    await waitFor(() => expect(tables['egress.keepers.alpha']).toEqual(['example.com']))
  })

  it('writes the list of this Keeper, a name with a dot too, and shows what the file holds then', async () => {
    tables = { 'egress.keepers.other': ['example.com'] }
    const view = open('edgar.a.poe')
    const box = await list(view)
    expect(box.value).toBe('')
    fireEvent.input(box, { target: { value: ' github.com \n\n*.github.com\n' } })
    save(view)
    await waitFor(() => expect(tables['egress.keepers."edgar.a.poe"']).toEqual(['github.com', '*.github.com']))
    expect(tables['egress.keepers.other']).toEqual(['example.com'])
    await waitFor(() => expect(box.value).toBe('github.com\n*.github.com'))
  })

  it('does not write over a list somebody else changed meanwhile', async () => {
    tables = { 'egress.keepers.alpha': ['github.com'] }
    const view = open('alpha')
    const box = await list(view)
    fireEvent.input(box, { target: { value: 'github.com\nexample.com' } })
    tables = { 'egress.keepers.alpha': ['github.com', 'pypi.org'] }
    save(view)
    await waitFor(() => expect(view.getByRole('alert')).toBeTruthy())
    expect(postPatch).not.toHaveBeenCalled()
    // What was typed is still there, and undoing it shows the list as it is now.
    expect(box.value).toBe('github.com\nexample.com')
    fireEvent.click(view.getByRole('button', { name: '되돌리기' }))
    await waitFor(() => expect(box.value).toBe('github.com\npypi.org'))
  })

  it('keeps what was typed when the server refuses a host', async () => {
    postPatch.mockResolvedValue({ ok: false, error: { kind: 'validation', status: 400, code: null, message: 'not a host', retryable: false } })
    const view = open('alpha')
    const box = await list(view)
    fireEvent.input(box, { target: { value: 'bad host' } })
    save(view)
    await waitFor(() => expect(view.getByRole('alert')).toBeTruthy())
    expect(box.value).toBe('bad host')
    expect(box.disabled).toBe(false)
  })

  it('guards against same-tick double-submit and ignores stale-epoch save completions', async () => {
    let releasePatch: (() => void) | null = null
    postPatch.mockImplementation(async ({ changes }: { changes: readonly ConfigPatchChange[] }) => {
      await new Promise<void>((resolve) => { releasePatch = resolve })
      for (const change of changes) {
        if (isStringArray(change.value)) tables = { ...tables, [change.table]: change.value }
      }
      return ok({})
    })
    const view = open('alpha')
    const box = await list(view)
    fireEvent.input(box, { target: { value: 'example.com' } })
    const btn = saveButton(view)

    // Same-tick double-click triggers only one saveRuntimeValue/postPatch call
    fireEvent.click(btn)
    fireEvent.click(btn)
    await waitFor(() => expect(releasePatch).not.toBeNull())
    expect(postPatch).toHaveBeenCalledTimes(1)
    expect(btn.disabled).toBe(true)

    // Advancing sessionEpoch resets saving immediately and ignores the stale completion
    act(() => { bumpSessionEpoch() })
    await waitFor(() => expect(btn.disabled).toBe(false))
    await act(async () => { releasePatch!() })
    expect(view.queryByRole('alert')).toBeNull()
    expect(box.value).toBe('example.com')
  })
})
