// Every name with its value, at the end of the sheet and written as in the
// foundation, for whoever wants to look one up or take it over. A reason that
// stands nowhere else on the sheet stands here, and so does what is still open.
import { type Colour, toHex } from '../colour.ts'
import { plain } from '../css.ts'
import type { Span, Value } from '../expression.ts'
import { type Definition, type Facet, FACETS, type Keep } from '../foundation.ts'
import { movesOf } from './drawings.ts'
import { contrastOn, type Facts, type Paint, reads, RULE, type Side, standsOut } from './facts.ts'
import { distance, edgeOf, esc, isKorean, isLength, nameHtml, v, writtenIn, written } from './kit.ts'
import { longIn, type Rooms, TURN } from './words.ts'

/** What the sheet says by itself, in the language of the page. */
const SAYS = {
  ko: {
    colour: '색', type: '글자', scale: '크기', space: '간격', shape: '모양', motion: '움직임', keep: '약속',
    bare: '바탕색을 정한 줄이 없어서 브라우저의 바탕이 보여요.', dots: '점 하나가 1/60초예요.', open: '정한 줄이 없는 것',
  },
  en: {
    colour: 'colour', type: 'type', scale: 'scale', space: 'space', shape: 'shape', motion: 'motion', keep: 'keep',
    bare: 'No line decides the ground, so that of the browser shows.', dots: 'A dot is a sixtieth of a second.', open: 'No line decides',
  },
} as const

// -- Values as a person reads them. --

const HUNDREDTHS = 100
const short = (n: number) => plain(Math.round(n * HUNDREDTHS) / HUNDREDTHS)
const sayColour = ({ a, ...colour }: Colour): string => `${toHex({ ...colour, a: 1 })}${a < 1 ? ` ${short(a * 100)}%` : ''}`
const saySpan = ({ narrow, wide, unit }: Span): string => (narrow === wide ? `${short(narrow)}${unit}` : `${short(narrow)}${unit}..${short(wide)}${unit}`)
export function say(value: Value): string {
  switch (value.kind) {
    case 'number': return saySpan(value)
    case 'colour': return sayColour(value.colour)
    case 'face': return value.families.join(', ')
    case 'curve': return `curve(${value.points.map(short).join(', ')})`
    case 'shadow': return `shadow(${[value.x, value.y, value.blur].map(saySpan).join(', ')}, ${sayColour(value.colour)})`
  }
}
/** Cut, so that a contrast that falls short never reads as one that does not. */
const sayContrast = (n: number): string => (Math.floor(n * 10) / 10).toFixed(1)
const both = (light: string, dark: string | undefined) => `${light}${dark === undefined || dark === light ? '' : ` | dark: ${dark}`}`

// -- What is so small that it can be shown within a line. --

interface Shown { readonly style: string; readonly drawing: string }
const PLAIN: Shown = { style: '', drawing: '' }
const MOST_DRAWN = 160, LIGHTEST = 100, HEAVIEST = 1000
const isCorner = (name: string) => /^radius(\.|$)/.test(name)
/** The style that an entry wears, and a drawing in it. A colour is drawn only where that shows something. */
function shownIn({ name, facet }: Definition, value: Value, isDrawn: boolean): Shown {
  const wears = (style: string): Shown => ({ style, drawing: '' }), mark = (kind: string, style: string): Shown => ({ style: '', drawing: `<span class="mark ${kind}" style="${style}"></span> ` })
  switch (value.kind) {
    case 'colour': return !isDrawn ? PLAIN : name === RULE ? mark('stroke', `border-color: ${v(name)}`) : mark('dab', `background: ${v(name)}`)
    case 'face': return wears(`font-family: ${v(name)}`)
    case 'shadow': return mark('cast', `box-shadow: ${v(name)}`)
    case 'curve': return wears(`transition-timing-function: ${v(name)}`)
    case 'number': {
      if (value.unit === 'ms') return wears(`transition: opacity ${v(name)}`)
      if (facet === 'type' && value.unit === '' && value.wide >= LIGHTEST && value.wide <= HEAVIEST) return wears(`font-weight: ${v(name)}`)
      const isShort = (facet === 'space' || facet === 'shape') && isLength(value) && value.narrow > 0 && value.wide <= MOST_DRAWN
      return !isShort ? PLAIN : isCorner(name) ? mark('corner', `border-radius: ${v(name)}`) : mark('length', `width: ${v(name)}`)
    }
  }
}

/** `told` are those whose reasons stand on the sheet already. */
export function colophon(facts: Facts, lang: string, told: ReadonlySet<string>, rooms: Rooms): string {
  const { decided: { read, values }, paints, areas, ground, styles, screen } = facts, says = isKorean(lang) ? SAYS.ko : SAYS.en
  const known = new Map(paints.map(p => [p.name, p])), painted = new Set([ground, ...areas].map(p => p?.name))
  const soft = known.get('ink.soft'), quiet = soft && ground && reads(facts, soft, ground, styles.reading) ? ` class="${writtenIn(soft)}"` : ''
  const entry = (name: string, value: string, because: string | undefined, { style, drawing } = PLAIN): string => {
    const reason = because === undefined || told.has(name) ? '' : because, worn = ['entry', ...longIn(`${name} ${value} ${reason}`, styles.reading, rooms)].join(' ')
    return `<span class="${worn}"${style && ` style="${style}"`}><span class="n">${nameHtml(name)}</span> ${drawing}${esc(value)}${reason && ` <span${quiet}>${esc(reason)}</span>`}</span>`
  }

  const decided = (d: Definition): string => {
    const settled = values.get(d.name), paint = known.get(d.name)
    return settled ? entry(d.name, both(say(settled.light), settled.dark && say(settled.dark)), d.because, shownIn(d, settled.light, paint !== undefined && !painted.has(d.name) && standsOut(facts, paint))) : ''
  }
  const promised = ({ measure, of: [ink, on], text, because }: Keep): string => {
    const [one, other] = [known.get(ink ?? ''), known.get(on ?? '')], has = (side: Side, a: Paint, b: Paint) => sayContrast(contrastOn(facts, a, b, side))
    return entry(text, measure === 'contrast' && one && other ? both(has('light', one, other), has('dark', one, other)) : '', because)
  }
  const noteOn = (facet: Facet) => (facet === 'colour' && !ground ? says.bare : facet === 'motion' && movesOf(facts).length ? says.dots : ''), open = FACETS.filter(facet => !read.definitions.some(d => d.facet === facet))
  const groups = [
    ...FACETS.map(facet => ({ name: says[facet], entries: read.definitions.filter(d => d.facet === facet).map(decided), note: noteOn(facet) })),
    { name: says.keep, entries: read.promises.map(promised), note: '' },
  ].filter(g => g.entries.length)
  // The ends of what grows are those of the screen.
  const widths = values.has('screen') ? ` ${entry('screen', saySpan(screen), read.definitions.find(d => d.name === 'screen')?.because)}` : ''
  // The name is the title of a sheet that has no other.
  const [first, next] = styles.title ? ['h2', 'h3'] as const : ['h1', 'h2'] as const
  return `<section class="colophon">
${written(styles.heading, read.name, rooms, { tag: first }).html}${widths}
${groups.map(({ name, entries, note }) => `<div class="facet">${written(styles.heading, name, rooms, { tag: next }).html}<p>${[...entries, note && `<span class="entry">${note}</span>`].filter(Boolean).join('\n')}</p></div>`).join('\n')}
${open.length ? `<p>${says.open}: ${open.map(facet => says[facet]).join(', ')}</p>` : ''}
</section>`
}

// Entries in a facet wrap in a flex row so items on the same line stretch to
// one height even when fallback Latin and CJK fonts give different line-box
// metrics (e.g. DejaVu Sans beside Noto Sans CJK at 32px in week-clock).
export const colophonStyle = (facts: Facts): string => `.colophon { isolation: isolate; display: grid; grid-template-columns: max-content minmax(0, 1fr); gap: ${distance(facts, 'gap').css} 1.4em; padding: ${distance(facts, 'gap.section').css} ${edgeOf(facts).css}; line-height: 1.75 }
.colophon > * { grid-column: 1 / -1 } .facet { display: grid; grid-template-columns: subgrid; row-gap: 0; align-items: baseline }
.facet p { display: flex; flex-wrap: wrap; gap: 0 1.4em } .facet p > .entry { max-width: 100%; min-width: 0 }
.mark { display: inline-block; width: 2.4em; margin-inline: .3em .1em }
.dab { width: 1em; height: .8em } .length { height: .7em; background: currentColor } .corner, .cast { height: 1em; vertical-align: -.15em } .corner { background: currentColor }
.cast { position: relative; z-index: -1; margin-inline: .8em .6em } .stroke { vertical-align: .3em; border-block-start: ${facts.decided.values.has('rule.width') ? v('rule.width') : '1px'} solid }
@media (max-width: ${TURN - 1}px) { .facet { grid-template-columns: minmax(0, 1fr) } }`
