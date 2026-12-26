/**
 * The patch as the server laid it out: one card for each module on its stage,
 * and each cable between the two cards it joins.
 *
 * The card a cable end belongs to is read from the stage and slot the server
 * gave for that cable. No jack is parsed here to find its module, so a module
 * kind this screen has no grammar for is still drawn.
 */

import { err, ok, type Result } from '../../lib/result'
import { parseModuleAddr, splitInJack, splitOutJack } from '../../lib/patchbay-address'
import {
  utilityKindLabel,
  type PatchbayCable,
  type PatchbayCableGeometry,
  type PatchbayModuleKind,
  type PatchbayPlacedModule,
  type PatchbayRackLayout,
  type PatchbayUtility,
} from '../../patchbay/patchbay-model'

/** One jack of a card that at least one cable uses. */
export interface StageSocket {
  readonly jack: string
  /** The jack without its module, as `portLabelOn` takes it. */
  readonly port: string
  readonly cableIds: readonly string[]
}

export interface StageCard {
  readonly address: string
  readonly kind: PatchbayModuleKind
  readonly slotIndex: number
  readonly inSockets: readonly StageSocket[]
  readonly outSockets: readonly StageSocket[]
}

export interface StageColumn {
  readonly index: number
  readonly bayId: string
  readonly title: string
  readonly pinned: boolean
  readonly cards: readonly StageCard[]
}

export interface StageWire {
  readonly cableId: string
  readonly geometry: PatchbayCableGeometry
  readonly fromJack: string
  readonly toJack: string
  readonly toAddress: string
  /** The kinds of the two cards it joins. */
  readonly fromKind: PatchbayModuleKind
  readonly toKind: PatchbayModuleKind
}

export interface StageModel {
  readonly columns: readonly StageColumn[]
  readonly wires: readonly StageWire[]
}

type SocketsByJack = Map<string, StageSocket>

/** The seat of a module in a layout: its bay and its slot there. A routed cable names its two ends this way. */
export function slotKey(bayIndex: number, slotIndex: number): string {
  return `${bayIndex}:${slotIndex}`
}

function addCable(
  byCard: Map<string, SocketsByJack>,
  cardKey: string,
  jack: string,
  port: string,
  cableId: string,
): void {
  const byJack: SocketsByJack = byCard.get(cardKey) ?? new Map()
  byCard.set(cardKey, byJack)
  byJack.set(jack, { jack, port, cableIds: [...(byJack.get(jack)?.cableIds ?? []), cableId] })
}

function socketsOf(byJack: SocketsByJack | undefined): readonly StageSocket[] {
  return [...(byJack?.values() ?? [])]
}

/**
 * Joins the cables of a patch to the layout the server sent with it. `Error`
 * when the two do not describe the same patch: the layout was worked out for
 * another document, and drawing it would show cables that are not there.
 */
export function buildStageModel(
  cables: readonly PatchbayCable[],
  layout: PatchbayRackLayout,
): Result<StageModel, string> {
  const cableById = new Map(cables.map((cable) => [cable.id, cable]))
  const placedAt = new Map<string, PatchbayPlacedModule>()
  for (const bay of layout.bays) {
    for (const placed of bay.modules) placedAt.set(slotKey(bay.index, placed.slotIndex), placed)
  }

  const outsByCard = new Map<string, SocketsByJack>()
  const insByCard = new Map<string, SocketsByJack>()
  const wires: StageWire[] = []
  for (const routed of layout.cables) {
    const cable = cableById.get(routed.cableId)
    if (cable === undefined) return err(`배치에 있는 연결 ${routed.cableId}이(가) 패치에 없습니다`)
    const fromKey = slotKey(routed.fromBay, routed.fromSlot)
    const toKey = slotKey(routed.toBay, routed.toSlot)
    const fromCard = placedAt.get(fromKey)
    const toCard = placedAt.get(toKey)
    if (fromCard === undefined || toCard === undefined) {
      return err(`연결 ${routed.cableId}의 양 끝 카드가 배치에 없습니다`)
    }
    const from = splitOutJack(cable.fromJack)
    const to = splitInJack(cable.toJack)
    if (from?.module !== fromCard.address || to?.module !== toCard.address) {
      return err(`연결 ${routed.cableId}이(가) 배치와 다른 모듈에 꽂혀 있습니다`)
    }
    addCable(outsByCard, fromKey, cable.fromJack, from.port, cable.id)
    addCable(insByCard, toKey, cable.toJack, to.port, cable.id)
    wires.push({
      cableId: cable.id,
      geometry: routed.geometry,
      fromJack: cable.fromJack,
      toJack: cable.toJack,
      toAddress: toCard.address,
      fromKind: fromCard.kind,
      toKind: toCard.kind,
    })
  }

  const columns = [...layout.bays]
    .sort((a, b) => a.index - b.index)
    .map((bay) => ({
      index: bay.index,
      bayId: bay.bayId,
      title: bay.title,
      pinned: bay.pinned,
      cards: [...bay.modules]
        .sort((a, b) => a.slotIndex - b.slotIndex)
        .map((placed) => {
          const key = slotKey(bay.index, placed.slotIndex)
          return {
            address: placed.address,
            kind: placed.kind,
            slotIndex: placed.slotIndex,
            inSockets: socketsOf(insByCard.get(key)),
            outSockets: socketsOf(outsByCard.get(key)),
          }
        }),
    }))
  return ok({ columns, wires })
}

export function stageKindLabel(kind: PatchbayModuleKind): string {
  switch (kind) {
    case 'KEEPER':
      return 'Keeper'
    case 'GROUP':
      return '그룹'
    case 'GOAL':
      return '목표'
    case 'TASKS':
      return '작업'
    case 'VERIFIER':
      return '검증'
    case 'FUSION':
      return '패널 심의'
    case 'BOARD':
      return 'Board'
    case 'SCHEDULE':
      return '예약'
    case 'ADDON':
      return 'Add-on'
    case 'TOOL':
      return '도구'
    case 'UTILITY':
      return '제어'
    case 'WALK':
      return 'walk'
  }
}

export interface StageCardName {
  readonly title: string
  /** A second line that tells two cards with the same title apart. */
  readonly sub: string | null
}

const WHOLE_DOMAIN_SCOPE = 'domain'

/** What a card is called. An address is `<scope>:<name>`; the scope `domain`
 *  stands for every object of the card's kind, so the kind names the card. */
export function stageCardName(
  card: Pick<StageCard, 'address' | 'kind'>,
  groupNameById: ReadonlyMap<string, string>,
  utilities: readonly PatchbayUtility[],
): StageCardName {
  const cut = card.address.indexOf(':')
  const scope = cut < 0 ? '' : card.address.slice(0, cut)
  const name = card.address.slice(cut + 1)
  if (scope === WHOLE_DOMAIN_SCOPE) return { title: `${stageKindLabel(card.kind)} 전체`, sub: null }
  switch (card.kind) {
    case 'GROUP': {
      const groupName = groupNameById.get(name)
      return groupName === undefined || groupName === name ? { title: name, sub: null } : { title: groupName, sub: name }
    }
    case 'UTILITY': {
      const utility = utilities.find((u) => u.id === name)
      if (utility === undefined) return { title: name, sub: null }
      if ('fusionPreset' in utility) {
        return { title: utilityKindLabel(utility.kind), sub: 'fusionMember' in utility ? utility.fusionMember : utility.fusionPreset }
      }
      return { title: utilityKindLabel(utility.kind), sub: name }
    }
    case 'ADDON': {
      const slash = name.indexOf('/')
      return slash < 0 ? { title: name, sub: null } : { title: name.slice(slash + 1), sub: name.slice(0, slash) }
    }
    case 'SCHEDULE': {
      const addr = parseModuleAddr(card.address)
      return { title: addr?.kind === 'schedule' ? addr.id : name, sub: null }
    }
    case 'KEEPER':
    case 'GOAL':
    case 'TASKS':
    case 'VERIFIER':
    case 'FUSION':
    case 'BOARD':
    case 'TOOL':
    case 'WALK':
      return { title: name, sub: null }
  }
}

export interface StagePoint {
  readonly x: number
  readonly y: number
}

/** What a wire that does not run straight on to a later stage goes around. */
export interface StageWireFrame {
  /** Top and bottom of the card the wire arrives at. */
  readonly toCardTop: number
  readonly toCardBottom: number
  /** The free height between two cards of one stage. */
  readonly rowGap: number
  /** A height below every card, where wires run back to an earlier stage. */
  readonly floorY: number
  /** Sets wires of one kind apart so that they do not lie on each other. */
  readonly lane: number
}

/** How far a wire leaves a socket sideways before it turns. */
export const STAGE_WIRE_GUTTER_PX = 10
/** The distance between two wires that share a gutter. */
export const STAGE_WIRE_LANE_STEP_PX = 5
/** Wires of one route share this many lanes before they overlap again. */
export const STAGE_WIRE_LANES = 3
/** The room one side of a stage needs for its wires: the lanes of those that
 *  stay in the stage, then the lanes of those that return to an earlier one.
 *  Two stages stand twice this apart, so the wires of one do not run into the
 *  wires of the next. */
export const STAGE_GUTTER_ROOM_PX = STAGE_WIRE_GUTTER_PX + 2 * STAGE_WIRE_LANES * STAGE_WIRE_LANE_STEP_PX

function n(value: number): string {
  return String(Math.round(value * 10) / 10)
}

/**
 * The path of one cable, by the route the server gave it.
 * - `FORWARD` runs on to a later stage as one curve.
 * - `INTRA_BAY` leaves to the right, crosses in the free row next to the card
 *   it arrives at, and enters from the left, so it does not cross a card.
 * - `FEEDBACK` returns to an earlier stage below every card, in lanes further
 *   from the cards than the lanes of the wires that stay in a stage.
 */
export function stageWirePath(
  geometry: PatchbayCableGeometry,
  from: StagePoint,
  to: StagePoint,
  frame: StageWireFrame,
): string {
  const stay = STAGE_WIRE_GUTTER_PX + frame.lane * STAGE_WIRE_LANE_STEP_PX
  switch (geometry) {
    case 'FORWARD': {
      const reach = Math.max(STAGE_WIRE_GUTTER_PX * 2, (to.x - from.x) / 2)
      return `M ${n(from.x)} ${n(from.y)} C ${n(from.x + reach)} ${n(from.y)}, ${n(to.x - reach)} ${n(to.y)}, ${n(to.x)} ${n(to.y)}`
    }
    case 'INTRA_BAY': {
      const crossY = from.y <= to.y ? frame.toCardTop - frame.rowGap / 2 : frame.toCardBottom + frame.rowGap / 2
      return `M ${n(from.x)} ${n(from.y)} H ${n(from.x + stay)} V ${n(crossY)} H ${n(to.x - stay)} V ${n(to.y)} H ${n(to.x)}`
    }
    case 'FEEDBACK': {
      const back = stay + STAGE_WIRE_LANES * STAGE_WIRE_LANE_STEP_PX
      const floor = frame.floorY + frame.lane * STAGE_WIRE_LANE_STEP_PX
      return `M ${n(from.x)} ${n(from.y)} H ${n(from.x + back)} V ${n(floor)} H ${n(to.x - back)} V ${n(to.y)} H ${n(to.x)}`
    }
  }
}
