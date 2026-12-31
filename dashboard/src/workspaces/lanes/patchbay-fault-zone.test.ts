import { afterEach, describe, expect, it } from 'vitest'
import { cleanup, render } from '@testing-library/react'
import { h } from '../../lib/html'
import type { PatchbaySnapshot } from '../../patchbay/patchbay-model'
import { FaultZone } from './patchbay-fault-zone'

const snapshot = (over: Partial<PatchbaySnapshot>): PatchbaySnapshot => ({
  groups: [], refusedGroups: [], unresolvedKeepers: [], patches: [], refusedPatches: [], shutGuestPaths: [], templates: [],
  refusedTemplates: [], availableTools: [], availableAddons: [], outJacks: [], goalThroughput: { linkedGoalIds: [] },
  passageReadError: null, passageUnreadQueues: [], passageOldestAt: null, passageUnreadableLines: 0, ...over,
})

describe('lines of the passage record that the server could not read', () => {
  afterEach(cleanup)

  it('are one more fault beside the others, with how many they are', () => {
    const view = render(h(FaultZone, {
      snapshot: snapshot({
        passageUnreadableLines: 16,
        shutGuestPaths: [{ keeperName: 'luna', reason: 'NOT_WIRED', patchId: null }],
      }),
    }))
    expect(view.getByTestId('pb-fault-passage-lines').textContent).toContain('16')
    expect(view.getByTestId('pb-fault-guest-path-luna')).toBeTruthy()
    expect(view.getByTestId('pb-mod-faults').textContent).toContain('2건')
  })

  it('are no fault when all were read, or when nobody counted them', () => {
    for (const passageUnreadableLines of [0, null]) {
      const view = render(h(FaultZone, { snapshot: snapshot({ passageUnreadableLines }) }))
      expect(view.queryByTestId('pb-mod-faults')).toBeNull()
      view.unmount()
    }
  })
})
