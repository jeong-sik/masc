/** Two saved cables for the browser journey. The fixture only accepts the
 * intended move or its inverse and enforces the shared revision protocol. */
import { ok } from '../src/lib/result'
import { HALF_HOUR_SEC } from '../src/flow-views/scene'
import { inJack, outJack } from '../src/lib/patchbay-address'
import { createEmptyPatch, newCable, renderPatchToml, type PatchbayPatch, type PatchbaySnapshot } from '../src/patchbay/patchbay-model'
import type { PatchbayTransport } from '../src/patchbay/patchbay-relay'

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
  const exercise = new URL(location.href).searchParams.get('choice')
  const senderChoice = exercise === 'sender'
  const actorChoice = exercise === 'actor'
  const ports = ['press', 'orbit'].map(installationId => {
    const jack = outJack('addon:desk/' + installationId, 'new')
    return { runId: 'desk', installationId, title: '편집부', actions: [], outputs: ['new'], inPorts: [],
      outPorts: ['new'], outJacks: [{jack, produced: true}] }
  })
  const done = outJack('domain:tasks', 'task_done')
  const first = newCable([], senderChoice ? fresh : done, personal.toJack)
  const other = { ...newCable([first], senderChoice ? outJack('addon:desk/orbit', 'new') : done, target),
    excludeActor: actorChoice }
  const added = { ...newCable([first, other], other.fromJack, inJack('keeper:valley-editor','inbox')),
    excludeActor: actorChoice }
  let current = !exercise ? patch(group, 1) : { ...patch(group,1), cables: [first, other] }
  const writes: string[][] = []
  const read = (): PatchbaySnapshot => ({
    patches: [current], refusedPatches: [], shutGuestPaths: [], templates: [], refusedTemplates: [],
    refusedGroups: [], unresolvedKeepers: [], availableTools: [], availableAddons: senderChoice ? ports : [],
    outJacks: senderChoice ? ports.flatMap(p => p.outJacks)
      : (actorChoice ? [done] : [fresh, filed]).map(jack => ({ jack, produced: true })),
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
      const next = exercise ? { ...current, revision:'v2', cables:[first,other,added] }
        : patch(writes.length === 0 ? target : group, writes.length + 2)
      if (key !== id || create || current.revision !== revision || document !== renderPatchToml(next)) {
        throw new Error('unexpected move or revision')
      }
      current = next
      writes.push(exercise ? [added.fromJack,added.toJack,String(added.excludeActor)] : next.cables.map(c => c.toJack))
      return ok({ kind: 'saved' as const, patch: current })
    },
    saveGroup: unavailable, deleteGroup: unavailable, deletePatch: unavailable,
  }
  return { transport, writes }
}
