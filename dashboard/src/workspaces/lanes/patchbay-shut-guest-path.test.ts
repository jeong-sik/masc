import { afterEach, describe, expect, it, vi } from 'vitest'
import { act, cleanup, render } from '@testing-library/react'
import { h } from '../../lib/html'
import { ok } from '../../lib/result'
import type { PatchbayShutGuestPath, PatchbaySnapshot } from '../../patchbay/patchbay-model'
import { PatchbayRack } from './patchbay-rack'
import type { PatchbayTransport } from '../../patchbay/patchbay-relay'

const snapshot = (shutGuestPaths: readonly PatchbayShutGuestPath[]): PatchbaySnapshot => ({
  groups: [], refusedGroups: [], unresolvedKeepers: [], patches: [], refusedPatches: [], shutGuestPaths, templates: [],
  refusedTemplates: [], availableTools: [], availableAddons: [], outJacks: [], configuredKeeperNames: ['luna', 'nova'],
  goalThroughput: { linkedGoalIds: [] }, passageReadError: null, passageUnreadQueues: [], passageOldestAt: null,
  passageUnreadableLines: null,
})
const notCalled = async (): Promise<never> => { throw new Error('this file saves nothing on the rack') }

const mount = async (initialSnapshot: PatchbaySnapshot) => {
  const transport: PatchbayTransport = {
    loadSnapshot: vi.fn(async () => ok(initialSnapshot)),
    savePatch: notCalled,
    deletePatch: notCalled,
    saveGroup: notCalled,
    deleteGroup: notCalled,
  }
  let view: ReturnType<typeof render> | undefined
  await act(async () => {
    view = render(h(PatchbayRack, {
      isAdmin: true, canWrite: true, initialSnapshot, transport, keeperNames: ['luna', 'nova'],
    }))
  })
  return view!
}

describe('a Keeper whose Slack guests no patch lets in', () => {
  afterEach(cleanup)

  it('is a fault of the rack, by its Keeper and the patch in the way', async () => {
    const view = await mount(snapshot([
      { keeperName: 'luna', reason: 'NOT_WIRED', patchId: null },
      { keeperName: 'nova', reason: 'TURNED_OFF', patchId: 'nova-guests' },
      { keeperName: 'sol', reason: 'NOT_VOUCHED', patchId: 'sol-guests' },
    ]))
    expect(view.getByTestId('pb-mod-faults').textContent).toContain('3건')
    expect(view.getByTestId('pb-fault-guest-path-luna').textContent).toContain('luna')
    expect(view.getByTestId('pb-fault-guest-path-nova').textContent).toContain('nova-guests')
    expect(view.getByTestId('pb-fault-guest-path-sol').textContent).toContain('sol-guests')
  })

  it('leaves no fault once every path is open', async () => {
    const view = await mount(snapshot([]))
    expect(view.queryByTestId('pb-mod-faults')).toBeNull()
  })
})
