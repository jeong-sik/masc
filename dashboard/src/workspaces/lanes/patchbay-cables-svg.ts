/**
 * DOM-measured SVG overlay for the two shelves or the connected columns.
 *
 * Jacks can wrap onto several rows. Wires pass behind their labels and
 * meet in the open corridor where captions and stop marks can be read.
 */

import { html } from '../../lib/html'
import { isUnmodifiedKeyDown } from '../../lib/keyboard'
import { useId, useLayoutEffect, useMemo, useState } from 'react'
import type { ParsedModuleAddr } from '../../lib/patchbay-address'
import {
  cableDelivery,
  cableFlowStateLabel,
  silentJackReason,
  describeCableFlow,
  formatLastActivityKo,
  formatUndeliveredKo,
  parseInJack,
  parseOutJack,
  wakeModeText,
  type GateEvalContext,
  type PatchbayCable,
  type PatchbaySignalKind,
  type PatchbayUtility,
} from '../../patchbay/patchbay-model'
import { drawnCableState, type CableDrawContext } from './patchbay-rack-status'
import type { CableActivity } from './patchbay-cable-activity'
import { PatchbayPreviewStop, PatchbayWirePacket, previewStopLabel, previewTag } from './patchbay-wire-packet'
import type { PreviewGateStop } from './patchbay-signal-flow'
import { clamp } from '../../components/common/pan-zoom'
import { cableLanes, laneOffset, shelfLaneY, singleLane, type CableLane, type ShelfScroll } from './patchbay-cable-lanes'
import { cableFrame } from './patchbay-shelf-layout'

export type JackShelf = 'top' | 'bot'

export interface Point2D {
  readonly x: number
  readonly y: number
}

export interface CorridorBounds {
  readonly top: number
  readonly bottom: number
}

export interface GhostWireState {
  readonly fromJack: string
  readonly pointer: Point2D | null
  readonly snappedInJack: string | null
  readonly compatible: boolean
}

export interface PatchbayCablesSvgProps {
  readonly chassisEl: HTMLDivElement | null
  readonly horizontal?: 'step' | 'curve'
  readonly cables: readonly PatchbayCable[]
  readonly utilities: readonly PatchbayUtility[]
  readonly groupNameById: ReadonlyMap<string, string>
  readonly gateContext: GateEvalContext
  readonly producedByJack: ReadonlyMap<string, boolean>
  readonly nowSec: number
  readonly selectedCableId: string | null
  readonly hoveredCableId: string | null
  readonly focusedCableIds: ReadonlySet<string> | null
  readonly unsavedCableIds: ReadonlySet<string>
  readonly ghostWire: GhostWireState | null
  readonly activity: CableActivity
  readonly previewStops: ReadonlyMap<string, PreviewGateStop>
  /** What each cable at work says, by cable id. */
  readonly workByCable: ReadonlyMap<string, string>
  readonly layoutSignature: string
  readonly onSelectCable: (cableId: string) => void
  readonly onInspectCable: (cableId: string) => void
  readonly onHoverCable: (cableId: string | null) => void
}

function fmt(n: number): string {
  return (Math.round(n * 10) / 10).toString()
}

function xy(point: Point2D): string {
  return `${fmt(point.x)} ${fmt(point.y)}`
}

type Caption = Point2D & { readonly width: number }

function captionsOverlap(a: Caption, b: Caption) {
  return Math.abs(a.y - b.y) < 22 && Math.abs(a.x - b.x) < (a.width + b.width) / 2 + 2
}

function cubicPointAndAngle(
  p0: Point2D,
  p1: Point2D,
  p2: Point2D,
  p3: Point2D,
  t: number,
): { readonly x: number; readonly y: number; readonly deg: number } {
  const mt = 1 - t
  const x = mt * mt * mt * p0.x + 3 * mt * mt * t * p1.x + 3 * mt * t * t * p2.x + t * t * t * p3.x
  const y = mt * mt * mt * p0.y + 3 * mt * mt * t * p1.y + 3 * mt * t * t * p2.y + t * t * t * p3.y
  const dx = 3 * mt * mt * (p1.x - p0.x) + 6 * mt * t * (p2.x - p1.x) + 3 * t * t * (p3.x - p2.x)
  const dy = 3 * mt * mt * (p1.y - p0.y) + 6 * mt * t * (p2.y - p1.y) + 3 * t * t * (p3.y - p2.y)
  const deg = (Math.atan2(dy, dx) * 180) / Math.PI
  return { x, y, deg }
}

/**
 * Pure corridor cubic Bezier cable router with convex-hull containment.
 *
 * - `top -> top`: exits straight downward, hangs in a calm U-curve in the upper corridor.
 * - `bot -> bot`: exits straight upward, arches in an inverted U-curve in the lower corridor.
 * - `top -> bot`: exits downward and glides in a gentle S-curve across the open corridor.
 * - `bot -> top`: feedback return S-curve rising cleanly across the open corridor.
 */
export function computeCableGeometry(
  from: Point2D,
  to: Point2D,
  fromShelf: JackShelf,
  toShelf: JackShelf,
  lane: CableLane,
  corridor: CorridorBounds,
  tensionLift: boolean,
): {
  readonly pathD: string
  readonly toMid: string
  readonly mid: Point2D
  readonly arrow: { readonly x: number; readonly y: number; readonly deg: number }
  readonly isFeedback: boolean
} {
  const dx = to.x - from.x
  const absDx = Math.abs(dx)
  const corridorH = Math.max(48, corridor.bottom - corridor.top)
  const lift = tensionLift ? 0.78 : 1

  // Even a bank of vertically aligned jacks needs a distinct clickable
  // stretch per wire. Bend only inside the corridor, with a vertical tangent
  // at the direction marker.
  if (lane.verticalX !== undefined) {
    const x = lane.verticalX
    const y = (corridor.top + corridor.bottom) / 2
    const mid = { x, y }
    const down = fromShelf === 'top'
    const start = down ? corridor.top : corridor.bottom
    const end = down ? corridor.bottom : corridor.top
    const a = fmt((start + y) / 2)
    const b = fmt((end + y) / 2)
    const toMid = `M ${xy(from)} V ${fmt(start)} C ${fmt(from.x)} ${a}, ${fmt(x)} ${a}, ${xy(mid)}`
    return {
      pathD: `${toMid} C ${fmt(x)} ${b}, ${fmt(to.x)} ${b}, ${fmt(to.x)} ${fmt(end)} V ${fmt(to.y)}`,
      toMid, mid, isFeedback: !down, arrow: { ...mid, deg: down ? 90 : -90 },
    }
  }

  // Separate the long, shared part of crowded runs. Their flat middle
  // holds the stop, the direction arrow and the hit area on the same wire.
  // Keep the route still while the pointer moves over it.
  if (lane.count > 1) {
    const y = shelfLaneY(lane, corridor.top, corridor.bottom)
    const isFeedback = fromShelf === toShelf ? dx < 0 : fromShelf === 'bot'
    const x = (from.x + to.x) / 2
    const mid = { x, y }
    const shoulder = dx / 4
    const toMid = `M ${xy(from)} Q ${fmt(from.x)} ${fmt(y)}, ${fmt(from.x + shoulder)} ${fmt(y)} L ${xy(mid)}`
    return {
      pathD: `${toMid} H ${fmt(to.x - shoulder)} Q ${fmt(to.x)} ${fmt(y)}, ${xy(to)}`,
      toMid, mid, isFeedback,
      arrow: { x: x + Math.sign(dx) * clamp(absDx / 4 - 6, 0, absDx / 8), y, deg: dx < 0 ? 180 : 0 },
    }
  }

  const pack = (c1: Point2D, c2: Point2D, isFeedback: boolean) => {
    const midPt = cubicPointAndAngle(from, c1, c2, to, 0.5)
    // On deep jack banks even the midpoint of a loop can land behind a
    // port name. Join two smooth cubics in the open space instead. Keep
    // enough room for the 20px label and its border.
    const inset = Math.min(12, (corridor.bottom - corridor.top) / 2)
    const y = clamp(midPt.y, corridor.top + inset, corridor.bottom - inset)
    // Split at t = 1/2 (de Casteljau). The two halves can have very
    // different lengths, so a stopped packet travels just the first path.
    // Only flatten the join when we move it away from a jack bank.
    const moved = y !== midPt.y
    const mid = { x: midPt.x, y }
    const exit = { x: from.x, y: moved ? y : (from.y + c1.y) / 2 }
    const entry = { x: to.x, y: moved ? y : (to.y + c2.y) / 2 }
    const bend = moved ? y : (c1.y + c2.y) / 2
    const before = { x: mid.x - dx / 4, y: (exit.y + bend) / 2 }
    const after = { x: mid.x + dx / 4, y: (entry.y + bend) / 2 }
    const toMid = `M ${xy(from)} C ${xy(exit)}, ${xy(before)}, ${xy(mid)}`
    return {
      pathD: `${toMid} S ${xy(entry)}, ${xy(to)}`,
      toMid,
      mid,
      arrow: cubicPointAndAngle(mid, after, entry, to, 0.36),
      isFeedback,
    }
  }

  if (fromShelf === 'top' && toShelf === 'top') {
    const baseDepth = clamp(28 + absDx * 0.08, 26, corridorH * 0.72) * lift
    const lowY = Math.max(from.y, to.y)
    const maxY = Math.max(lowY + 12, corridor.bottom - 8)
    const ctrlY = clamp(corridor.top + baseDepth, lowY + 12, maxY)
    return pack({ x: from.x, y: ctrlY }, { x: to.x, y: ctrlY }, dx < 0)
  }

  if (fromShelf === 'bot' && toShelf === 'bot') {
    const baseDepth = clamp(28 + absDx * 0.08, 26, corridorH * 0.72) * lift
    const highY = Math.min(from.y, to.y)
    const minY = Math.min(highY - 12, corridor.top + 8)
    const ctrlY = clamp(corridor.bottom - baseDepth, minY, highY - 12)
    return pack({ x: from.x, y: ctrlY }, { x: to.x, y: ctrlY }, dx < 0)
  }

  const bend = (to.y - from.y) * (tensionLift ? 0.38 : 0.48)
  return pack({ x: from.x, y: from.y + bend }, { x: to.x, y: to.y - bend }, fromShelf === 'bot')
}

export interface SocketMeasurement {
  readonly point: Point2D
  readonly shelf: JackShelf
}

type MeasuredSocket = SocketMeasurement & { readonly halfWidth: number; readonly scroll: ShelfScroll }

function shelfScroll(chassis: HTMLElement, shelf: JackShelf): ShelfScroll {
  const el = chassis.querySelector<HTMLElement>('[data-pb-shelf-scroll="' + shelf + '"]')
  return el ? { left: el.scrollLeft, max: el.scrollWidth - el.clientWidth } : { left: 0, max: 0 }
}

/** Both turns stay in the clear space shared by every row, even after an individual card moves. */
function columnGap(sockets: ReadonlyMap<string, MeasuredSocket>) {
  let left = -Infinity
  let right = Infinity
  // Wires meet socket centres. Labels must clear the outer edges and the
  // outline even when the operator drags both banks towards each other.
  const labels = { left, right }
  for (const { shelf, point, halfWidth } of sockets.values()) {
    if (shelf === 'top') {
      left = Math.max(left, point.x)
      labels.left = Math.max(labels.left, point.x + halfWidth + 2)
    } else {
      right = Math.min(right, point.x)
      labels.right = Math.min(labels.right, point.x - halfWidth - 2)
    }
  }
  return { left, right, labels }
}

function acrossColumns(
  from: Point2D, to: Point2D, gap: ReturnType<typeof columnGap>, lane: CableLane, shape: 'step' | 'curve',
): ReturnType<typeof computeCableGeometry> {
  const width = gap.right - gap.left
  const y = (from.y + to.y) / 2
  const mid = { x: (from.x + to.x) / 2, y }
  // The loose end can be anywhere, including over the sender or an empty receiving bank.
  if (from.x > gap.left || to.x < gap.right || width < 1 || !Number.isFinite(width)) {
    const toMid = `M ${xy(from)} L ${xy(mid)}`
    return { pathD: `${toMid} L ${xy(to)}`, toMid, mid, arrow: { ...mid, deg: 0 }, isFeedback: false }
  }
  // The arrow polygon extends 5.2px forward and 3.8px to either side,
  // plus its stroke. Leave room even for the two outermost bends.
  const centre = (gap.labels.left + gap.labels.right) / 2
  const spread = Math.max(0, (gap.labels.right - gap.labels.left) / 2 - 5)
  const x = centre + laneOffset(lane, 2 * spread)
  const dy = to.y - from.y
  const radius = Math.max(0, Math.min(14, Math.abs(dy) / 2, width / 8, x - gap.left, gap.right - x))
  const turn = Math.sign(dy) * radius
  const step = shape === 'step'
  const start = `M ${xy(from)} H ${fmt(gap.left)}`
  const toMid = step
    ? `${start} H ${fmt(x - radius)} Q ${fmt(x)} ${fmt(from.y)} ${fmt(x)} ${fmt(from.y + turn)} V ${fmt(y)}`
    : `${start} C ${fmt(x)} ${fmt(from.y)}, ${fmt(x)} ${fmt(from.y)}, ${fmt(x)} ${fmt(y)}`
  const finish = step
    ? `V ${fmt(to.y - turn)} Q ${fmt(x)} ${fmt(to.y)} ${fmt(x + radius)} ${fmt(to.y)}`
    : `S ${fmt(x)} ${fmt(to.y)}, ${fmt(gap.right)} ${fmt(to.y)}`
  // Both shapes cross their midpoint vertically. Use it if the arrow at
  // the receiving end would disappear under a socket. For a rise shorter
  // than the arrow itself, keep the direction of the whole line instead.
  const tail = step
    ? { x: (x + radius + to.x) / 2, y: to.y, deg: 0 }
    : cubicPointAndAngle({ x, y }, { x, y: to.y }, { x, y: to.y }, { x: gap.right, y: to.y }, 0.8)
  const arrow = dy !== 0 && tail.x + 6 <= gap.labels.right
    ? tail
    : { x: dy === 0 ? centre : x, y,
        deg: Math.abs(dy) < 12 ? Math.atan2(dy, width) * 180 / Math.PI : Math.sign(dy) * 90 }
  return { pathD: `${toMid} ${finish} H ${fmt(to.x)}`, toMid, mid: { x, y }, arrow, isFeedback: false }
}

interface MeasuredLayout {
  readonly width: number
  readonly height: number
  readonly corridor: CorridorBounds
  readonly sockets: ReadonlyMap<string, MeasuredSocket>
}

// Keep the diameter below the socket spacing (34px port + --sp-2 gap,
// 42px at default density). Overlapping even-odd holes uncover the wire.
const CLEARANCE_RADIUS = 19

/** Gaps belong only to unrelated jacks between a wire and the corridor. */
export function jackClearances(
  sockets: ReadonlyMap<string, SocketMeasurement>,
  cables: readonly Pick<PatchbayCable, 'id' | 'fromJack' | 'toJack'>[],
) {
  const gaps = new Map<string, Point2D[]>()
  const radius = CLEARANCE_RADIUS
  let frontTop = -Infinity
  let frontBottom = Infinity
  for (const { shelf, point } of sockets.values()) {
    if (shelf === 'top') frontTop = Math.max(frontTop, point.y)
    else frontBottom = Math.min(frontBottom, point.y)
  }
  for (const cable of cables) {
    const from = sockets.get(cable.fromJack)
    const to = sockets.get(cable.toJack)
    if (!from || !to) continue
    const left = Math.min(from.point.x, to.point.x) - radius
    const right = Math.max(from.point.x, to.point.x) + radius
    const top = Math.min(from.point.y, to.point.y) + radius
    const bottom = Math.max(from.point.y, to.point.y) - radius
    if (frontTop < top && frontBottom > bottom) continue
    const points: Point2D[] = []
    for (const socket of sockets.values()) {
      if (socket === from || socket === to) continue
      const { x, y } = socket.point
      if (x < left || x > right || (socket.shelf === 'top' ? y < top : y > bottom)) continue
      points.push(socket.point)
    }
    if (points.length > 0) gaps.set(cable.id, points)
  }
  return gaps
}

/** Clip the painted wire and its hit area together. */
function cableClips(layout: MeasuredLayout, cables: readonly PatchbayCable[], prefix: string) {
  const clips = new Map<string, { id: string; d: string }>()
  const radius = CLEARANCE_RADIUS
  const arc = `a${radius} ${radius} 0 1 0`
  for (const [id, points] of jackClearances(layout.sockets, cables)) {
    const holes = points.map(({ x, y }) =>
      `M${fmt(x - radius)} ${fmt(y)}${arc} ${radius * 2} 0${arc} ${-radius * 2} 0Z`,
    ).join('')
    clips.set(id, {
      id: `${prefix}-clear-${clips.size}`,
      d: `M0 0H${fmt(layout.width)}V${fmt(layout.height)}H0Z${holes}`,
    })
  }
  return clips
}

const EMPTY_LAYOUT: MeasuredLayout = {
  width: 0,
  height: 0,
  corridor: { top: 200, bottom: 320 },
  sockets: new Map(),
}

function useMeasuredSockets(
  chassis: HTMLDivElement | null,
  signature: string,
  cables: readonly PatchbayCable[],
  horizontal: boolean,
) {
  const [measured, setMeasured] = useState<MeasuredLayout>(EMPTY_LAYOUT)
  const lanes = useMemo(() => cableLanes(measured.sockets, cables, horizontal ? 'y' : 'x', measured.width),
    [measured.sockets, measured.width, cables, horizontal])
  const reserved = horizontal ? null : lanes.height

  useLayoutEffect(() => {
    if (chassis === null) return undefined

    // Changing the height moves every lower jack. Read the new positions
    // in this same layout effect, before the first paint at that height.
    const corridorEl = chassis.querySelector<HTMLElement>('[data-pb-corridor]')
    if (reserved !== null) corridorEl?.style.setProperty('--pb-wire-height', `${reserved}px`)
    let rafId: number | null = null
    const measure = () => {
      rafId = null
      const origin = cableFrame(chassis)
      const cRect = corridorEl?.getBoundingClientRect()
      const sockets = new Map<string, MeasuredSocket>()
      const scroll = { top: shelfScroll(chassis, 'top'), bot: shelfScroll(chassis, 'bot') }
      let topMaxY = 0
      let botMinY = origin.height

      for (const el of chassis.querySelectorAll<HTMLElement>('[data-pb-jack]')) {
        const jack = el.dataset.pbJack
        if (!jack) continue
        const r = el.getBoundingClientRect()
        if (r.width === 0 && r.height === 0) continue
        const shelf: JackShelf = el.dataset.pbShelf === 'bot' ? 'bot' : 'top'
        const x = r.left - origin.left + r.width / 2
        const y = r.top - origin.top + r.height / 2
        sockets.set(jack, { point: { x, y }, shelf, halfWidth: r.width / 2, scroll: scroll[shelf] })
        if (shelf === 'top') topMaxY = Math.max(topMaxY, y)
        else botMinY = Math.min(botMinY, y)
      }

      const corridor: CorridorBounds = cRect && cRect.height > 0
        ? { top: cRect.top - origin.top, bottom: cRect.bottom - origin.top }
        : {
            top: topMaxY > 0 ? topMaxY + 8 : origin.height * 0.42,
            bottom: botMinY < origin.height ? botMinY - 8 : origin.height * 0.62,
          }

      setMeasured({
        width: origin.width,
        height: origin.height,
        corridor,
        sockets,
      })
    }

    const scheduleMeasure = () => {
      if (rafId === null) rafId = window.requestAnimationFrame(measure)
    }

    measure()
    const scrollables = [...chassis.querySelectorAll<HTMLElement>('[data-pb-shelf-scroll]')]
    for (const el of scrollables) el.addEventListener('scroll', scheduleMeasure, { passive: true })

    const ro = typeof ResizeObserver === 'undefined' ? null : new ResizeObserver(scheduleMeasure)
    ro?.observe(chassis)
    for (const el of scrollables) ro?.observe(el)
    window.addEventListener('resize', scheduleMeasure)
    return () => {
      if (rafId !== null) window.cancelAnimationFrame(rafId)
      ro?.disconnect()
      corridorEl?.style.removeProperty('--pb-wire-height')
      window.removeEventListener('resize', scheduleMeasure)
      for (const el of scrollables) el.removeEventListener('scroll', scheduleMeasure)
    }
  }, [chassis, signature, reserved])

  return { layout: measured, lanes: lanes.byId }
}

function cableColorTone(
  cable: PatchbayCable,
  kind: PatchbaySignalKind,
  utilById: ReadonlyMap<string, PatchbayUtility>,
): 'orange' | 'blue' | 'ochre' | 'green' {
  if (kind === 'gate') return 'green'
  if (kind === 'tool') return 'ochre'
  if (kind === 'addon') return 'blue'
  const to = parseInJack(cable.toJack)
  if (to?.port.kind === 'group_quorum') return 'blue'
  const isSwitch = (module: ParsedModuleAddr | undefined) =>
    module?.kind === 'utility' && utilById.get(module.id)?.kind === 'SWITCH'
  return isSwitch(parseOutJack(cable.fromJack)?.owner) || isSwitch(to?.target) ? 'blue' : 'orange'
}

export function PatchbayCablesSvg(props: PatchbayCablesSvgProps) {
  const { chassisEl, selectedCableId } = props
  const { layout, lanes } = useMeasuredSockets(chassisEl, props.layoutSignature, props.cables, props.horizontal !== undefined)
  // Picking a wire can collapse the run guide above the shelf. Keep its
  // caption in view while focus stays on the wire, even without scroll anchoring.
  useLayoutEffect(() => {
    const active = chassisEl?.ownerDocument.activeElement
    if (!active?.hasAttribute('data-pb-wire') || !chassisEl?.contains(active)) return
    if (selectedCableId !== null && active.getAttribute('data-pb-wire') !== selectedCableId) return
    const nearest: ScrollIntoViewOptions = { block: 'nearest', inline: 'nearest', behavior: 'instant' }
    const corridor = chassisEl.querySelector('[data-pb-corridor]')
    if (corridor) {
      corridor.scrollIntoView?.(nearest)
      return
    }
    // Connected columns can put the name in a separate button above both
    // banks. Reveal it first, then give the focused wire priority on tall racks.
    if (selectedCableId !== null) {
      const caption = chassisEl.querySelector('.pb-connected-caption [data-caption-for]')
      caption?.closest('button')?.scrollIntoView?.(nearest)
    }
    active.scrollIntoView?.(nearest)
  }, [chassisEl, selectedCableId])
  const prefix = useId().replace(/[^a-zA-Z0-9_-]/g, '')
  const gap = props.horizontal ? columnGap(layout.sockets) : null
  const clips = useMemo(() => cableClips(layout, props.horizontal ? [] : props.cables, prefix),
    [layout, props.horizontal, props.cables, prefix])
  const utilById = new Map(props.utilities.map((u) => [u.id, u]))
  const drawContext: CableDrawContext = {
    utilities: props.utilities,
    gateContext: props.gateContext,
    nowSec: props.nowSec,
    producedByJack: props.producedByJack,
  }
  const drawn = props.cables.flatMap((cable) => {
    const fromSock = layout.sockets.get(cable.fromJack)
    const toSock = layout.sockets.get(cable.toJack)
    const lane = lanes.get(cable.id)
    if (!fromSock || !toSock || !lane) return []

    const isSelected = props.selectedCableId === cable.id
    const isHovered = props.hoveredCableId === cable.id
    const isChipFocused = props.focusedCableIds?.has(cable.id) ?? false
    const geom = gap && props.horizontal
      ? acrossColumns(fromSock.point, toSock.point, gap, lane, props.horizontal)
      : computeCableGeometry(fromSock.point, toSock.point, fromSock.shelf, toSock.shelf,
          lane, layout.corridor, isSelected || isHovered || isChipFocused)
    const pulses = props.activity.byCable.get(cable.id)
    const { kind, gateState, flowState } = drawnCableState(cable, drawContext, props.activity.observedIds.has(cable.id))
    const tone = cableColorTone(cable, kind, utilById)
    const isUnsaved = props.unsavedCableIds.has(cable.id)

    return [{
      cable,
      from: fromSock.point,
      to: toSock.point,
      ...geom,
      kind,
      tone,
      gateState,
      pulses,
      isSelected,
      isHovered,
      isChipFocused,
      flowState,
      isUnsaved,
    }]
  })

  // Paint captions after the cords without reordering their keyboard targets.
  // At a collision, prefer the stop reason, then selection, then hover.
  const fitsBetweenBanks = ({ x, width }: Caption) => !gap
    || (x - width / 2 >= gap.labels.left && x + width / 2 <= gap.labels.right)
  const compact = props.previewStops.size > 1
  const stops = props.previewStops.size === 0 ? [] : drawn.flatMap(item => {
    const stop = props.previewStops.get(item.cable.id)
    if (!stop) return []
    const shelf = { mid: item.mid, width: layout.width, labels: gap?.labels }
    const tag = previewTag(stop, compact, shelf)
    const separate = !compact && !fitsBetweenBanks(tag)
    return [{ item, stop, shelf, separate, tag: separate ? previewTag(stop, true, shelf) : tag }]
  })
  const caption = (item: typeof drawn[number] | undefined) => {
    if (!item || item.flowState === 'blocked' || props.previewStops.has(item.cable.id)) return null
    const delivery = cableDelivery(item.cable)
    const text = delivery?.kind === 'port' ? delivery.label
      : delivery?.kind === 'keeper' ? wakeModeText(item.cable.wake) : '잘못된 연결'
    const width = Math.max(54, text.replace(/\s+/g, '').length * 11 + 20) + 14
    const x = clamp(item.mid.x, width / 2, layout.width - width / 2)
    const label = { id: item.cable.id, text, tone: item.tone, x, y: item.mid.y, width, angle: item.arrow.deg }
    if (fitsBetweenBanks(label) && stops.some(({ tag }) => captionsOverlap(tag, label))) return null
    return label
  }
  const selection = caption(drawn.find(item => item.isSelected))
  const over = caption(drawn.find(item => item.isHovered && !item.isSelected))
  const picked = selection && fitsBetweenBanks(selection) ? selection : null
  const hover = over && fitsBetweenBanks(over) ? over : null
  // Only a selection or a preview may add a row. Hovering must never
  // shift the wire away from the pointer. The wire retains its full title.
  const reason = stops.find(entry => entry.separate)
  // A preview stays put when the reader selects a different connection.
  // Its reason and the selected delivery must each open their own cable.
  const above = [
    ...(reason ? [{ id: reason.item.cable.id, text: previewStopLabel[reason.stop], tone: 'ochre', stop: true }] : []),
    ...(selection && !picked ? [{ ...selection, stop: false }] : []),
  ]
  const overlap = picked && hover && captionsOverlap(picked, hover)
  const hasFocus = drawn.some((item) => item.isSelected || item.isHovered || item.isChipFocused)

  // Live rubber-band ghost cord when click-to-patch is armed.
  let ghostPath: string | null = null
  let ghostEnd: Point2D | null = null
  let ghostStart: Point2D | null = null
  if (props.ghostWire !== null) {
    const startSock = layout.sockets.get(props.ghostWire.fromJack)
    const snapSock = props.ghostWire.snappedInJack
      ? layout.sockets.get(props.ghostWire.snappedInJack)
      : undefined
    const targetPt = snapSock?.point ?? props.ghostWire.pointer
    if (startSock !== undefined && targetPt !== null) {
      ghostStart = startSock.point
      ghostEnd = targetPt
      const targetShelf: JackShelf = snapSock
        ? snapSock.shelf
        : (targetPt.y >= (layout.corridor.top + layout.corridor.bottom) / 2 ? 'bot' : 'top')
      ghostPath = gap && props.horizontal
        ? acrossColumns(startSock.point, targetPt, gap, singleLane, props.horizontal).pathD
        : computeCableGeometry(startSock.point, targetPt, startSock.shelf, targetShelf, singleLane, layout.corridor, true).pathD
    }
  }

  // A hidden chassis first measures zero. Without explicit dimensions
  // an SVG can contribute its own default size to the next scrollWidth
  // and scrollHeight, keeping a narrow rack wider than its sockets.
  return html`
    <svg
      className="pb-cables-svg"
      data-testid="patchbay-cables-svg"
      width=${layout.width}
      height=${layout.height}
      viewBox=${layout.width > 0 && layout.height > 0 ? `0 0 ${fmt(layout.width)} ${fmt(layout.height)}` : undefined}
      aria-label="연결 케이블"
    >
      <defs>
        ${[...clips.values()].map(({ id, d }) => html`
          <clipPath key=${id} id=${id} clipPathUnits="userSpaceOnUse">
            <path clipRule="evenodd" d=${d} />
          </clipPath>
        `)}
      </defs>
      ${drawn.map((item) => {
        const previewStop = props.previewStops.get(item.cable.id)
        const clip = clips.get(item.cable.id)
        const captioned = item.cable.id === picked?.id || (!overlap && item.cable.id === hover?.id)
        const highlighted = item.isSelected || item.isHovered || item.isChipFocused || item.pulses !== undefined || previewStop !== undefined
        const dimmed = hasFocus && !highlighted
        const { flowState } = item
        const isClosedGate = flowState === 'blocked'
        const isLive = flowState === 'live'
        const isWarm = flowState === 'warm'
        const isStandby = flowState === 'standby'
        const isPulsing = item.pulses !== undefined
        const classes = [
          'pb-cable',
          `pb-cable--${item.tone}`,
          `pb-cable--state-${flowState}`,
          isClosedGate ? 'pb-cable--closed' : '',
          isStandby ? 'pb-cable--standby' : '',
          flowState === 'silent' ? 'pb-cable--silent' : '',
          flowState === 'undelivered' ? 'pb-cable--undelivered' : '',
          flowState === 'unknown' ? 'pb-cable--unknown' : '',
          isWarm ? 'pb-cable--warm' : '',
          isLive ? 'pb-cable--live' : '',
          item.isSelected ? 'pb-cable--selected' : '',
          item.isHovered ? 'pb-cable--hovered' : '',
          item.isChipFocused ? 'pb-cable--focused' : '',
          item.isUnsaved ? 'pb-cable--unsaved' : '',
          dimmed ? 'pb-cable--dimmed' : '',
          isPulsing ? 'pb-cable--pulsing' : '',
        ].filter(Boolean).join(' ')
        // A cord drawn 전하지 않음 says why in the place of its state's word.
        const stateLabel = (flowState === 'undelivered' ? formatUndeliveredKo(item.cable, props.nowSec) : null)
          ?? cableFlowStateLabel(flowState)
        const activityText = formatLastActivityKo(item.cable, props.nowSec)
        const humanLabel = describeCableFlow(item.cable, props.groupNameById, utilById)
        const delivery = cableDelivery(item.cable)
        const wake = delivery?.kind === 'keeper' ? wakeModeText(item.cable.wake) : null
        const silentReason = flowState === 'silent' ? silentJackReason(item.cable.fromJack) : null
        const work = props.workByCable.get(item.cable.id) ?? null
        const previewReason = previewStop === undefined ? null : previewStopLabel[previewStop]
        // The human label already includes the destination operation.
        const summary = [wake, stateLabel, previewReason, work].filter((s) => s !== null).join(', ')
        const titleParts = [humanLabel, wake, stateLabel, previewReason, silentReason, work, activityText]
          .filter((s): s is string => s !== null && s.length > 0)

        return html`
          <g
            key=${item.cable.id}
            className=${classes}
            clipPath=${clip && `url(#${clip.id})`}
            data-cable-id=${item.cable.id}
            data-testid=${`patchbay-cable-${item.cable.id}`}
            data-signal=${item.kind}
            data-flow-state=${flowState}
            data-unsaved=${item.isUnsaved ? 'true' : 'false'}
            data-pulsing=${isPulsing ? 'true' : 'false'}
            data-preview-stop=${previewStop}
            data-at-work=${work === null ? 'false' : 'true'}
            data-activity=${item.pulses?.[0]?.kind}
            data-hop=${item.pulses?.[0]?.hopIndex}
          >
            ${work !== null && html`<path className="pb-wire-work" d=${item.pathD} />`}
            <path className="pb-cable-shadow" d=${item.pathD} />
            ${(isLive || isWarm || isStandby || highlighted) && html`
              <path className="pb-cable-glow" d=${item.pathD} />
            `}
            <path className="pb-cable-core" d=${item.pathD} />
            ${!isClosedGate && flowState !== 'silent' && html`
              <path className="pb-cable-sheen" d=${item.pathD} />
            `}
            ${item.pulses?.map((pulse) => html`
              <${PatchbayWirePacket}
                key=${pulse.key}
                testId=${`pb-shelf-${pulse.kind}-${item.cable.id}`}
                pulse=${pulse}
                path=${item.pathD}
                toMid=${item.toMid}
              />
            `)}

            ${previewStop === undefined && !captioned && (isClosedGate
              ? html`
                  <g
                    className="pb-stop-mark"
                    transform=${`translate(${fmt(item.mid.x)}, ${fmt(item.mid.y)})`}
                    aria-hidden="true"
                  >
                    <circle r="6" />
                    <line x1="-2.3" y1="-2.3" x2="2.3" y2="2.3" />
                    <line x1="2.3" y1="-2.3" x2="-2.3" y2="2.3" />
                  </g>
                `
              : html`
                  <g
                    className=${`pb-dir-arrow pb-dir-arrow--${flowState}`}
                    transform=${`translate(${fmt(item.arrow.x)}, ${fmt(item.arrow.y)}) rotate(${fmt(item.arrow.deg)})`}
                    aria-hidden="true"
                  >
                    <polygon points="-4.4,-3.8 5.2,0 -4.4,3.8 -2.1,0" />
                  </g>
                `)}

            <circle className="pb-plug-ring" cx=${fmt(item.from.x)} cy=${fmt(item.from.y)} r="5.2" />
            <circle className="pb-plug-dot" cx=${fmt(item.from.x)} cy=${fmt(item.from.y)} r="3.2" />
            <circle className="pb-plug-ring" cx=${fmt(item.to.x)} cy=${fmt(item.to.y)} r="5.2" />
            <circle className="pb-plug-dot" cx=${fmt(item.to.x)} cy=${fmt(item.to.y)} r="3.2" />
            ${work !== null && html`
              <circle className="pb-wire-work-end" cx=${fmt(item.to.x)} cy=${fmt(item.to.y)} r="8.5" />
            `}

            <path
              className="pb-cable-hit"
              data-pb-wire=${item.cable.id}
              d=${item.pathD}
              role="button"
              tabIndex=${0}
              aria-label=${`${humanLabel} (${summary})`}
              aria-pressed=${item.isSelected}
              onMouseEnter=${() => props.onHoverCable(item.cable.id)}
              onMouseLeave=${() => props.onHoverCable(null)}
              onClick=${(e: MouseEvent) => {
                e.stopPropagation()
                props.onSelectCable(item.cable.id)
              }}
              onKeyDown=${(e: KeyboardEvent) => {
                if (isUnmodifiedKeyDown(e) && (e.key === 'Enter' || e.key === ' ')) {
                  e.preventDefault()
                  e.stopPropagation()
                  if (!e.repeat) props.onSelectCable(item.cable.id)
                }
              }}
            >
              <title>${titleParts.join(' · ')}</title>
            </path>
          </g>
        `
      })}

      ${ghostPath !== null && ghostStart !== null && ghostEnd !== null && props.ghostWire !== null && html`
        <g
          className=${`pb-ghost ${props.ghostWire.compatible ? 'pb-ghost--ok' : 'pb-ghost--bad'}`}
          data-testid="patchbay-ghost-wire"
        >
          <path className="pb-ghost-path" d=${ghostPath} />
          <circle className="pb-ghost-dot" cx=${fmt(ghostStart.x)} cy=${fmt(ghostStart.y)} r="3.5" />
          <circle className="pb-ghost-dot" cx=${fmt(ghostEnd.x)} cy=${fmt(ghostEnd.y)} r="4" />
        </g>
      `}
      ${[picked, overlap ? null : hover].map(tag => tag && html`
        <g key=${tag.id} className=${`pb-cable-label pb-cable--${tag.tone}`}
          data-caption-for=${tag.id} aria-hidden="true" transform=${`translate(${fmt(tag.x)}, ${fmt(tag.y)})`}>
          <rect x=${fmt(-tag.width / 2)} y="-10" width=${fmt(tag.width)} height="20" rx="4" />
          <g className="pb-dir-arrow" transform=${`translate(${fmt(10 - tag.width / 2)}, 0) rotate(${fmt(tag.angle)})`}>
            <polygon points="-4.4,-3.8 5.2,0 -4.4,3.8 -2.1,0" />
          </g>
          <text x="7" textAnchor="middle" dominantBaseline="central">${tag.text}</text>
        </g>
      `)}
      ${stops.map(({ item, stop, shelf, separate }) => html`
        <g key=${item.cable.id} data-preview-for=${item.cable.id}>
          <${PatchbayPreviewStop} path=${item.pathD} stop=${stop} compact=${compact || separate} shelf=${shelf} />
        </g>
      `)}
    </svg>
    ${above.length > 0 && html`
      <div className="pb-connected-captions">
        ${above.map(label => html`
          <button key=${label.id} type="button" className=${`pb-btn pb-connected-caption pb-cable--${label.tone}`}
            data-pb-cable-settings-opener="true"
            onClick=${(event: MouseEvent) => {
              event.stopPropagation()
              props.onInspectCable(label.id)
            }}>
            <span data-stop-for=${label.stop ? label.id : undefined}
              data-caption-for=${label.stop ? undefined : label.id}>${label.text}</span>
            <span>연결 보기 <span aria-hidden="true">→</span></span>
          </button>
        `)}
      </div>
    `}
  `
}
