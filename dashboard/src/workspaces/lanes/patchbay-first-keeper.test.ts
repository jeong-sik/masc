import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { act, fireEvent, render, waitFor, within } from '@testing-library/react'
import { h } from '../../lib/html'
import { ok } from '../../lib/result'
import { bumpSessionEpoch } from '../../core/auth'
import type { PatchbaySnapshot } from '../../patchbay/patchbay-model'
import { PatchbayRack } from './patchbay-rack'
import type { PatchbayTransport } from '../../patchbay/patchbay-relay'
import { makeFixtureSnapshot } from './patchbay-snapshot.test-fixture'

// A patch left unsaved outlives the rack for the signed-in session. Each test starts a new one.
beforeEach(() => {
  bumpSessionEpoch()
})

describe('the first Keeper of an empty workspace', () => {
  let container: HTMLDivElement
  const notCalled = async (): Promise<never> => { throw new Error('the slot saves nothing on the rack') }
  const emptyWorkspace = (configuredKeeperNames: readonly string[] = []): PatchbaySnapshot => ({
    ...makeFixtureSnapshot(), groups: [], patches: [], unresolvedKeepers: [], configuredKeeperNames,
  })
  const transportOf = (snapshot: PatchbaySnapshot): PatchbayTransport => ({
    loadSnapshot: vi.fn(async () => ok(snapshot)),
    savePatch: notCalled,
    deletePatch: notCalled,
    saveGroup: notCalled,
    deleteGroup: notCalled,
  })
  const mount = async (snapshot: PatchbaySnapshot, isAdmin: boolean) => {
    await act(async () => {
      render(h(PatchbayRack, { isAdmin, canWrite: true, initialSnapshot: snapshot, transport: transportOf(snapshot) }), {
        container,
      })
    })
  }
  const dialog = () => document.querySelector<HTMLElement>('[role="dialog"][aria-label="새 Keeper 만들기"]')

  beforeEach(() => {
    container = document.createElement('div')
    document.body.appendChild(container)
    // The dialog asks the server for the fields it shows; the answer does not matter here.
    vi.spyOn(globalThis, 'fetch').mockImplementation(() => new Promise<Response>(() => {}))
  })

  afterEach(() => {
    render(null, { container })
    container.remove()
    vi.restoreAllMocks()
  })

  it('offers an operator a place on the shelf that opens the Keeper create dialog', async () => {
    await mount(emptyWorkspace(), true)
    const slot = within(container.querySelector<HTMLElement>('[data-testid="pb-zone-voices"]')!)
      .getByTestId('pb-keeper-blank')
    expect(slot.textContent).toContain('비어 있음')

    await act(async () => { fireEvent.click(within(slot).getByTestId('pb-keeper-blank-create')) })
    await waitFor(() => expect(dialog()).not.toBeNull())

    // A click on the backdrop closes the dialog, and the place stays until a Keeper exists.
    await act(async () => { fireEvent.click(dialog()!) })
    expect(dialog()).toBeNull()
    expect(container.querySelector('[data-testid="pb-keeper-blank"]')).not.toBeNull()
  })

  it('leaves the rack as it was when Escape closes the dialog', async () => {
    await mount(emptyWorkspace(), true)
    const root = container.querySelector<HTMLElement>('[data-testid="patchbay-rack-root"]')!
    await act(async () => { fireEvent.click(container.querySelector<HTMLElement>('[data-testid="pb-fullscreen-toggle"]')!) })
    expect(root.getAttribute('data-fullscreen')).toBe('true')

    await act(async () => { fireEvent.click(container.querySelector<HTMLElement>('[data-testid="pb-keeper-blank-create"]')!) })
    await waitFor(() => expect(dialog()).not.toBeNull())
    await act(async () => { fireEvent.keyDown(dialog()!.querySelector('input')!, { key: 'Escape' }) })
    expect(dialog()).toBeNull()
    // The rack's own Escape (leave fullscreen) did not run for the dialog's key.
    expect(root.getAttribute('data-fullscreen')).toBe('true')
  })

  it('closes the dialog when the operator can no longer administer the workspace', async () => {
    await mount(emptyWorkspace(), true)
    await act(async () => { fireEvent.click(container.querySelector<HTMLElement>('[data-testid="pb-keeper-blank-create"]')!) })
    await waitFor(() => expect(dialog()).not.toBeNull())
    await mount(emptyWorkspace(), false)
    expect(dialog()).toBeNull()
    expect(container.querySelector('[data-testid="pb-keeper-blank"]')).toBeNull()
  })

  it('offers no place to someone who cannot administer the workspace', async () => {
    await mount(emptyWorkspace(), false)
    expect(container.querySelector('[data-testid="pb-keeper-blank"]')).toBeNull()
  })

  it('offers no place once the workspace declares a Keeper', async () => {
    await mount(emptyWorkspace(['first']), true)
    expect(container.querySelector('[data-testid="pb-keeper-blank"]')).toBeNull()
  })
})
