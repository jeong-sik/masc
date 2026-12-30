// @vitest-environment jsdom

import { act, cleanup, fireEvent, render, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import type { ConfigPatchChange, ConfigSchemaData } from '../../api/config-schema'
import { authSession, bumpSessionEpoch, resetAuthStateForTests, resourceCache } from '../../core'
import type { ApiError } from '../../core/transport'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { html } from '../../lib/html'
import { err, ok } from '../../lib/result'
import { resetShellStateForTests, shellToasts } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import { RoutedScreen } from '../../test-support/routed-screen'
import { isSandboxesFleetGqlUrl, sandboxesFleetFromLegacy } from '../../test-support/sandboxes-graphql'

const { fetchSchema, postPatch } = vi.hoisted(() => ({ fetchSchema: vi.fn(), postPatch: vi.fn() }))

vi.mock(import('../../api/config-schema'), async (importOriginal) => ({
  ...(await importOriginal()), fetchConfigSchemaApi: fetchSchema, postConfigPatchApi: postPatch,
}))

import { InfraWorkspace } from './index'

describe('internet access changed from the list of sandboxes', () => {
  const originalFetch = globalThis.fetch
  /** What each Keeper's file says, which is what the server answers. */
  let files: Record<string, string>
  /** What the list that is read next waits for. */
  let late: Promise<void> | undefined

  beforeEach(() => {
    bumpSessionEpoch()
    resetAuthStateForTests()
    resetShellStateForTests()
    resetRelayEnvironmentForTest()
    resourceCache.clearAll()
    authSession.value = makeSignedInSession({ role: 'admin' })
    late = undefined
    files = { apple: 'none', listed: 'policy', micro: 'none', fire: 'inherit', dock: 'inherit' }
    fetchSchema.mockReset().mockImplementation(async (target: string) => {
      const keeper = target.replace('keeper:', '')
      return ok({
        target, keeper, file_exists: true, file_sha256: `sha-${keeper}`,
        categories: [{
          id: 'sandbox_infra', title: '', field_count: 1,
          fields: [{
            table: 'keeper', key: 'network_mode', full_key: 'keeper.network_mode', env: null,
            kind: { type: 'enum', values: ['none', 'inherit', 'policy'] }, current_value: files[keeper],
            default_value: 'none', provenance: 'project', value_state: 'written_unshipped', shipped_value: null,
            reload_scope: 'hot_reload', secret: false, writable: true, description: '', entity: null,
          }],
        }],
      } satisfies ConfigSchemaData)
    })
    postPatch.mockReset().mockImplementation(
      async ({ target, changes }: { target: string; changes: readonly ConfigPatchChange[] }) => {
        files = { ...files, [target.replace('keeper:', '')]: String(changes[0]?.value) }
        return ok({})
      })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const answer = (body: unknown) =>
        new Response(JSON.stringify(body), { status: 200, headers: { 'Content-Type': 'application/json' } })
      const url = String(input)
      if (!isSandboxesFleetGqlUrl(url)) return answer({})
      const said = (keeper: string) => files[keeper]!.trim().toLowerCase()
      const guest = (keeper: string, backend: string) =>
        ({ keeper, backend, guest_name: `vm-${keeper}`, presence: 'running', network_mode: said(keeper) })
      const list = sandboxesFleetFromLegacy({
        probe_state: { kind: 'fresh', measured_at_unix: 1_760_000_000 },
        summary: { ssh_keepers: 0 },
        shim_parity: { status: 'matched' },
        microvm_guests: [
          guest('apple', 'apple_container'), guest('listed', 'apple_container'), guest('micro', 'microsandbox'),
          // The server tells what the running guest has, whatever the file says by now.
          { ...guest('fire', 'firecracker'), network_mode: 'none' },
        ],
        docker_keepers: [{ keeper: 'dock', network_mode: said('dock') }],
      })
      await late
      return answer(list)
    }) as typeof fetch
  })

  afterEach(() => {
    cleanup()
    resourceCache.clearAll()
    resetRelayEnvironmentForTest()
    globalThis.fetch = originalFetch
  })

  const open = () => {
    const view = render(html`<${RoutedScreen} screen=${InfraWorkspace} subroute="sandboxes" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    const toggle = (keeper: string) => view.findByRole('switch', { name: new RegExp(keeper) })
    const isOpen = async (keeper: string) => (await toggle(keeper)).getAttribute('aria-checked') === 'true'
    const press = async (keeper: string) => { fireEvent.click(await toggle(keeper)) }
    return { view, toggle, isOpen, press }
  }

  it('opens the internet with one press, and takes the next one only when that is saved', async () => {
    let save = () => {}
    const write = postPatch.getMockImplementation()!
    postPatch.mockImplementationOnce(async (patch) => {
      await new Promise<void>((resolve) => { save = resolve })
      return write(patch)
    })
    const { toggle, isOpen, press } = open()
    await press('apple')
    await vi.waitFor(() => expect(postPatch).toHaveBeenCalledExactlyOnceWith(expect.objectContaining({
      target: 'keeper:apple', expectedSha256: 'sha-apple', dryRun: false,
    })))
    expect(await isOpen('apple')).toBe(true)
    await press('apple')
    expect(postPatch).toHaveBeenCalledOnce()

    await act(async () => save())
    await vi.waitFor(async () => expect((await toggle('apple')).getAttribute('aria-busy')).toBe('false'))
    expect(files.apple).toBe('inherit')
    expect(await isOpen('apple')).toBe(true)

    await press('apple')
    await vi.waitFor(() => expect(files.apple).toBe('none'))
  })

  it('writes over a value that was written by hand in other letters', async () => {
    files.apple = 'None '
    const { press } = open()
    await press('apple')
    await vi.waitFor(() => expect(files.apple).toBe('inherit'))
  })

  it('puts the switch back and says why when the press is not written, until a later one is', async () => {
    postPatch.mockResolvedValueOnce(err({
      kind: 'conflict_cas', status: 409, code: 'conflict_cas', message: 'the file changed', retryable: false,
    } satisfies ApiError))
    const { isOpen, press } = open()
    await press('dock')
    await vi.waitFor(() => expect(shellToasts.value).toEqual([
      expect.objectContaining({ tone: 'error', message: expect.stringContaining('the file changed') }),
    ]))
    expect(await isOpen('dock')).toBe(true)

    await press('dock')
    await vi.waitFor(() => expect(shellToasts.value).toEqual([expect.objectContaining({ tone: 'success' })]))
    expect(files.dock).toBe('none')
  })

  it('takes a press back from its notice', async () => {
    const { isOpen, press } = open()
    await press('apple')
    await vi.waitFor(() => expect(shellToasts.value).toHaveLength(1))
    expect(files.apple).toBe('inherit')
    const first = shellToasts.value[0]!
    act(() => first.action!.run())
    await vi.waitFor(() => expect(files.apple).toBe('none'))
    // The new notice takes the place of the one that was answered.
    await vi.waitFor(() => expect(shellToasts.value).toHaveLength(1))
    expect(shellToasts.value[0]!.id).not.toBe(first.id)
    expect(await isOpen('apple')).toBe(false)
  })

  it('offers no way back while the next press is being saved', async () => {
    const { press } = open()
    await press('apple')
    await vi.waitFor(() => expect(shellToasts.value).toHaveLength(1))
    postPatch.mockImplementationOnce(() => new Promise(() => {}))
    await press('apple')
    expect(shellToasts.value).toHaveLength(0)
  })

  it('keeps showing each of several changes made in a row', async () => {
    const { toggle, isOpen, press } = open()
    await toggle('apple')
    let arrive = () => {}
    late = new Promise((resolve) => { arrive = resolve })
    await press('apple')
    await vi.waitFor(() => expect(files.apple).toBe('inherit'))
    await press('dock')
    await vi.waitFor(() => expect(files.dock).toBe('none'))
    // Neither list has come yet: the one that was read for the first change is not given up for the second.
    await act(async () => {})
    expect(await isOpen('apple')).toBe(true)
    expect(await isOpen('dock')).toBe(false)

    await act(async () => arrive())
    for (const keeper of ['apple', 'dock']) {
      await vi.waitFor(async () => expect((await toggle(keeper)).getAttribute('aria-busy')).toBe('false'))
    }
    expect(await isOpen('apple')).toBe(true)
    expect(await isOpen('dock')).toBe(false)
  })

  it('writes over nothing that changed since the row was read, and shows what the file says', async () => {
    const { view, press, toggle } = open()
    await toggle('dock')
    files.dock = 'policy'
    await press('dock')
    await vi.waitFor(() => expect(shellToasts.value).toEqual([expect.objectContaining({ tone: 'error' })]))
    expect(files.dock).toBe('policy')
    // An allowed list has no switch.
    await vi.waitFor(() => expect(view.queryByRole('switch', { name: /dock/ })).toBeNull())
  })

  it('does not take a press back over what someone else has chosen since', async () => {
    const { press } = open()
    await press('dock')
    await vi.waitFor(() => expect(shellToasts.value).toHaveLength(1))
    files.dock = 'policy'
    act(() => shellToasts.value[0]!.action!.run())
    await vi.waitFor(() => expect(shellToasts.value).toEqual([expect.objectContaining({ tone: 'error' })]))
    expect(files.dock).toBe('policy')
  })

  it('says so when a change is not taken back, also after the screen was left', async () => {
    const { view, press } = open()
    await press('apple')
    await vi.waitFor(() => expect(shellToasts.value).toHaveLength(1))
    view.unmount()
    postPatch.mockResolvedValue(err({
      kind: 'conflict_cas', status: 409, code: 'conflict_cas', message: 'the file changed', retryable: false,
    } satisfies ApiError))
    act(() => shellToasts.value[0]!.action!.run())
    await vi.waitFor(() => expect(shellToasts.value).toEqual([
      expect.objectContaining({ tone: 'error', message: expect.stringContaining('the file changed') }),
    ]))
    expect(files.apple).toBe('inherit')
  })

  // Microsandbox starts with no internet only, a Firecracker row tells its guest and not the file, and an allowed list
  // would be gone once it is closed and opened again.
  it.each(['micro', 'fire', 'listed'])('only tells the internet access of %s', async (keeper) => {
    const { view, toggle } = open()
    await toggle('apple')
    const row = view.getAllByRole('row').find((candidate) => candidate.textContent?.includes(keeper))!
    expect(row.textContent).toContain('인터넷')
    expect(within(row).queryByRole('switch')).toBeNull()
  })
})
