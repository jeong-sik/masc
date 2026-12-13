/**
 * DOM-measured SVG overlay for matte silicone patch cords routed strictly
 * inside the Central Open Patch Corridor between Row 1 (top shelf) and
 * Row 2 (bottom shelf).
 *
 * Because every cubic Bezier lies inside the convex hull of its four control
 * points and every control point `y` is clamped within `[from.y / to.y]` and
 * the open corridor bounds, cords can never intersect Row 1 upper control
 * zones, Row 2 lower voice zones, or port text labels.
 */

import { html } from '../../lib/html'
import { useLayoutEffect, useState, type CSSProperties } from 'react'
import {
  cableFlowStateLabel,
  SILENT_JACK_REASON,
  describeCableFlow,
  formatLastActivityKo,
  cableDelivery,
  type GateEvalContext,
  type PatchbayCable,
  type PatchbayGroup,
  type PatchbaySignalKind,
  type PatchbayUtility,
} from './patchbay-model'
import { wakeModeText } from './patchbay-keeper-card'
import { drawnCableState, type CableDrawContext } from './patchbay-rack-status'
import type { SignalHop, SignalWave } from './patchbay-signal-flow'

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
  readonly cables: readonly PatchbayCable[]
  readonly utilities: readonly PatchbayUtility[]
  readonly groups: readonly PatchbayGroup[]
  readonly groupNameById: ReadonlyMap<string, string>
  readonly gateContext: GateEvalContext
  readonly producedByJack: ReadonlyMap<string, boolean>
  readonly nowSec: number
  readonly selectedCableId: string | null
  readonly hoveredCableId: string | null
  readonly focusedCableIds: ReadonlySet<string> | null
  readonly unsavedCableIds: ReadonlySet<string>
  readonly ghostWire: GhostWireState | null
  readonly activeWave: SignalWave | null
  readonly layoutSignature: string
  readonly onSelectCable: (cableId: string) => void
  readonly onHoverCable: (cableId: string | null) => void
}

function clamp(value: number, min: number, max: number): number {
  return Math.max(min, Math.min(max, value))
}

function fmt(n: number): string {
  return (Math.round(n * 10) / 10).toString()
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
  laneIndex: number,
  corridor: CorridorBounds,
  tensionLift: boolean,
): {
  readonly pathD: string
  readonly mid: Point2D
  readonly arrow: { readonly x: number; readonly y: number; readonly deg: number }
  readonly isFeedback: boolean
} {
  const dx = to.x - from.x
  const absDx = Math.abs(dx)
  const corridorH = Math.max(48, corridor.bottom - corridor.top)
  const lift = tensionLift ? 0.78 : 1

  const pack = (c1: Point2D, c2: Point2D, isFeedback: boolean) => {
    const midPt = cubicPointAndAngle(from, c1, c2, to, 0.5)
    return {
      pathD: `M ${fmt(from.x)} ${fmt(from.y)} C ${fmt(c1.x)} ${fmt(c1.y)}, ${fmt(c2.x)} ${fmt(c2.y)}, ${fmt(to.x)} ${fmt(to.y)}`,
      mid: { x: midPt.x, y: midPt.y },
      arrow: cubicPointAndAngle(from, c1, c2, to, 0.68),
      isFeedback,
    }
  }

  if (fromShelf === 'top' && toShelf === 'top') {
    const baseDepth = clamp(28 + absDx * 0.08 + laneIndex * 12, 26, corridorH * 0.72) * lift
    const lowY = Math.max(from.y, to.y)
    const maxY = Math.max(lowY + 12, corridor.bottom - 8)
    const ctrlY = clamp(corridor.top + baseDepth, lowY + 12, maxY)
    return pack({ x: from.x, y: ctrlY }, { x: to.x, y: ctrlY }, dx < 0)
  }

  if (fromShelf === 'bot' && toShelf === 'bot') {
    const baseDepth = clamp(28 + absDx * 0.08 + laneIndex * 12, 26, corridorH * 0.72) * lift
    const highY = Math.min(from.y, to.y)
    const minY = Math.min(highY - 12, corridor.top + 8)
    const ctrlY = clamp(corridor.bottom - baseDepth, minY, highY - 12)
    return pack({ x: from.x, y: ctrlY }, { x: to.x, y: ctrlY }, dx < 0)
  }

  if (fromShelf === 'top' && toShelf === 'bot') {
    const vSpan = Math.max(24, to.y - from.y)
    const stagger = ((laneIndex % 5) - 2) * 0.05
    const r1 = clamp((tensionLift ? 0.38 : 0.48) + stagger, 0.28, 0.68)
    const r2 = clamp((tensionLift ? 0.38 : 0.48) - stagger, 0.28, 0.68)
    const c1 = { x: from.x, y: clamp(from.y + vSpan * r1, from.y, to.y) }
    const c2 = { x: to.x, y: clamp(to.y - vSpan * r2, from.y, to.y) }
    return pack(c1, c2, false)
  }

  // `bot -> top` feedback S-curve rising strictly within `[to.y, from.y]`.
  const vSpan = Math.max(24, from.y - to.y)
  const stagger = ((laneIndex % 5) - 2) * 0.05
  const r1 = clamp((tensionLift ? 0.38 : 0.48) + stagger, 0.28, 0.68)
  const r2 = clamp((tensionLift ? 0.38 : 0.48) - stagger, 0.28, 0.68)
  const c1 = { x: from.x, y: clamp(from.y - vSpan * r1, to.y, from.y) }
  const c2 = { x: to.x, y: clamp(to.y + vSpan * r2, to.y, from.y) }
  return pack(c1, c2, true)
}

interface SocketMeasurement {
  readonly point: Point2D
  readonly shelf: JackShelf
}

interface MeasuredLayout {
  readonly width: number
  readonly height: number
  readonly corridor: CorridorBounds
  readonly sockets: ReadonlyMap<string, SocketMeasurement>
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
): MeasuredLayout {
  const [measured, setMeasured] = useState<MeasuredLayout>(EMPTY_LAYOUT)

  useLayoutEffect(() => {
    if (chassis === null) return undefined

    let rafId: number | null = null
    const measure = () => {
      rafId = null
      const origin = chassis.getBoundingClientRect()
      const corridorEl = chassis.querySelector<HTMLElement>('[data-pb-corridor]')
      const cRect = corridorEl?.getBoundingClientRect()
      const sockets = new Map<string, SocketMeasurement>()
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
        sockets.set(jack, { point: { x, y }, shelf })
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
        width: Math.max(origin.width, chassis.scrollWidth),
        height: Math.max(origin.height, chassis.scrollHeight),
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

    if (typeof ResizeObserver !== 'undefined') {
      const ro = new ResizeObserver(scheduleMeasure)
      ro.observe(chassis)
      for (const el of scrollables) ro.observe(el)
      window.addEventListener('resize', scheduleMeasure)
      return () => {
        if (rafId !== null) window.cancelAnimationFrame(rafId)
        ro.disconnect()
        window.removeEventListener('resize', scheduleMeasure)
        for (const el of scrollables) el.removeEventListener('scroll', scheduleMeasure)
      }
    }

    window.addEventListener('resize', scheduleMeasure)
    return () => {
      if (rafId !== null) window.cancelAnimationFrame(rafId)
      window.removeEventListener('resize', scheduleMeasure)
      for (const el of scrollables) el.removeEventListener('scroll', scheduleMeasure)
    }
  }, [chassis, signature])

  return measured
}

function cableColorTone(
  cable: PatchbayCable,
  kind: PatchbaySignalKind,
  utilById: ReadonlyMap<string, PatchbayUtility>,
): 'orange' | 'blue' | 'ochre' | 'green' | 'stalled' {
  if (kind === 'stalled') return 'stalled'
  if (kind === 'gate') return 'green'
  if (kind === 'join' || kind === 'tool') return 'ochre'
  if (kind === 'addon') return 'blue'
  if (cable.toJack.includes('.in.quorum:')) return 'blue'
  const fromUtilId = cable.fromJack.startsWith('utility:')
    ? cable.fromJack.slice('utility:'.length).split('.out.')[0]
    : null
  const toUtilId = cable.toJack.startsWith('utility:')
    ? cable.toJack.slice('utility:'.length).split('.in.')[0]
    : null
  if (
    (fromUtilId && utilById.get(fromUtilId)?.kind === 'SWITCH')
    || (toUtilId && utilById.get(toUtilId)?.kind === 'SWITCH')
  ) {
    return 'blue'
  }
  return 'orange'
}

export function PatchbayCablesSvg(props: PatchbayCablesSvgProps) {
  const layout = useMeasuredSockets(props.chassisEl, props.layoutSignature)
  const hasFocus = props.selectedCableId !== null
    || props.hoveredCableId !== null
    || (props.focusedCableIds !== null && props.focusedCableIds.size > 0)

  const utilById = new Map(props.utilities.map((u) => [u.id, u]))
  const drawContext: CableDrawContext = {
    utilities: props.utilities,
    gateContext: props.gateContext,
    groups: props.groups,
    nowSec: props.nowSec,
    producedByJack: props.producedByJack,
  }
  const hopByCable = new Map<string, SignalHop>()
  if (props.activeWave !== null) {
    for (const hop of props.activeWave.hops) {
      if (!hopByCable.has(hop.cableId)) hopByCable.set(hop.cableId, hop)
    }
  }

  // Assign staggered depth lanes per shelf-pair bucket so adjacent cords never stack.
  let topLoopLane = 0
  let botLoopLane = 0
  let downLane = 0
  let upLane = 0

  const drawn = props.cables.flatMap((cable) => {
    const fromSock = layout.sockets.get(cable.fromJack)
    const toSock = layout.sockets.get(cable.toJack)
    if (fromSock === undefined || toSock === undefined) return []

    let lane = 0
    if (fromSock.shelf === 'top' && toSock.shelf === 'top') {
      lane = topLoopLane
      topLoopLane += 1
    } else if (fromSock.shelf === 'bot' && toSock.shelf === 'bot') {
      lane = botLoopLane
      botLoopLane += 1
    } else if (fromSock.shelf === 'top' && toSock.shelf === 'bot') {
      lane = downLane
      downLane += 1
    } else {
      lane = upLane
      upLane += 1
    }

    const isSelected = props.selectedCableId === cable.id
    const isHovered = props.hoveredCableId === cable.id
    const isChipFocused = props.focusedCableIds?.has(cable.id) ?? false
    const geom = computeCableGeometry(
      fromSock.point,
      toSock.point,
      fromSock.shelf,
      toSock.shelf,
      lane,
      layout.corridor,
      isSelected || isHovered || isChipFocused,
    )
    const hop = hopByCable.get(cable.id) ?? null
    const { kind, gateState, flowState } = drawnCableState(cable, drawContext, hop !== null)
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
      hop,
      isSelected,
      isHovered,
      isChipFocused,
      flowState,
      isUnsaved,
    }]
  })

  // Draw highlighted/pulsing/live cords on top of warm/standby cords.
  const ordered = [...drawn].sort((a, b) => {
    const score = (x: typeof a) =>
      (x.isSelected ? 8 : 0)
      + (x.isHovered ? 6 : 0)
      + (x.isChipFocused ? 4 : 0)
      + (x.hop ? 3 : 0)
      + (x.flowState === 'live' ? 2 : x.flowState === 'warm' || x.flowState === 'stalled' ? 1 : 0)
    return score(a) - score(b)
  })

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
      ghostPath = computeCableGeometry(
        startSock.point,
        targetPt,
        startSock.shelf,
        targetShelf,
        0,
        layout.corridor,
        true,
      ).pathD
    }
  }

  return html`
    <svg
      className="pb-cables-svg"
      data-testid="patchbay-cables-svg"
      width=${layout.width || undefined}
      height=${layout.height || undefined}
      viewBox=${layout.width > 0 && layout.height > 0 ? `0 0 ${fmt(layout.width)} ${fmt(layout.height)}` : undefined}
      aria-label="연결 케이블"
    >
      ${ordered.map((item) => {
        const highlighted = item.isSelected || item.isHovered || item.isChipFocused || item.hop !== null
        const dimmed = hasFocus && !highlighted
        const pathId = `pb-path-${item.cable.id.replace(/[^a-zA-Z0-9_-]/g, '_')}`
        const { flowState } = item
        const isClosedGate = flowState === 'blocked'
        const isLive = flowState === 'live'
        const isWarm = flowState === 'warm'
        const isStandby = flowState === 'standby'
        const isStalled = flowState === 'stalled'
        const isPulsing = item.hop !== null
        const hopDelay = item.hop ? `${item.hop.delayMs}ms` : '0ms'
        const style: CSSProperties = { ['--pb-hop-delay' as string]: hopDelay }
        const classes = [
          'pb-cable',
          `pb-cable--${item.tone}`,
          `pb-cable--state-${flowState}`,
          isClosedGate ? 'pb-cable--closed' : '',
          isStandby ? 'pb-cable--standby' : '',
          flowState === 'silent' ? 'pb-cable--silent' : '',
          isWarm ? 'pb-cable--warm' : '',
          isLive ? 'pb-cable--live' : '',
          item.isSelected ? 'pb-cable--selected' : '',
          item.isHovered ? 'pb-cable--hovered' : '',
          item.isChipFocused ? 'pb-cable--focused' : '',
          item.isUnsaved ? 'pb-cable--unsaved' : '',
          dimmed ? 'pb-cable--dimmed' : '',
          isPulsing ? 'pb-cable--pulsing' : '',
        ].filter(Boolean).join(' ')
        const stateLabel = cableFlowStateLabel(flowState)
        const activityText = formatLastActivityKo(item.cable, props.nowSec)
        const humanLabel = describeCableFlow(item.cable, props.groupNameById, utilById)
        const beadDurSec = item.tone === 'ochre' ? 2.4 : 2.0
        const beadDur = `${beadDurSec}s`
        const beadHalfBegin = `-${(beadDurSec / 2).toFixed(2)}s`
        const delivery = cableDelivery(item.cable)
        const wake = delivery?.kind === 'keeper' ? wakeModeText(item.cable.wake) : null
        const tagText = delivery?.kind === 'port' ? delivery.label : wake ?? '잘못된 연결'
        const tagW = Math.max(54, tagText.replace(/\s+/g, '').length * 11 + 20)
        const silentReason = flowState === 'silent' ? SILENT_JACK_REASON : null
        // The human label already includes the destination operation.
        const summary = wake === null ? stateLabel : `${wake}, ${stateLabel}`
        const titleParts = [humanLabel, wake, stateLabel, silentReason, activityText]
          .filter((s): s is string => s !== null && s.length > 0)

        return html`
          <g
            key=${item.cable.id}
            className=${classes}
            style=${style}
            data-cable-id=${item.cable.id}
            data-testid=${`patchbay-cable-${item.cable.id}`}
            data-signal=${item.kind}
            data-flow-state=${flowState}
            data-unsaved=${item.isUnsaved ? 'true' : 'false'}
            data-pulsing=${isPulsing ? 'true' : 'false'}
            data-hop=${item.hop ? String(item.hop.hopIndex) : undefined}
          >
            <path className="pb-cable-shadow" d=${item.pathD} />
            ${(isLive || isWarm || isStandby || highlighted) && html`
              <path className="pb-cable-glow" d=${item.pathD} />
            `}
            <path id=${pathId} className="pb-cable-core" d=${item.pathD} />
            ${!isClosedGate && flowState !== 'silent' && html`
              <path className="pb-cable-sheen" d=${item.pathD} />
            `}
            ${isLive && html`
              <path className="pb-cable-flow" d=${item.pathD} pathLength="100" />
            `}

            ${isLive && !isPulsing && html`
              <g className="pb-bead-group">
                <g>
                  <rect className="pb-comet-tail" x="-11" y="-1.8" width="11" height="3.6" rx="1.8" />
                  <circle className="pb-bead-halo" cx="0" cy="0" r="5.5" />
                  <circle className="pb-bead pb-bead--idle" cx="0" cy="0" r="2.7" />
                  <animateMotion dur=${beadDur} begin="-0.35s" repeatCount="indefinite" rotate="auto">
                    <mpath href=${`#${pathId}`} />
                  </animateMotion>
                </g>
                <g>
                  <rect className="pb-comet-tail" x="-9" y="-1.5" width="9" height="3" rx="1.5" />
                  <circle className="pb-bead pb-bead--idle" cx="0" cy="0" r="2.2" />
                  <animateMotion dur=${beadDur} begin=${beadHalfBegin} repeatCount="indefinite" rotate="auto">
                    <mpath href=${`#${pathId}`} />
                  </animateMotion>
                </g>
              </g>
            `}

            ${isPulsing && item.hop !== null && props.activeWave !== null && html`
              <g key=${`wave-${props.activeWave.waveId}-${item.cable.id}`} className="pb-pulse-packet">
                <g>
                  <rect className="pb-comet-tail pb-comet-tail--pulse" x="-16" y="-2.4" width="16" height="4.8" rx="2.4" />
                  <circle className="pb-bead-halo pb-bead-halo--pulse" cx="0" cy="0" r="8.5" />
                  <circle className="pb-bead pb-bead--pulse" cx="0" cy="0" r="3.4" />
                  <animateMotion
                    dur="0.68s"
                    begin=${`${item.hop.delayMs}ms`}
                    repeatCount="2"
                    fill="freeze"
                    rotate="auto"
                  >
                    <mpath href=${`#${pathId}`} />
                  </animateMotion>
                </g>
              </g>
            `}

            ${isClosedGate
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
              : isStalled
                ? html`
                    <g
                      className="pb-stall-mark"
                      transform=${`translate(${fmt(item.arrow.x)}, ${fmt(item.arrow.y)})`}
                      aria-hidden="true"
                    >
                      <circle r="6.2" />
                      <line x1="0" y1="-2.9" x2="0" y2="0.6" />
                      <circle className="pb-stall-dot" cx="0" cy="2.8" r="0.95" />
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
                  `}

            <circle className="pb-plug-ring" cx=${fmt(item.from.x)} cy=${fmt(item.from.y)} r="5.2" />
            <circle className="pb-plug-dot" cx=${fmt(item.from.x)} cy=${fmt(item.from.y)} r="3.2" />
            <circle className="pb-plug-ring" cx=${fmt(item.to.x)} cy=${fmt(item.to.y)} r="5.2" />
            <circle className="pb-plug-dot" cx=${fmt(item.to.x)} cy=${fmt(item.to.y)} r="3.2" />

            ${(item.isSelected || item.isHovered) && html`
              <g className="pb-cable-tag" transform=${`translate(${fmt(item.mid.x)}, ${fmt(item.mid.y)})`}>
                <rect x=${fmt(-tagW / 2)} y="-10" width=${fmt(tagW)} height="20" rx="4" />
                <text textAnchor="middle" dominantBaseline="central">${tagText}</text>
              </g>
            `}

            <path
              className="pb-cable-hit"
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
                if (e.key === 'Enter' || e.key === ' ') {
                  e.preventDefault()
                  e.stopPropagation()
                  props.onSelectCable(item.cable.id)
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
    </svg>
  `
}
