import { html } from '../../lib/html'
import { clamp } from '../../components/common/pan-zoom'
import type { WirePulse } from './patchbay-cable-activity'
import type { Point2D } from './patchbay-cables-svg'
import type { PreviewGateStop } from './patchbay-signal-flow'

export const previewStopLabel: Record<PreviewGateStop, string> = {
  closed: '미리보기 · 조건 차단',
  dynamic: '미리보기 · 사건 확인 필요',
}

export function PatchbayPreviewStop({ path, stop, shelf }: {
  readonly path: string
  readonly stop: PreviewGateStop
  readonly shelf?: { readonly mid: Point2D; readonly width: number }
}) {
  const label = previewStopLabel[stop]
  const width = Math.min(label.length * 11 + 12, shelf?.width ?? Infinity)
  const motion = { offsetPath: `path("${path}")` }
  const transform = shelf === undefined ? undefined
    : `translate(${clamp(shelf.mid.x, width / 2, shelf.width - width / 2)}, ${shelf.mid.y})`
  return html`
    <g className="pb-preview-stop" aria-hidden="true">
      ${shelf !== undefined && html`<circle className="pb-preview-stop-pin pb-preview-stop-path" style=${motion} r="4" />`}
      <g className=${shelf === undefined ? 'pb-cable-label pb-preview-stop-path' : 'pb-cable-label'}
        transform=${transform} style=${shelf === undefined ? motion : undefined}>
        <rect x=${-width / 2} y="-10" width=${width} height="20" rx="4" />
        <text textAnchor="middle" dominantBaseline="central">${label}</text>
      </g>
    </g>
  `
}

/** Each packet starts on insertion, even in an SVG that has been open for
 * hours. The numeric curve belongs to this wire, with no shared path ID. */
export function PatchbayWirePacket(props: {
  readonly path: string
  readonly testId: string
  readonly pulse: WirePulse
}) {
  const { delayMs, durationMs, kind, stop } = props.pulse
  return html`
    <g
      className="pb-pulse-packet"
      aria-hidden="true"
      data-testid=${props.testId}
      data-activity=${kind}
      data-preview-stop=${stop}
      style=${{
        offsetPath: `path("${props.path}")`,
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
