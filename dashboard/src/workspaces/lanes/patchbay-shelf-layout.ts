/** What the cables drawn over the shelves are measured against. */

import type { PatchbayGroup, PatchbayPatch } from '../../patchbay/patchbay-model'
import type { RackMode } from './patchbay-rack-scope'
import type { ShelfModules } from './patchbay-shelf-modules'
import type { ShelfView } from './patchbay-shelf-view'

/** The absolute SVG starts at the padding edge. Its coordinates apply
 * to both measured jacks and the free end being dragged. */
export function cableFrame(chassis: HTMLElement) {
  const box = chassis.getBoundingClientRect()
  return {
    left: box.left + chassis.clientLeft - chassis.scrollLeft,
    top: box.top + chassis.clientTop - chassis.scrollTop,
    width: chassis.clientWidth || box.width,
    height: chassis.clientHeight || box.height,
  }
}

/** Changes whenever a card or a jack of the shelves can move, so the cables are measured again. */
export function shelfLayoutSignature(input: {
  readonly mode: RackMode
  readonly wiredJacks: ReadonlySet<string>
  readonly shelf: ShelfModules
  readonly presetId: string | null
  readonly draft: PatchbayPatch | null
  readonly view: ShelfView
  readonly showsAllFlows: boolean
  readonly armedOutJack: string | null
  readonly selectedCableId: string | null
  readonly groups: readonly PatchbayGroup[]
}): string {
  const { mode, shelf, draft, view } = input
  const viewing = mode === 'view'
  return [
    mode,
    // A changed jack can replace a socket without resizing either module.
    JSON.stringify([...input.wiredJacks]),
    // In 보기 the shelves hold the modules the cables name; a cable added elsewhere adds a card to measure.
    viewing ? [...shelf.scope].sort().join(',') : '',
    input.presetId ?? '',
    draft?.id ?? '',
    draft?.archetype ?? '',
    draft?.cover ?? '',
    view.category,
    view.focusedGoalId ?? 'all',
    [...view.expanded].sort().join(','),
    viewing ? '' : view.toolFilter,
    input.showsAllFlows ? '1' : '0',
    input.armedOutJack ?? '',
    JSON.stringify((draft?.utilities ?? []).map((u) => [u.id, u.branches])),
    input.groups.map((g) => `${g.id}:${g.members.length}:${view.quorumOf(g.id)}`).join(','),
    JSON.stringify(shelf.allAddons.map((a) => [a.runId, a.installationId, a.outputs, a.outPorts, a.actions])),
    input.selectedCableId ?? '',
  ].join('|')
}
