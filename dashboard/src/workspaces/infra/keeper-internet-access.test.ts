// @vitest-environment jsdom

import { act, cleanup, fireEvent, render, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import type { ConfigPatchChange, ConfigSchemaData } from '../../api/config-schema'
import { authSession, resetAuthStateForTests, resourceCache } from '../../core'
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
  /** What each Keeper's file says. */
  let files: Record<string, string>
  /** What the last measurement read, and when. */
  let measured: { readonly at: number; readonly modes: Record<string, string> }
  /** Whether a measurement is running already when one is asked for. */
  let busy: boolean
  /** How many measurements the server began. */
  let begun: number

  beforeEach(() => {
    resetAuthStateForTests()
    resetShellStateForTests()
    resetRelayEnvironmentForTest()
    resourceCache.clearAll()
    authSession.value = makeSignedInSession({ role: 'admin' })
    files = { apple: 'none', listed: 'policy', micro: 'none', fire: 'inherit', dock: 'inherit' }
    measured = { at: 1_760_000_000, modes: { ...files } }
    busy = false
    begun = 0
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
      if (url === '/api/v1/infra/sandboxes/probe') {
        if (!busy) begun += 1
        return answer({ schema_version: 2, data: { accepted: true, refresh_started: !busy, scope: 'all' } })
      }
      if (!isSandboxesFleetGqlUrl(url)) return answer({})
      const guest = (keeper: string, backend: string) =>
        ({ keeper, backend, guest_name: `vm-${keeper}`, presence: 'running', network_mode: measured.modes[keeper] })
      return answer(sandboxesFleetFromLegacy({
        probe_state: { kind: 'fresh', measured_at_unix: measured.at },
        summary: { ssh_keepers: 0 },
        shim_parity: { status: 'matched' },
        microvm_guests: [
          guest('apple', 'apple_container'), guest('listed', 'apple_container'), guest('micro', 'microsandbox'),
          // The server tells what the running guest has, whatever the file says by now.
          { ...guest('fire', 'firecracker'), network_mode: 'none' },
        ],
        docker_keepers: [{ keeper: 'dock', network_mode: measured.modes.dock }],
      }))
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
    const choice = (keeper: string) => view.findByRole('combobox', { name: new RegExp(keeper) }) as Promise<HTMLSelectElement>
    const readAgain = async () => {
      await act(async () => { fireEvent.click(view.container.querySelector('.refresh-btn')!) })
    }
    return { view, choice, readAgain }
  }

  it('writes the choice to that Keeper and keeps showing it over a measurement from before the save', async () => {
    const { choice, readAgain } = open()
    busy = true
    fireEvent.change(await choice('apple'), { target: { value: 'inherit' } })
    await vi.waitFor(() => expect(files.apple).toBe('inherit'))
    expect(postPatch).toHaveBeenCalledExactlyOnceWith(expect.objectContaining({
      target: 'keeper:apple', expectedSha256: 'sha-apple', dryRun: false,
    }))

    // The measurement that was running read the file before the save.
    measured = { ...measured, at: measured.at + 1 }
    busy = false
    await readAgain()
    // The button asked for one. The row asks for another once it has seen the one from before the save.
    await vi.waitFor(() => expect(begun).toBe(2))
    await act(async () => {})
    expect((await choice('apple')).value).toBe('inherit')

    // One that began later is what the row shows, whoever changed the file since.
    measured = { at: measured.at + 1, modes: { ...files, apple: 'none' } }
    await readAgain()
    await vi.waitFor(async () => expect((await choice('apple')).value).toBe('none'))
  })

  it('puts the row back and says why when the choice is not written', async () => {
    postPatch.mockResolvedValue(err({
      kind: 'conflict_cas', status: 409, code: 'conflict_cas', message: 'the file changed', retryable: false,
    } satisfies ApiError))
    const { choice } = open()
    fireEvent.change(await choice('dock'), { target: { value: 'none' } })
    await vi.waitFor(() => expect(shellToasts.value).toEqual([
      expect.objectContaining({ tone: 'error', message: expect.stringContaining('the file changed') }),
    ]))
    expect((await choice('dock')).value).toBe('inherit')
  })

  it('takes a change back from its notice, also to the allowed list that the row no longer offers', async () => {
    const { choice } = open()
    fireEvent.change(await choice('listed'), { target: { value: 'none' } })
    await vi.waitFor(() => expect(shellToasts.value).toHaveLength(1))
    expect(files.listed).toBe('none')
    const first = shellToasts.value[0]!
    act(() => first.action!.run())
    await vi.waitFor(() => expect(files.listed).toBe('policy'))
    expect((await choice('listed')).value).toBe('policy')
    // The new notice takes the place of the one that was answered.
    await vi.waitFor(() => expect(shellToasts.value[0]?.id).not.toBe(first.id))
    expect(shellToasts.value).toHaveLength(1)
  })

  it('takes a change back to what the file said, not to what the row still showed', async () => {
    const { choice } = open()
    const row = await choice('dock')
    expect(row.value).toBe('inherit')
    files.dock = 'policy'
    fireEvent.change(row, { target: { value: 'none' } })
    await vi.waitFor(() => expect(shellToasts.value).toHaveLength(1))
    expect(files.dock).toBe('none')
    act(() => shellToasts.value[0]!.action!.run())
    await vi.waitFor(() => expect(files.dock).toBe('policy'))
  })

  it('does not take a change back over what someone else has chosen since', async () => {
    const { choice } = open()
    fireEvent.change(await choice('dock'), { target: { value: 'none' } })
    await vi.waitFor(() => expect(shellToasts.value).toHaveLength(1))
    files.dock = 'policy'
    act(() => shellToasts.value[0]!.action!.run())
    await vi.waitFor(() => expect(shellToasts.value).toEqual([expect.objectContaining({ tone: 'error' })]))
    expect(files.dock).toBe('policy')

    // Choosing in the row is a new choice, and its notice takes the place of the failure.
    fireEvent.change(await choice('dock'), { target: { value: 'inherit' } })
    await vi.waitFor(() => expect(shellToasts.value).toEqual([expect.objectContaining({ tone: 'success' })]))
    expect(files.dock).toBe('inherit')
  })

  it('says so when a change is not taken back, also after the screen was left', async () => {
    const { view, choice } = open()
    fireEvent.change(await choice('apple'), { target: { value: 'inherit' } })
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

  // Microsandbox starts with no internet only, and a Firecracker row tells its guest and not the file.
  it.each(['micro', 'fire'])('only tells the internet access of %s', async (keeper) => {
    const { view, choice } = open()
    await choice('apple')
    const row = view.getAllByRole('row').find((candidate) => candidate.textContent?.includes(keeper))!
    expect(row.textContent).toContain('막음')
    expect(within(row).queryByRole('combobox')).toBeNull()
  })
})
