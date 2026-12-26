/** Two saved cables for the browser journey. The fixture only accepts the
 * intended move or its inverse and enforces the shared revision protocol. */
import { ok } from '../src/lib/result'
import { HALF_HOUR_SEC } from '../src/flow-views/scene'
import { inJack, outJack } from '../src/workspaces/lanes/patchbay-address'
import { createEmptyPatch, newCable, renderPatchToml, type PatchbayPatch, type PatchbaySnapshot } from '../src/workspaces/lanes/patchbay-model'
import type { PatchbayTransport } from '../src/workspaces/lanes/patchbay-relay'

const group = inJack('group:press', 'broadcast')
const target = inJack('keeper:morning-editor', 'inbox')
const sender = 'addon:desk/press'
const fresh = outJack(sender, 'new'), filed = outJack(sender, 'filed')
const personal = newCable([], filed, inJack('keeper:blue-reader', 'inbox'))
const team = newCable([personal], fresh, group)
const last = Math.floor(Date.now() / 1000 / HALF_HOUR_SEC) * HALF_HOUR_SEC
const readings = new URL(location.href).searchParams.has('bars') ? {
  recentDeliveries: [{ startsAt: last - HALF_HOUR_SEC, deliveredCount: 2 }, { startsAt: last, deliveredCount: 3 }],
} : {}
const id = 'daily'
const patch = (end: string, rev: number): PatchbayPatch => ({
  ...createEmptyPatch(id, '편집부 새 소식'), enabled: true, revision: 'v' + rev,
  access: { owner: null, editable: true, deletable: true },
  cables: [{ ...personal, ...readings }, { ...team, ...readings, toJack: end }],
})

export function makePatches() {
  let current = patch(group, 1)
  const writes: string[][] = []
  const read = (): PatchbaySnapshot => ({
    patches: [current], refusedPatches: [], shutGuestPaths: [], templates: [], refusedTemplates: [],
    refusedGroups: [], unresolvedKeepers: [], availableTools: [], availableAddons: [],
    outJacks: [fresh, filed].map(jack => ({ jack, produced: true })),
    goalThroughput: { linkedGoalIds: [] }, passageReadError: null, passageUnreadQueues: [],
    passageOldestAt: null, passageUnreadableLines: 0,
    groups: [{
      id: 'press', name: '편집부', description: '', instructions: '', goals: [], requiredIdentities: [],
      members: [{ name: 'morning-editor', status: 'IDLE' }], outJacks: [], checks: [], checkRuns: null,
    }],
  })
  const unavailable = async (): Promise<never> => { throw new Error('unexpected request') }
  const transport: PatchbayTransport = {
    loadSnapshot: async () => ok(read()),
    savePatch: async (key, document, create, revision) => {
      const next = patch(writes.length === 0 ? target : group, writes.length + 2)
      if (key !== id || create || current.revision !== revision || document !== renderPatchToml(next)) {
        throw new Error('unexpected move or revision')
      }
      current = next
      writes.push(next.cables.map(c => c.toJack))
      return ok({ kind: 'saved' as const, patch: current })
    },
    saveGroup: unavailable, deleteGroup: unavailable, deletePatch: unavailable,
  }
  return { transport, writes }
}
