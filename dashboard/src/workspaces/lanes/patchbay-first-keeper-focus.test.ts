import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { act, fireEvent, render, waitFor } from '@testing-library/react'
import { h, html } from '../../lib/html'
import { ok } from '../../lib/result'
import { PatchbayRack } from './patchbay-rack'
import type { PatchbaySnapshot } from '../../patchbay/patchbay-model'
import type { PatchbayTransport } from '../../patchbay/patchbay-relay'

// A create that succeeds needs the server; this file asks only where the focus goes after one.
vi.mock('../keepers/create-keeper-modal', () => ({
  CreateKeeperModal: (props: { readonly onCreated: (name: string) => void }) => html`
    <button type="button" data-testid="fake-create" onClick=${() => props.onCreated('first')}>create</button>
  `,
}))

const emptyWorkspace: PatchbaySnapshot = {
  groups: [], refusedGroups: [], unresolvedKeepers: [], patches: [], refusedPatches: [], shutGuestPaths: [], templates: [],
  refusedTemplates: [], availableTools: [], availableAddons: [], outJacks: [], configuredKeeperNames: [],
  goalThroughput: { linkedGoalIds: [] }, passageReadError: null, passageUnreadQueues: [], passageOldestAt: null,
  passageUnreadableLines: null,
}
const notCalled = async (): Promise<never> => { throw new Error('the slot saves nothing on the rack') }
const transport: PatchbayTransport = {
  loadSnapshot: vi.fn(async () => ok(emptyWorkspace)),
  savePatch: notCalled,
  deletePatch: notCalled,
  saveGroup: notCalled,
  deleteGroup: notCalled,
}

describe('the focus after the first Keeper is made on the Patchbay', () => {
  let container: HTMLDivElement
  const mount = async (keeperNames: readonly string[]) => {
    await act(async () => {
      render(h(PatchbayRack, { isAdmin: true, canWrite: true, initialSnapshot: emptyWorkspace, transport, keeperNames }), {
        container,
      })
    })
  }

  beforeEach(() => {
    container = document.createElement('div')
    document.body.appendChild(container)
  })

  afterEach(() => {
    render(null, { container })
    container.remove()
  })

  it('moves to the Keeper card that replaces the slot once the rack reads the new Keeper', async () => {
    await mount([])
    await act(async () => { fireEvent.click(container.querySelector<HTMLElement>('[data-testid="pb-keeper-blank-create"]')!) })
    await waitFor(() => expect(container.querySelector('[data-testid="fake-create"]')).not.toBeNull())
    await act(async () => { fireEvent.click(container.querySelector<HTMLElement>('[data-testid="fake-create"]')!) })
    expect(container.querySelector('[data-testid="fake-create"]')).toBeNull()

    // The roster names the new Keeper after the server's change notice.
    await mount(['first'])
    expect(container.querySelector('[data-testid="pb-keeper-blank"]')).toBeNull()
    expect(document.activeElement?.textContent).toBe('직접 받은함')
  })
})
