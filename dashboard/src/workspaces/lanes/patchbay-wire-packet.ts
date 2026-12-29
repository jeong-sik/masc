import { html } from '../../lib/html'
import { clamp } from '../../components/common/pan-zoom'
import type { WirePulse } from './patchbay-cable-activity'
import type { Point2D } from './patchbay-cables-svg'
import type { PreviewGateStop } from './patchbay-signal-flow'

export const previewStopLabel: Record<PreviewGateStop, string> = {
  closed: '미리보기 · 조건 차단',
  dynamic: '미리보기 · 사건 확인 필요',
}

export const previewStopMark: Record<PreviewGateStop, string> = { closed: '×', dynamic: '?' }

interface ShelfStop {
  readonly mid: Point2D
  readonly width: number
  readonly labels?: { readonly left: number; readonly right: number }
}

export function previewTag(stop: PreviewGateStop, compact: boolean, shelf?: ShelfStop) {
  const label = compact ? previewStopMark[stop] : previewStopLabel[stop]
  // The pin remains on the exact point where the packet stopped. A compact
  // mark can sit a few pixels to either side to clear a neighbouring jack.
  const slot = compact ? shelf?.labels : undefined
  const left = slot?.left ?? 0
  const right = slot?.right ?? shelf?.width ?? Infinity
  const width = Math.min(compact ? 20 : label.length * 11 + 12, Math.max(0, right - left))
  const x = shelf ? clamp(shelf.mid.x, left + width / 2, right - width / 2) : 0
  return { x, y: shelf?.mid.y ?? 0, width, label }
}

export function PatchbayPreviewStop({ path, stop, shelf, compact }: {
  readonly path: string
  readonly stop: PreviewGateStop
  readonly shelf?: ShelfStop
  readonly compact: boolean
}) {
  const { label, width, x, y } = previewTag(stop, compact, shelf)
  const motion = { offsetPath: `path("${path}")` }
  const transform = shelf === undefined ? undefined : `translate(${x}, ${y})`
  return html`
    <g className="pb-preview-stop" aria-hidden="true">
      ${shelf !== undefined && html`<circle className="pb-preview-stop-pin"
        cx=${shelf.mid.x} cy=${shelf.mid.y} r="4" />`}
      <g className=${shelf === undefined ? 'pb-cable-label pb-preview-stop-path' : 'pb-cable-label'}
        transform=${transform} style=${shelf === undefined ? motion : undefined}>
        <rect x=${-width / 2} y="-10" width=${width} height="20" rx=${compact ? 10 : 4} />
        <text textAnchor="middle" dominantBaseline="central">${label}</text>
      </g>
    </g>
  `
}

/** Each packet starts on insertion, even in an SVG that has been open for
 * hours. The numeric curve belongs to this wire, with no shared path ID. */
export function PatchbayWirePacket(props: {
  readonly path: string
  readonly toMid?: string
  readonly testId: string
  readonly pulse: WirePulse
}) {
  const { delayMs, durationMs, kind, stop } = props.pulse
  const stopPath = stop === undefined ? undefined : props.toMid
  return html`
    <g
      className="pb-pulse-packet"
      aria-hidden="true"
      data-testid=${props.testId}
      data-activity=${kind}
      data-preview-stop=${stop}
      style=${{
        offsetPath: `path("${stopPath ?? props.path}")`,
        '--pb-packet-end': stopPath === undefined ? undefined : '100%',
        animationDelay: `${delayMs}ms`,
        animationDuration: `${durationMs}ms`,
      }}
    >
      <rect className="pb-comet-tail" x="-16" y="-2.4" width="16" height="4.8" rx="2.4" />
      <circle className="pb-bead-halo" cx="0" cy="0" r="8.5" />
      <circle className="pb-bead" cx="0" cy="0" r="3.4" />
    </g>
  `
}
