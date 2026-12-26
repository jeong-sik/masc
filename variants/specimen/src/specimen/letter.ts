// A page of words, as somebody marks a letter that matters: the marker over
// each reason is the colour that it is the reason for. Beside it lies the same
// letter by night, on a telephone.
import { colophon } from './colophon.ts'
import { drawingsOf } from './drawings.ts'
import { type Facts, type Paint, type Reason, saidOn } from './facts.ts'
import { headOf } from './head.ts'
import { type Block, distance, edgeOf, esc, nameHtml, paintedIn, WIDE, written, writtenIn } from './kit.ts'
import type { Asked } from './set.ts'
import { oneSheet } from './sheet.ts'
import { isSmall } from './tracks.ts'
import { byNight, styleFor } from './voice.ts'
import { NONE, PHONE, roomsOf, screensOf } from './words.ts'

export function letter(facts: Facts, asked: Asked): string {
  const { ground, areas, night, styles } = facts, screens = screensOf(facts.screen), edge = edgeOf(facts), edges = edge.on(screens), [side] = edges, told = new Set<string>()
  const section = distance(facts, 'gap.section'), gap = distance(facts, 'gap'), hasNight = night && ground !== undefined, day = roomsOf(screens, ({ width }, i) => width - (hasNight && i ? PHONE : 0) - 2 * edges[i])

  const marker = (paint: Paint, html: string, also = '') => `<span class="mark ${also}${paintedIn(paint)}">${html}</span>`, nameOf = (name: string) => `<span class="n">${nameHtml(name)}</span>`
  const line = (words: string, ink: Paint | undefined, on: Paint | undefined, html: (inked: string | undefined) => string): string => {
    const { style, isInked } = styleFor(facts, words, ink, on, day)
    return written(style, words, day, { html: html(ink && isInked ? writtenIn(ink) : undefined) }).html
  }
  const inked = (html: string, ink: string | undefined) => (ink === undefined ? html : `<span class="${ink}">${html}</span>`)
  /** A reason under the marker of one colour, in the ink of another where that is spoken of. */
  const marked = (on: Paint, ink: Paint | undefined, { of, words }: Reason, name: string) => { told.add(of); return line(`${words} ${name}`, ink, on, own => marker(on, inked(`${esc(words)} ${nameOf(name)}`, own))) }
  /** One that takes little is seen on its name alone. A marker over all of its reason would be more than was promised. */
  const lit = (paint: Paint, { of, words }: Reason) => { told.add(of); return line(`${words} ${paint.name}`, paint, ground, own => `${inked(esc(words), own)} ${marker(paint, nameOf(paint.name))}`) }
  const named = (paint: Paint, also = '') => written(styles.loud, paint.name, day, { html: marker(paint, nameOf(paint.name), also) }).html
  const marks = [...(ground ? [ground] : []), ...areas].flatMap(on => {
    const [itself, ...inks] = saidOn(facts, on), own = itself?.reasons ?? []
    return [
      ...(own.length ? own.map(r => (on !== ground && isSmall(on) ? lit(on, r) : marked(on, undefined, r, on.name))) : on === ground ? [] : [named(on)]),
      ...inks.flatMap(({ of, reasons }) => reasons.map(r => marked(on, of, r, on === ground ? of.name : `${of.name}, ${on.name}`))),
    ]
  })
  const changed = areas.filter(p => p.changes).map(p => named(p, 'other '))

  const markedUp = (some: readonly string[]): Block | undefined => (some.length ? { html: `<div class="marks">${some.join('\n')}</div>`, tall: NONE } : undefined), drawn = drawingsOf(facts, day, screens)
  const head = headOf(facts, asked, screens, day, hasNight ? [day[0], day[0], day[0]] : undefined, new Set([...told, ...drawn.told]), { day: markedUp(hasNight ? marks : [...marks, ...changed]), night: markedUp(changed) })
  return oneSheet(facts, head.styles,
    `.page { padding: ${section.css} ${edge.css} } .night { padding: ${section.css} ${side}px }
.marks { display: flex; flex-wrap: wrap; align-items: last baseline; gap: ${distance(facts, 'gap.tight').css} ${gap.css}; margin-inline-start: max(-.4em, -1 * ${edge.css}) } .marks > p { line-height: 2 }
.mark { padding: .22em .4em; box-decoration-break: clone; -webkit-box-decoration-break: clone }
${WIDE} { .letter { display: grid; grid-template-columns: minmax(0, 1fr)${hasNight ? ` ${PHONE}px` : ''} } }`, [head.day ? `<div class="letter"><div class="page">${head.day.html}</div>${head.night ? `<div class="night small ${byNight(facts, ground)}">${head.night.html}</div>` : ''}</div>` : '', drawn.html, colophon(facts, asked.lang, head.told, day)])
}
