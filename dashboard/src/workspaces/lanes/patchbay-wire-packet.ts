import { html } from '../../lib/html'
import type { WirePulse } from './patchbay-cable-activity'

/** Each packet starts on insertion, even in an SVG that has been open for
 * hours. The numeric curve belongs to this wire, with no shared path ID. */
export function PatchbayWirePacket(props: {
  readonly path: string
  readonly testId: string
  readonly pulse: WirePulse
}) {
  const { delayMs, durationMs, kind } = props.pulse
  return html`
    <g
      className="pb-pulse-packet"
      aria-hidden="true"
      data-testid=${props.testId}
      data-activity=${kind}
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
