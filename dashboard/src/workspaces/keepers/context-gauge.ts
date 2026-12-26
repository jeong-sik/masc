import { html } from '../../lib/html'
import { contextSeverityTone } from '../../api/keeper-diagnostics'

const RADIUS = 8.5
const CIRCUMFERENCE = 2 * Math.PI * RADIUS

/** How full a context is, as a ring. `null` is a context that was not read. The number stands beside it. */
export function ContextGauge({ pct }: { readonly pct: number | null }) {
  return html`
    <svg className="kp-ring-svg" viewBox="0 0 22 22" aria-hidden="true">
      <circle className="kp-ring-track" cx="11" cy="11" r=${RADIUS} />
      <circle
        className="kp-ring-fill"
        data-tone=${contextSeverityTone(pct)}
        cx="11"
        cy="11"
        r=${RADIUS}
        strokeDasharray=${CIRCUMFERENCE.toFixed(2)}
        strokeDashoffset=${(pct !== null ? CIRCUMFERENCE * (1 - pct / 100) : CIRCUMFERENCE).toFixed(2)}
      />
    </svg>
  `
}
