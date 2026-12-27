/** Loops of wax pencil around places of a page, as somebody marks a contact sheet. */

import './design-loops.css'
import { html } from '../../lib/html'
import type { Spot } from './design-answers'

/** How far a loop stands off what it goes around. */
const OFF = 8
/** The most that a corner is rounded. */
const BEND = 24
/** How far the pencil goes on past its start. */
const PAST = 22

/** Once around a box of this size in one go. No side is quite straight, and the end lies beside the start. */
function around(width: number, height: number): string {
  const bend = Math.min(BEND, width / 2, height / 2)
  const right = width - bend, low = height - bend
  return [
    `M${bend} 4`,
    `C${width * 0.4} 1 ${width * 0.7} 1 ${right} 3`, `Q${width - 1} 4 ${width - 2} ${bend}`,
    `L${width - 4} ${low}`, `Q${width - 4} ${height - 2} ${right} ${height - 3}`,
    `C${width * 0.6} ${height} ${width * 0.3} ${height - 4} ${bend} ${height - 2}`, `Q4 ${height - 3} 3 ${low}`,
    `L1 ${bend}`, `Q1 5 ${bend} 1`, `L${Math.min(right, bend + PAST)} 0`,
  ].join('')
}

/** `name` is what there is at all of these places. */
export function DesignLoops({ name, spots, scale }: { name: string; spots: readonly Spot[]; scale: number }) {
  return spots.length > 0 && html`
    <div role="img" aria-label=${`${name} ${spots.length}군데`}>
      ${spots.map(({ x, y, width, height }, index) => {
        const box = { width: width * scale + 2 * OFF, height: height * scale + 2 * OFF }
        const line = around(box.width, box.height)
        return html`
          <svg key=${index} className="db-loop" style=${{ ...box, left: x * scale - OFF, top: y * scale - OFF }}>
            <path d=${line} pathLength=${1} /><path d=${line} pathLength=${1} />
          </svg>`
      })}
    </div>`
}
