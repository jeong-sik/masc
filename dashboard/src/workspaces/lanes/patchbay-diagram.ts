/**
 * A patch as Mermaid flowchart text (RFC a-patch-draws-itself-as-a-flowchart D1).
 *
 * The server's rack layout gives the boxes and the cards in them: one `subgraph` per bay, in bay order, holding
 * that bay's modules in slot order. Each cable of the layout is one edge, in the layout's cable order, which is
 * the document's: the k-th edge is `c<k>` and stands for the k-th cable. A cable with a gate is dotted, a cable
 * that runs back to an earlier bay is thick, and every other one is solid.
 *
 * Names come from the rack's own rules (`stageCardName`, `portLabelOn`, `humanFilterLabel`,
 * `humanGateLabel`), and every piece of text passes `mermaidLabel`, so no name can change the text's grammar.
 * The text has no state: the same patch, layout and names give the same text.
 */

import { parseModuleAddr, splitInJack, splitOutJack } from '../../lib/patchbay-address'
import type { ChannelNames } from '../../patchbay/patchbay-channel-filter'
import type { ChannelNamesForCable } from './patchbay-slack-channels'
import { hasGate } from '../../patchbay/patchbay-gate'
import {
  humanFilterLabel,
  humanGateLabel,
  portLabelOn,
  type PatchbayCable,
  type PatchbayModuleKind,
  type PatchbayPatch,
  type PatchbayPlacedModule,
  type PatchbayRackLayout,
  type PatchbayUtility,
} from '../../patchbay/patchbay-model'
import { diagramLinks, type DiagramCable, type DiagramLink } from './patchbay-diagram-links'
import { cableGateExpr } from './patchbay-rack-status'
import { slotKey, stageCardName } from './patchbay-stage-model'

/** The ASCII characters a quoted Mermaid label keeps as they are. Every other ASCII character is written as a
 *  `#<code>;` reference, which Pele reads back as that character. Characters past ASCII stay as they are. */
const KEPT_ASCII = /^[A-Za-z0-9 _.:/-]$/u
const ASCII_END = 0x80

export function mermaidLabel(text: string): string {
  let out = ''
  for (const ch of text) {
    const code = ch.codePointAt(0)!
    out += code < ASCII_END && !KEPT_ASCII.test(ch) ? `#${code};` : ch
  }
  return out
}

function nodeShape(kind: PatchbayModuleKind, utility: PatchbayUtility | undefined, label: string): string {
  const text = `"${mermaidLabel(label)}"`
  switch (kind) {
    case 'KEEPER':
      return `([${text}])`
    case 'GROUP':
      return `[[${text}]]`
    case 'TASKS':
    case 'VERIFIER':
    case 'BOARD':
    case 'GOAL':
    case 'SCHEDULE':
      return `[(${text})]`
    case 'TOOL':
    case 'ADDON':
      return `[${text}]`
    case 'FUSION':
      return `{{${text}}}`
    case 'WALK':
      return `[/${text}/]`
    case 'UTILITY':
      if (utility === undefined) return `[${text}]`
      switch (utility.kind) {
        case 'GATE':
        case 'SWITCH':
          return `{${text}}`
        case 'FUSION_INPUT':
        case 'FUSION_PANEL':
        case 'FUSION_JUDGE':
        case 'FUSION_FINAL':
        case 'FUSION_OUTPUT':
          return `{{${text}}}`
      }
  }
}

function utilityOf(module: PatchbayPlacedModule, utilities: readonly PatchbayUtility[]): PatchbayUtility | undefined {
  const addr = parseModuleAddr(module.address)
  return addr?.kind === 'utility' ? utilities.find((u) => u.id === addr.id) : undefined
}

/** What an edge says: the port it leaves, the port it reaches, and the filter and gate the cable holds. */
function edgeLabels(
  cable: PatchbayCable,
  count: number,
  groupNameById: ReadonlyMap<string, string>,
  channelNames: ChannelNames | undefined,
) {
  const out = splitOutJack(cable.fromJack)
  const inp = splitInJack(cable.toJack)
  const from = out === null ? cable.fromJack : portLabelOn(parseModuleAddr(out.module)?.kind ?? null, out.port)
  const to = inp === null ? cable.toJack : portLabelOn(parseModuleAddr(inp.module)?.kind ?? null, inp.port)
  const filter = cable.whenFilter.trim()
  const parts: string[] = []
  if (filter !== '' && filter !== 'any') parts.push(humanFilterLabel(filter, channelNames))
  if (hasGate(cable.gate)) parts.push(humanGateLabel(cable.gate, groupNameById))
  if (cable.review) parts.push(`검토 ${cable.review}`)
  if (cable.excludeActor) parts.push('행위자 제외')
  if (cable.members) parts.push(`받을 구성원 ${cable.members.join(', ')}`)
  const describe = (ports: string) => [count === 1 ? ports : `케이블 ${count}개`, ...parts].join(' · ')
  return {
    full: describe(`${from} → ${to}`),
    outgoing: describe(from),
    incoming: count === 1 ? to : '받음',
  }
}

type EdgeLine = 'solid' | 'dotted' | 'thick'

function edgeLine(wire: DiagramCable, utilities: readonly PatchbayUtility[]): EdgeLine {
  if (hasGate(cableGateExpr(wire.cable, utilities))) return 'dotted'
  switch (wire.geometry) {
    case 'FEEDBACK':
      return 'thick'
    case 'FORWARD':
    case 'INTRA_BAY':
      return 'solid'
  }
}

function edgeText(id: string, from: string, to: string, line: EdgeLine, label: string): string {
  const text = `"${mermaidLabel(label)}"`
  switch (line) {
    case 'solid':
      return `${from} ${id}@-- ${text} --> ${to}`
    case 'dotted':
      return `${from} ${id}@-. ${text} .-> ${to}`
    case 'thick':
      return `${from} ${id}@== ${text} ==> ${to}`
  }
}

/** The k-th edge id, which names the k-th cable of the layout. */
export const diagramEdgeId = (index: number) => `c${index}`

/** Each routed cable's line in the picture, by cable id. */
export function diagramEdgeIds(layout: Pick<PatchbayRackLayout, 'cables'>): ReadonlyMap<string, string> {
  return new Map(layout.cables.map((routed, index) => [routed.cableId, diagramEdgeId(index)]))
}

interface DiagramSource {
  readonly text: string
  /** Expanded return jacks for the picture only. The text keeps the true graph. */
  readonly drawing?: string
}

/** In a compact view the k-th arrow belongs to the k-th set of cables. */
export interface PatchDiagramOverview extends DiagramSource {
  readonly cableIds: readonly (readonly string[])[]
}

/** The text, or the first cable the layout and the patch disagree on: a layout made from another document than
 *  the cables, such as the server's layout of a patch edited since. */
export type PatchDiagram =
  | (DiagramSource & { readonly kind: 'text'; readonly overview: PatchDiagramOverview | null })
  | { readonly kind: 'layout_mismatch'; readonly cableId: string }

export function patchDiagram(
  patch: Pick<PatchbayPatch, 'cables' | 'utilities'>,
  layout: PatchbayRackLayout,
  groupNameById: ReadonlyMap<string, string>,
  channelNamesFor?: ChannelNamesForCable,
): PatchDiagram {
  const lines = ['flowchart LR']
  const nodeAt = new Map<string, { readonly id: string; readonly address: string }>()
  const cards = new Map<string, { readonly row: number; readonly title: string }>()
  layout.bays.forEach((bay, bayOrder) => {
    lines.push(`  subgraph b${bayOrder}["${mermaidLabel(bay.title)}"]`)
    for (const module of [...bay.modules].sort((a, b) => a.slotIndex - b.slotIndex)) {
      const id = `n${nodeAt.size}`
      nodeAt.set(slotKey(bay.index, module.slotIndex), { id, address: module.address })
      const name = stageCardName(module, groupNameById, patch.utilities)
      const label = name.sub === null ? name.title : `${name.title} · ${name.sub}`
      const utility = utilityOf(module, patch.utilities)
      const title = utility?.kind === 'GATE' && hasGate(utility.gate)
        ? `${label} · ${humanGateLabel(utility.gate, groupNameById)}`
        : label
      cards.set(id, { row: lines.length, title: name.title })
      lines.push(`    ${id}${nodeShape(module.kind, utility, title)}`)
    }
    lines.push('  end')
  })
  const cableById = new Map(patch.cables.map((cable) => [cable.id, cable]))
  // Every cable is drawn once: none is left out of the layout, and the layout routes none twice.
  const routedIds = new Set<string>()
  for (const routed of layout.cables) {
    if (routedIds.has(routed.cableId)) return { kind: 'layout_mismatch', cableId: routed.cableId }
    routedIds.add(routed.cableId)
  }
  const unrouted = patch.cables.find((cable) => !routedIds.has(cable.id))
  if (unrouted !== undefined) return { kind: 'layout_mismatch', cableId: unrouted.id }
  const edges: DiagramCable[] = []
  for (const routed of layout.cables) {
    const cable = cableById.get(routed.cableId)
    const from = nodeAt.get(slotKey(routed.fromBay, routed.fromSlot))
    const to = nodeAt.get(slotKey(routed.toBay, routed.toSlot))
    if (
      cable === undefined || from === undefined || to === undefined
      || splitOutJack(cable.fromJack)?.module !== from.address || splitInJack(cable.toJack)?.module !== to.address
    ) {
      return { kind: 'layout_mismatch', cableId: routed.cableId }
    }
    edges.push({ from: from.id, to: to.id, geometry: routed.geometry, cable })
  }

  // Pele stacks the captions of self-loops on top of each other and may
  // clip even one long label. Show each return at a separate receiving jack
  // in the same bay. Preserve cable order, edge ids and the exported loops.
  const draw = (links: readonly DiagramLink[]): DiagramSource => {
    const expanded = links.some(({ first }) => first.from === first.to) ? [...lines] : null
    const original = [...lines]
    links.forEach(({ first: wire, cableIds }, index) => {
      const labels = edgeLabels(wire.cable, cableIds.length, groupNameById, channelNamesFor?.(wire.cable))
      const line = edgeLine(wire, patch.utilities)
      const edge = (to: string, label: string) =>
        `  ${edgeText(diagramEdgeId(index), wire.from, to, line, label)}`
      const full = edge(wire.to, labels.full)
      original.push(full)
      if (expanded === null) return
      if (wire.from !== wire.to) {
        expanded.push(full)
        return
      }
      const card = cards.get(wire.to)!
      const jack = `in${index}`
      expanded[card.row] += `\n    ${jack}["${mermaidLabel(`↩ ${card.title} · ${labels.incoming}`)}"]`
      expanded.push(edge(jack, labels.outgoing))
    })
    return { text: original.join('\n'), drawing: expanded?.join('\n') }
  }
  const links = diagramLinks(edges)
  const overview = links.length === edges.length ? null : {
    ...draw(links),
    cableIds: links.map(link => link.cableIds),
  }
  const full = overview === null ? links : edges.map(first => ({ first, cableIds: [first.cable.id] }))
  return { kind: 'text', ...draw(full), overview }
}
