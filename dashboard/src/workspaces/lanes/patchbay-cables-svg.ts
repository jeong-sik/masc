/**
 * DOM-measured SVG overlay for Eurorack catenary Bezier patch cables.
 *
 * Measures exact centers of `[data-pb-jack]` sockets relative to the chassis
 * container (matching `addon-rack-view.ts` measurement discipline via
 * `useLayoutEffect` + `ResizeObserver`), routes forward cables gracefully
 * through column gutters and feedback loops along clean return arcs, and
 * animates electric signal flow respecting `prefers-reduced-motion`.
 */

import { html } from '../../lib/html'
import { useLayoutEffect, useState, type CSSProperties } from 'react'
import {
  classifyCableSignal,
  evaluateGateState,
  shortJackLabel,
  type GateEvalContext,
  type PatchbayCable,
  type PatchbayGateState,
  type PatchbaySignalKind,
  type PatchbayUtility,
} from './patchbay-model'
import type { SignalHop, SignalWave } from './patchbay-signal-flow'

export interface Point2D {
  readonly x: number
  readonly y: number
}

export interface DrawnPatchCable {
  readonly cable: PatchbayCable
  readonly from: Point2D
  readonly to: Point2D
  readonly pathD: string
  readonly mid: Point2D
  readonly kind: PatchbaySignalKind
  readonly gateState: PatchbayGateState
  readonly isFeedback: boolean
  readonly isActive: boolean
  readonly laneOffset: number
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
  readonly gateContext: GateEvalContext
  readonly selectedCableId: string | null
  readonly hoveredCableId: string | null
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

/**
 * Pure catenary-inspired cubic Bezier path builder.
 *
 * - Forward left-to-right cables hang with realistic gravity sag proportional
 *   to span, pulling taut when hovered or selected (`tensionLift`).
 * - Same-column vertical jumps and right-to-left feedback loops sweep out into
 *   the right/lower return gutter so cords never cut across module labels.
 */
export function computeCableGeometry(
  from: Point2D,
  to: Point2D,
  laneIndex: number,
  chassisRight: number,
  tensionLift: boolean,
  toCardTop?: number,
): { readonly pathD: string; readonly mid: Point2D; readonly isFeedback: boolean } {
  const dx = to.x - from.x
  const dy = to.y - from.y
  const span = Math.hypot(dx, dy)
  const liftFactor = tensionLift ? 0.58 : 1
  const fan = (laneIndex - 0.5) * 12

  // Same-column or right-to-left feedback loop (Col 2 util->util or Col 3 group->group).
  if (dx < 24) {
    const isSameColLoop =
      Math.abs(dy) > 10
      && (toCardTop !== undefined || from.x > chassisRight * 0.52)
      && (chassisRight <= 0 || Math.abs(dx) < chassisRight * 0.42)
    if (isSameColLoop) {
      // Route smoothly out into the column's right return gutter, drop to the open horizontal
      // gap directly above the destination module, glide across, and plug into `to`.
      const maxX = chassisRight > 0 ? Math.max(from.x + 8, chassisRight - 8) : from.x + 28
      const channelX = Math.max(from.x + 8, Math.min(maxX, from.x + 20 + laneIndex * 8))
      const gapY = toCardTop !== undefined
        ? toCardTop - 6 - (laneIndex % 4) * 4
        : (from.y + to.y) / 2
      const leftEntryX = Math.max(8, to.x - 18 - laneIndex * 7)
      const r1 = Math.max(0, Math.min(10, Math.abs(gapY - from.y) / 2, Math.abs(channelX - from.x) / 2))
      const r2 = Math.max(0, Math.min(10, Math.abs(to.y - gapY) / 2, Math.abs(to.x - leftEntryX) / 2))
      const goingDown = gapY >= from.y
      const vDir = goingDown ? 1 : -1
      const intoDown = to.y >= gapY
      const eDir = intoDown ? 1 : -1
      const pathD = [
        `M ${fmt(from.x)} ${fmt(from.y)}`,
        `L ${fmt(channelX - r1)} ${fmt(from.y)}`,
        `Q ${fmt(channelX)} ${fmt(from.y)}, ${fmt(channelX)} ${fmt(from.y + vDir * r1)}`,
        `L ${fmt(channelX)} ${fmt(gapY - vDir * r1)}`,
        `Q ${fmt(channelX)} ${fmt(gapY)}, ${fmt(channelX - r1)} ${fmt(gapY)}`,
        `L ${fmt(leftEntryX + r2)} ${fmt(gapY)}`,
        `Q ${fmt(leftEntryX)} ${fmt(gapY)}, ${fmt(leftEntryX)} ${fmt(gapY + eDir * r2)}`,
        `L ${fmt(leftEntryX)} ${fmt(to.y - eDir * r2)}`,
        `Q ${fmt(leftEntryX)} ${fmt(to.y)}, ${fmt(leftEntryX + r2)} ${fmt(to.y)}`,
        `L ${fmt(to.x)} ${fmt(to.y)}`,
      ].join(' ')
      const mid = { x: (channelX + leftEntryX) / 2, y: gapY }
      return { pathD, mid, isFeedback: true }
    }
    const drop = clamp(44 + Math.abs(dx) * 0.14 + laneIndex * 14, 44, 128) * liftFactor
    const outKick = clamp(28 + laneIndex * 8, 26, 60)
    const c1x = from.x + outKick
    const c1y = Math.max(from.y, to.y) + drop
    const c2x = to.x - outKick
    const c2y = Math.max(from.y, to.y) + drop
    const pathD = `M ${fmt(from.x)} ${fmt(from.y)} C ${fmt(c1x)} ${fmt(c1y)}, ${fmt(c2x)} ${fmt(c2y)}, ${fmt(to.x)} ${fmt(to.y)}`
    const mid = cubicMidpoint(from, { x: c1x, y: c1y }, { x: c2x, y: c2y }, to)
    return { pathD, mid, isFeedback: true }
  }

  // Forward left-to-right catenary curve with proportional gravity sag.
  const baseSag = clamp(span * 0.13 + 12, 16, 78) * liftFactor
  const sag = baseSag + fan * 0.5
  const handleX = clamp(dx * 0.42, 28, 165)
  const c1x = from.x + handleX
  const c1y = from.y + sag + dy * 0.08
  const c2x = to.x - handleX
  const c2y = to.y + sag - dy * 0.08
  const pathD = `M ${fmt(from.x)} ${fmt(from.y)} C ${fmt(c1x)} ${fmt(c1y)}, ${fmt(c2x)} ${fmt(c2y)}, ${fmt(to.x)} ${fmt(to.y)}`
  const mid = cubicMidpoint(from, { x: c1x, y: c1y }, { x: c2x, y: c2y }, to)
  return { pathD, mid, isFeedback: false }
}

function cubicMidpoint(p0: Point2D, p1: Point2D, p2: Point2D, p3: Point2D): Point2D {
  return {
    x: 0.125 * p0.x + 0.375 * p1.x + 0.375 * p2.x + 0.125 * p3.x,
    y: 0.125 * p0.y + 0.375 * p1.y + 0.375 * p2.y + 0.125 * p3.y,
  }
}

interface SocketMeasurement {
  readonly point: Point2D
  readonly cardTop: number | undefined
}

interface MeasuredSockets {
  readonly width: number
  readonly height: number
  readonly sockets: ReadonlyMap<string, SocketMeasurement>
}

const EMPTY_SOCKETS: MeasuredSockets = { width: 0, height: 0, sockets: new Map() }

function useMeasuredSockets(
  chassis: HTMLDivElement | null,
  signature: string,
): MeasuredSockets {
  const [measured, setMeasured] = useState<MeasuredSockets>(EMPTY_SOCKETS)

  useLayoutEffect(() => {
    if (chassis === null) return undefined

    const measure = () => {
      const origin = chassis.getBoundingClientRect()
      const sockets = new Map<string, SocketMeasurement>()
      for (const el of chassis.querySelectorAll<HTMLElement>('[data-pb-jack]')) {
        const jack = el.dataset.pbJack
        if (!jack) continue
        const r = el.getBoundingClientRect()
        if (r.width === 0 && r.height === 0) continue
        const modEl = el.closest<HTMLElement>('.pb-mod')
        const cardTop = modEl ? modEl.getBoundingClientRect().top - origin.top : undefined
        sockets.set(jack, {
          point: {
            x: r.left + r.width / 2 - origin.left,
            y: r.top + r.height / 2 - origin.top,
          },
          cardTop,
        })
      }
      setMeasured({
        width: origin.width,
        height: origin.height,
        sockets,
      })
    }

    measure()
    const rafId = typeof requestAnimationFrame === 'function' ? requestAnimationFrame(measure) : 0
    const ro = typeof ResizeObserver !== 'undefined' ? new ResizeObserver(measure) : null
    ro?.observe(chassis)
    window.addEventListener('resize', measure)
    return () => {
      if (rafId !== 0 && typeof cancelAnimationFrame === 'function') cancelAnimationFrame(rafId)
      ro?.disconnect()
      window.removeEventListener('resize', measure)
    }
  }, [chassis, signature])

  return measured
}

function wakeBadge(mode: PatchbayCable['wake']): string {
  switch (mode) {
    case 'NOW':
      return 'NOW'
    case 'AT_TICK':
      return 'TICK'
    case 'CARRY':
      return 'CARRY'
  }
}

function resolveCableGateState(
  cable: PatchbayCable,
  utilities: readonly PatchbayUtility[],
  ctx: GateEvalContext,
): PatchbayGateState {
  if (cable.gate !== null && cable.gate.trim().length > 0) {
    return evaluateGateState(cable.gate, ctx)
  }
  const fromUtil = cable.fromJack.startsWith('utility:')
    ? cable.fromJack.slice('utility:'.length, cable.fromJack.indexOf('.out.'))
    : null
  const toUtil = cable.toJack.startsWith('utility:')
    ? cable.toJack.slice('utility:'.length, cable.toJack.indexOf('.in.'))
    : null
  const gateUtil = utilities.find(
    (u) => u.kind === 'GATE' && (u.id === fromUtil || u.id === toUtil),
  )
  return gateUtil ? evaluateGateState(gateUtil.gate, ctx) : 'open'
}

export function PatchbayCablesSvg(props: PatchbayCablesSvgProps) {
  const { chassisEl, cables, utilities, gateContext, selectedCableId, hoveredCableId, ghostWire, activeWave } = props
  const cableSig = cables.map((c) => `${c.id}:${c.fromJack}>${c.toJack}:${c.gate ?? ''}:${c.lastDigest ?? ''}`).join('|')
  const measured = useMeasuredSockets(chassisEl, `${props.layoutSignature}::${cableSig}`)

  const hopByCableId = new Map<string, SignalHop>()
  if (activeWave !== null) {
    for (const hop of activeWave.hops) {
      hopByCableId.set(hop.cableId, hop)
    }
  }

  // Spread cables sharing the same source jack (and same-column feedback channels targeting the same card).
  const fanCounter = new Map<string, number>()
  const feedbackGapCounter = new Map<string, number>()
  const drawn: DrawnPatchCable[] = []
  for (const cable of cables) {
    const fromRec = measured.sockets.get(cable.fromJack)
    const toRec = measured.sockets.get(cable.toJack)
    if (fromRec === undefined || toRec === undefined) continue
    const from = fromRec.point
    const to = toRec.point
    const isLoop = to.x - from.x < 24 && toRec.cardTop !== undefined
    let laneOffset: number
    if (isLoop) {
      const bucket = `${Math.round(to.x / 120)}:${Math.round(toRec.cardTop! / 8)}`
      laneOffset = feedbackGapCounter.get(bucket) ?? 0
      feedbackGapCounter.set(bucket, laneOffset + 1)
    } else {
      laneOffset = fanCounter.get(cable.fromJack) ?? 0
      fanCounter.set(cable.fromJack, laneOffset + 1)
    }
    const isFocused = selectedCableId === cable.id || hoveredCableId === cable.id
    const { pathD, mid, isFeedback } = computeCableGeometry(
      from,
      to,
      laneOffset,
      measured.width,
      isFocused,
      toRec.cardTop,
    )
    const kind = classifyCableSignal(cable, utilities)
    const gateState = resolveCableGateState(cable, utilities, gateContext)
    drawn.push({
      cable,
      from,
      to,
      pathD,
      mid,
      kind,
      gateState,
      isFeedback,
      isActive: cable.lastDigest !== null && cable.lastDigest.length > 0,
      laneOffset,
    })
  }

  // Order focused/pulsing cables last so they render crisply on top.
  const ordered = [...drawn].sort((a, b) => {
    const score = (item: DrawnPatchCable) => {
      if (item.cable.id === selectedCableId) return 4
      if (item.cable.id === hoveredCableId) return 3
      if (hopByCableId.has(item.cable.id)) return 2
      if (item.kind === 'stalled') return 1
      return 0
    }
    return score(a) - score(b)
  })

  const hasFocus = selectedCableId !== null || hoveredCableId !== null
  const waveKey = activeWave?.waveId ?? 0

  let ghostPath: { readonly d: string; readonly from: Point2D; readonly to: Point2D; readonly snapped: boolean; readonly compatible: boolean } | null = null
  if (ghostWire !== null) {
    const from = measured.sockets.get(ghostWire.fromJack)?.point
    const to = ghostWire.snappedInJack !== null
      ? (measured.sockets.get(ghostWire.snappedInJack)?.point ?? ghostWire.pointer)
      : ghostWire.pointer
    if (from !== undefined && to !== null) {
      const geom = computeCableGeometry(from, to, 0, measured.width, true)
      ghostPath = {
        d: geom.pathD,
        from,
        to,
        snapped: ghostWire.snappedInJack !== null,
        compatible: ghostWire.compatible,
      }
    }
  }

  return html`
    <svg
      className="pb-cables-svg"
      data-testid="patchbay-cables-svg"
      width=${measured.width > 0 ? measured.width : undefined}
      height=${measured.height > 0 ? measured.height : undefined}
      aria-label="Patch cables"
    >
      <defs>
        <filter id="pb-glow-soft" x="-25%" y="-25%" width="150%" height="150%">
          <feGaussianBlur stdDeviation="2.8" result="blur" />
          <feMerge>
            <feMergeNode in="blur" />
            <feMergeNode in="SourceGraphic" />
          </feMerge>
        </filter>
        <filter id="pb-glow-hot" x="-60%" y="-60%" width="220%" height="220%">
          <feGaussianBlur stdDeviation="4.2" result="blur" />
          <feMerge>
            <feMergeNode in="blur" />
            <feMergeNode in="SourceGraphic" />
          </feMerge>
        </filter>
      </defs>

      ${ordered.map((item) => {
        const { cable, from, to, pathD, mid, kind, gateState, isFeedback, isActive } = item
        const selected = selectedCableId === cable.id
        const hovered = hoveredCableId === cable.id
        const hop = hopByCableId.get(cable.id)
        const pulsing = hop !== undefined
        const dimmed = hasFocus && !selected && !hovered && !pulsing
        const isClosedGate = kind === 'gate' && gateState === 'closed'
        const beadStyle: CSSProperties = pulsing
          ? {
              offsetPath: `path("${pathD}")`,
              animationDelay: `${hop.delayMs}ms`,
              animationDuration: `${hop.durationMs}ms`,
            }
          : {
              offsetPath: `path("${pathD}")`,
              animationDelay: `${(item.laneOffset % 4) * 350}ms`,
            }
        const surgeStyle: CSSProperties | undefined = pulsing
          ? {
              animationDelay: `${hop.delayMs}ms`,
              animationDuration: `${hop.durationMs}ms`,
            }
          : undefined
        const gClass = [
          'pb-cable',
          `pb-cable--${kind}`,
          selected ? 'pb-cable--selected' : '',
          hovered ? 'pb-cable--hovered' : '',
          dimmed ? 'pb-cable--dimmed' : '',
          isActive && !isClosedGate ? 'pb-cable--live' : '',
          isClosedGate ? 'pb-cable--closed' : '',
          isFeedback ? 'pb-cable--feedback' : '',
          pulsing ? 'pb-cable--pulsing' : '',
          hop?.blockedByGate ? 'pb-cable--blocked' : '',
        ].filter(Boolean).join(' ')

        return html`
          <g
            key=${`${cable.id}-${pulsing ? waveKey : 'idle'}`}
            className=${gClass}
            data-testid=${`patchbay-cable-${cable.id}`}
            data-cable-id=${cable.id}
            data-signal=${kind}
            data-gate-state=${gateState}
            data-selected=${selected ? 'true' : 'false'}
            data-pulsing=${pulsing ? 'true' : 'false'}
            data-hop=${hop !== undefined ? String(hop.hopIndex) : undefined}
          >
            <title>${`${cable.fromJack} → ${cable.toJack} [${wakeBadge(cable.wake)}]${cable.whenFilter !== 'any' ? ` when:${cable.whenFilter}` : ''}${cable.lastDigest ? ` rev:${cable.lastDigest}` : ''}`}</title>
            <path className="pb-cable-shadow" d=${pathD} />
            <path
              className="pb-cable-aura"
              d=${pathD}
              filter=${selected || pulsing || (kind === 'gate' && gateState === 'open') || kind === 'stalled' ? 'url(#pb-glow-soft)' : undefined}
            />
            <path className="pb-cable-jacket" d=${pathD} />
            <path className="pb-cable-carrier" d=${pathD} pathLength="100" />

            ${isActive && !isClosedGate && !pulsing && html`
              <circle
                className="pb-ambient-bead"
                r=${kind === 'stalled' ? '3.4' : '2.7'}
                style=${beadStyle}
                filter="url(#pb-glow-soft)"
              />
            `}

            ${pulsing && html`
              <path
                className="pb-cable-surge"
                d=${pathD}
                pathLength="100"
                style=${surgeStyle}
                filter="url(#pb-glow-hot)"
              />
              <circle
                className="pb-pulse-halo"
                r="8"
                style=${beadStyle}
              />
              <circle
                className="pb-pulse-bead"
                r="4.2"
                style=${beadStyle}
                filter="url(#pb-glow-hot)"
              />
            `}

            <g className="pb-plug" transform=${`translate(${fmt(from.x)}, ${fmt(from.y)})`}>
              <circle className="pb-plug-collar" r="5.6" />
              <circle className="pb-plug-ring" r="3.4" />
              <circle className="pb-plug-core" r="1.7" />
            </g>
            <g className="pb-plug" transform=${`translate(${fmt(to.x)}, ${fmt(to.y)})`}>
              <circle className="pb-plug-collar" r="5.6" />
              <circle className="pb-plug-ring" r="3.4" />
              <circle className="pb-plug-core" r="1.7" />
            </g>

            ${(selected || hovered) && html`
              <g className="pb-cable-tag" transform=${`translate(${fmt(mid.x)}, ${fmt(mid.y)})`}>
                <rect x="-26" y="-9" width="52" height="18" rx="9" />
                <text textAnchor="middle" dominantBaseline="central">${wakeBadge(cable.wake)}</text>
              </g>
            `}

            <path
              className="pb-cable-hit"
              d=${pathD}
              role="button"
              tabIndex="0"
              aria-label=${`Cable ${shortJackLabel(cable.fromJack)} to ${shortJackLabel(cable.toJack)}`}
              onMouseEnter=${() => props.onHoverCable(cable.id)}
              onMouseLeave=${() => props.onHoverCable(null)}
              onClick=${(event: MouseEvent) => {
                event.stopPropagation()
                props.onSelectCable(cable.id)
              }}
              onKeyDown=${(event: KeyboardEvent) => {
                if (event.key === 'Enter' || event.key === ' ') {
                  event.preventDefault()
                  props.onSelectCable(cable.id)
                }
              }}
            />
          </g>
        `
      })}

      ${ghostPath !== null && html`
        <g
          className="pb-ghost-cable"
          data-testid="patchbay-ghost-cable"
          data-snapped=${ghostPath.snapped ? 'true' : 'false'}
          data-compatible=${ghostPath.compatible ? 'true' : 'false'}
        >
          <path className="pb-ghost-aura" d=${ghostPath.d} />
          <path className="pb-ghost-line" d=${ghostPath.d} pathLength="100" />
          <circle className="pb-ghost-plug" cx=${fmt(ghostPath.from.x)} cy=${fmt(ghostPath.from.y)} r="5.5" />
          <circle className="pb-ghost-plug" cx=${fmt(ghostPath.to.x)} cy=${fmt(ghostPath.to.y)} r=${ghostPath.snapped ? '6.5' : '4'} />
        </g>
      `}
    </svg>
  `
}
