// What stands in the fields of a form: what is typed or chosen there, or the
// hint in its place. A browser draws that in a part of the page that no script
// can ask where its letters lie, so only their colour and size are read. Runs
// inside the page.
import type { Inside } from './inside.ts'
import { setting } from './setting.ts'
import type { Writing } from './words.ts'

type Field = HTMLInputElement | HTMLTextAreaElement | HTMLSelectElement

export function readTyped(tools: Inside): Writing[] {
  const { paint, hex, style, shown, hidden, isDrawn, isIdle, onPage, areaOf, both, extent, screen, viewOf, isBehind, placeOf } = tools, { sizeOf, through } = setting(tools)
  const WORDLESS = 'input:is([type="checkbox"], [type="radio"], [type="range"], [type="color"], [type="file"], [type="image"], [type="hidden"])'
  const LONGEST = 48
  const typedIn = (e: Field): string => {
    if (e instanceof HTMLSelectElement) return (e.selectedOptions[0] ?? e.options[0])?.label ?? ''
    if (e.type === 'password') return e.value.replace(/./gu, '\u2022')
    // Into an empty one of these a browser writes how it is filled in.
    return e.value || (/^(date|datetime-local|month|time|week)$/.test(e.type) ? e.type : '')
  }
  return [...document.body.querySelectorAll<Field>(`:is(input, textarea, select):not(${WORDLESS})`)].flatMap((e): Writing[] => {
    if (!shown(e) || hidden(e)) return []
    const typed = typedIn(e), text = (typed || (e instanceof HTMLSelectElement ? '' : e.placeholder)).replace(/\s+/g, ' ').trim()
    if (!text) return []
    const own = style(e), s = typed ? own : getComputedStyle(e, '::placeholder'), at = placeOf(e)
    const [r, g, b, a] = paint(s.webkitTextFillColor || s.color), ink = [r, g, b, typed ? a : a * Number(s.opacity)] as const
    const edge = (side: 'Top' | 'Right' | 'Bottom' | 'Left') => parseFloat(own[`border${side}Width`]) + parseFloat(own[`padding${side}`])
    const whole = onPage(e.getBoundingClientRect()), box = { left: whole.left + edge('Left'), top: whole.top + edge('Top'), right: whole.right - edge('Right'), bottom: whole.bottom - edge('Bottom') }
    const seen = both(both(box, viewOf(e).open), screen)
    return [{
      at, by: at, chars: text.length, text: text.slice(0, LONGEST), size: sizeOf(e, s), weight: Number(s.fontWeight),
      ink: areaOf(box), view: areaOf(seen), within: extent(seen) / Math.max(1, extent(box)), points: [], mixed: [], blanks: [], area: 0, crossed: false,
      colour: hex(ink), tints: [through(e, ink)], cast: s.textShadow !== 'none', drawn: isDrawn(e), idle: isIdle(e), behind: isBehind(e, box), rolls: false,
    }]
  })
}
