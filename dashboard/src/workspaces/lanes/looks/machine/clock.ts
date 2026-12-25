/** The round clock on the desk: the hand shows the hour of the day, the pins how much was delivered in each half hour. */

import { el, put } from '../kit/elements'
import { amount, sumOf } from '../kit/words'
import { DAY_SLOTS, HALF_HOUR_SEC, type LanesScene } from '../scene'
import { dayOfAll } from './display'
import type { Plan } from './plan'
import { drawn } from './type'

const FACE = `<svg viewBox="-100 -100 200 200"><defs>
<radialGradient id="rim" cx=".34" cy=".26" r=".9"><stop offset="0" stop-color="#FDFAF4"/><stop offset=".55" stop-color="#EAE4D7"/><stop offset="1" stop-color="#CFC6B4"/></radialGradient>
<radialGradient id="black" cx=".4" cy=".3" r=".8"><stop offset="0" stop-color="#3B342C"/><stop offset="1" stop-color="#1B1713"/></radialGradient></defs>
<circle r="97" fill="url(#rim)"/><circle r="90" fill="#A99F8B"/><circle r="89" cy="1" fill="#CFC6B4"/><g class="pins"></g>
<circle r="62" fill="url(#black)"/><circle r="61.500" fill="none" stroke="#fff" stroke-opacity=".18"/>
${Array.from({ length: 24 }, (_, h) => { const a = h * 15 * Math.PI / 180, s = Math.sin(a), c = -Math.cos(a); return h % 6 === 0 ? `<text x="${s * 51}" y="${c * 51 + 5}">${h}</text>` : `<path d="M${s * 57} ${c * 57}L${s * 53} ${c * 53}" stroke="#F4EEE2" stroke-opacity=".55" stroke-width="1.400"/>` }).join('')}
<g class="hand"><path d="M-9 -45 0 -58 9 -45Z" fill="#FF5B0A"/><circle r="47" fill="none"/></g></svg>`

/** Degrees of a moment on a dial of 24 hours, in the time of the person who looks at it. */
function angleOf(unix: number): number {
  const at = new Date(unix * 1000)
  return (at.getHours() * 60 + at.getMinutes()) / 4
}

export interface Clock { readonly place: (scene: LanesScene, plan: Plan, unix: number) => void; readonly tick: (unix: number) => void }

export function clockIn(layer: HTMLElement): Clock {
  const clock = el('div', 'clock'), face = drawn(FACE), pins = face.querySelector('.pins'), hand = face.querySelector('.hand')
  const count = el('b', ''), words = el('span', '', '예약')
  clock.append(el('div', 'middle', words, count))
  clock.prepend(face)
  layer.append(clock)
  let shown = ''
  const tick = (unix: number) => { hand?.setAttribute('transform', `rotate(${angleOf(unix)})`) }
  return {
    place(scene, { clock: at }, unix) {
      clock.hidden = at === null
      if (at === null) return
      clock.style.cssText = `left:${at.x - at.size / 2}px;top:${at.y - at.size / 2}px;width:${at.size}px;height:${at.size}px;font-size:${at.size / 100}px`
      const sum = sumOf(scene.keepers.map((k) => k.scheduled))
      put(count, sum === null ? '모름' : `${amount(sum.n)}${sum.least ? '+' : ''}`)
      const day = dayOfAll(scene), most = Math.max(1, ...day.map((n) => n ?? 0)), said = JSON.stringify([day, scene.dayStartsAt])
      if (said !== shown && pins !== null) {
        shown = said
        pins.replaceChildren(...day.flatMap((n, i) => {
          if (n === null) return []
          const long = 6 + 17 * n / most, last = i === DAY_SLOTS - 1
          return drawn(`<svg><rect class="${n === 0 ? 'none' : last ? 'now' : 'pin'}" x="-3.900" y="${-65 - long}" width="7.800" height="${long + 3}" rx="2" transform="rotate(${angleOf(scene.dayStartsAt + (i + 0.5) * HALF_HOUR_SEC)})"/></svg>`).firstElementChild ?? ''
        }))
      }
      tick(unix)
    },
    tick,
  }
}
