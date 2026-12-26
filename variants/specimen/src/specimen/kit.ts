// What each design of a specimen is made of: the names of the foundation as
// CSS, the other side of the day, and words in the style that is decided for
// them.
import { cssName, cssValue, plain } from '../css.ts'
import type { Span, Value } from '../expression.ts'
import { dashed } from '../foundation.ts'
import { type Facts, inkOn, type Paint, PAPER, type Side } from './facts.ts'
import type { Line } from './set.ts'
import { isLarge, leastOf, type Style } from './styles.ts'
import { HANGUL, lengthAt, linesIn, piled, type Rooms, type Screen, type Screens, type Tall, tallOf, TURN } from './words.ts'

export const esc = (text: string): string => text.replace(/[&<>"]/g, c => `&#${c.charCodeAt(0)};`)
export const v = (name: string): string => `var(${cssName(name)})`
const DARK = '@media (prefers-color-scheme: dark)'
export const WIDE = `@media (min-width: ${TURN}px)`

/** A piece of the sheet, and how tall it comes out, as far as that can be told without a font. */
export interface Block { readonly html: string; readonly tall: Tall }

// -- Distances. --

/** A length of the foundation by its name, or one of the sheet where no line decides it. */
export interface Distance { readonly css: string; readonly on: (screens: Screens) => Tall }
const distanceOf = (css: string, at: (screen: Screen) => number): Distance => ({ css, on: ([phone, turn, desk]) => [at(phone), at(turn), at(desk)] })
export const isLength = (value: Value | undefined): value is Span => value?.kind === 'number' && value.unit === 'px'

const OWN = { 'gap.tight': 6, 'gap': 14, 'gap.wide': 28, 'gap.section': 48 } as const
export function distance({ decided: { values } }: Facts, name: keyof typeof OWN): Distance {
  const value = values.get(name)?.light
  return isLength(value) ? distanceOf(v(name), screen => lengthAt(value, screen)) : distanceOf(`${OWN[name]}px`, () => OWN[name])
}

const LEAST_EDGE = 12, OWN_EDGE = { least: 20, most: 56, share: 0.04 }
export function edgeOf({ decided: { values } }: Facts): Distance {
  const value = values.get('edge')?.light, { least, most, share } = OWN_EDGE
  return isLength(value) ? distanceOf(`max(${LEAST_EDGE}px, ${v('edge')})`, screen => Math.max(LEAST_EDGE, lengthAt(value, screen)))
    : distanceOf(`clamp(${least}px, ${share * 100}vw, ${most}px)`, ({ width }) => Math.min(most, Math.max(least, width * share)))
}

/** Between words and the side of a colour that they stand on. */
export const PAD = 12

// -- Colours. `c-` is painted with one, and `i-` is written in it. --

/** Where one colour is shown by day and by night, so many parts of it are the day. */
export const DAY = 3, NIGHT = 2

export const paintedIn = ({ name }: Paint): string => `c-${dashed(name)}`
export const writtenIn = ({ name }: Paint): string => `i-${dashed(name)}`

/** A colour, and what is written on it. Inside `.other` it is as on the other side of the day. */
export function worn(facts: Facts, paint: Paint): string {
  const { ground } = facts, at = `.${paintedIn(paint)}`, [light, dark] = [inkOn(facts, paint, 'light'), inkOn(facts, paint, 'dark')], isSheer = paint.light.a < 1 || paint.dark.a < 1
  const under = isSheer && ground ? `linear-gradient(${v(paint.name)}, ${v(paint.name)}), ${v(ground.name)}` : v(paint.name)
  return [
    `${at} { background: ${under}; color: ${light} }`,
    ...(dark === light ? [] : [`.other${at}, .other ${at} { color: ${dark} }`, `${DARK} { ${at} { color: ${dark} } .other${at}, .other ${at} { color: ${light} } }`]),
  ].join('\n')
}

/** Every name that has another value in the dark, turned round. */
export function otherSide({ decided: { read, values }, screen }: Facts): string {
  const turned = read.definitions.flatMap(({ name }) => { const own = values.get(name); return own?.dark ? [{ name, light: own.light, dark: own.dark }] : [] })
  const as = (side: Side) => `color-scheme: ${side}; ${turned.map(t => `${cssName(t.name)}: ${cssValue(t[side], screen)}`).join('; ')}`
  return turned.length ? `.other { ${as('dark')} }\n${DARK} { .other { ${as('light')} } }` : ''
}
/** Everything that grows with the screen, as it is on the narrowest one. */
export function smallest({ decided: { read, values }, styles: { title, loud } }: Facts): string {
  const grown = read.definitions.flatMap(({ name }) => { const value = values.get(name)?.light; return isLength(value) && value.narrow !== value.wide ? [`${cssName(name)}: ${plain(value.narrow)}px`] : [] })
  // A size that the sheet took by itself has no name in the foundation.
  const own = [title, loud].flatMap(s => (s && !values.has(s.name) && s.span.narrow !== s.span.wide ? [`.small .${styled(s)} { font-size: ${plain(s.span.narrow)}px }`] : []))
  return [...(grown.length ? [`.small { ${grown.join('; ')} }`] : []), ...own].join('\n')
}

// -- Words. `s-` is a style by the name of its size. --

const styled = ({ name }: Style) => `s-${dashed(name)}`
const dress = ({ size, face, weight, lead, track }: Style): string => [
  `font-size: ${size}`, ...(face ? [`font-family: ${v(face)}`] : []), ...(weight ? [`font-weight: ${v(weight)}`] : []),
  ...(lead ? [`line-height: ${v(lead)}`] : []), ...(track ? [`letter-spacing: ${v(track)}`] : []),
].join('; ')

/** Lines closer than this can touch each other. */
const LOOSE = 1.25
const STRONG = 600
/** What sets a name off from the words around it. */
function strongOf({ decided: { read, values } }: Facts): string {
  const isStrong = (name: string) => { const value = values.get(name)?.light; return value?.kind === 'number' && value.unit === '' && value.narrow >= STRONG }
  const name = values.has('head.weight') ? 'head.weight' : read.definitions.find(d => d.facet === 'type' && isStrong(d.name))?.name
  return name === undefined ? String(STRONG) : v(name)
}

/** What a page has of a foundation by itself is not said again. One of several worlds on a sheet is a page of its own. */
export function common(facts: Facts, styles: readonly Style[], isWorld = false): string {
  const { decided: { read, values }, ground, pairs, paints, styles: { reading } } = facts, has = (name: string) => values.has(name), page = isWorld ? '&' : 'body', inner = isWorld ? '&' : 'main'
  const face = reading.face ?? (has('text.face') ? undefined : read.definitions.find(d => values.get(d.name)?.light.kind === 'face')?.name), [light, dark] = [inkOn(facts, ground, 'light'), inkOn(facts, ground, 'dark')]
  const own = [dress({ ...reading, face }), ...(face === undefined && !has('text.face') ? ['font-family: system-ui, sans-serif'] : []), ...(reading.lead === undefined && !has('text.lead') ? [`line-height: ${reading.leading}`] : [])]
  return [
    ...(ground ? (ground.name === PAPER ? [] : [`${page} { background: ${v(ground.name)} }`]) : isWorld ? [`${page} { background: Canvas }`] : []),
    ...(light === v('ink') && dark === light ? [] : [`${page} { color: ${light} }`, ...(dark === light ? [] : [`${DARK} { ${page} { color: ${dark} } }`])]),
    `${inner} { ${own.join('; ')} }`,
    ...new Map(styles.map(s => [s.name, `.${styled(s)} { ${dress(s)} }`])).values(),
    // What a promise speaks of can be written about in its own colour.
    ...[...new Set([...pairs.map(p => p.ink), ...paints.filter(p => p.share !== undefined)])].map(p => `.${writtenIn(p)} { color: ${v(p.name)} }`),
    // Lines that are set closer than this belong to texts, and a name is none.
    `.n { font-weight: ${strongOf(facts)} }${reading.leading < LOOSE ? ` p.n { line-height: ${LOOSE} }` : ''}`,
  ].join('\n')
}

/** For the words of every design. Lines of one length leave no word alone under a heading; a browser finds them for a few lines only. */
export const wording = ({ styles: { reading } }: Facts): string => `p, .entry { text-wrap: balance }
.long${isLarge(reading) ? '' : ', .text, .entry'} { text-wrap: pretty }
.pile { display: grid; grid-template-columns: minmax(0, 1fr); align-content: start }
.said { display: flex; flex-wrap: wrap; align-items: last baseline; gap: 0 1em }
.piece { display: inline-block }`
const BALANCED = 5
export const isLong = (words: string, style: Style, rooms: Rooms): boolean => linesIn(words, style, rooms[0]) > BALANCED

const LEAST_LATIN = 11, LEAST_HANGUL = 12
/** What a foundation decides against a rule of the house, it means. */
function meant(style: Style, words: string): string {
  const tiny = leastOf(style) < (HANGUL.test(words) ? LEAST_HANGUL : LEAST_LATIN) ? [style.name] : [], tight = style.leading < LOOSE ? [style.lead ?? 'text.lead'] : []
  const kinds = [...tiny.map(() => 'tiny'), ...tight.map(() => 'tight')]
  return kinds.length ? ` data-meant="${kinds.join(', ')}: the foundation decides ${[...tiny, ...tight].join(' and ')}"` : ''
}
interface Written { readonly tag?: 'h1' | 'h2' | 'p'; readonly also?: string | undefined; readonly html?: string }
/** Blocks below each other. None of them is no block. */
export function pile(blocks: readonly (Block | undefined)[], apart: Distance, screens: Screens): Block | undefined {
  const there = blocks.filter(b => b !== undefined)
  return there.length ? { html: `<div class="pile" style="gap: ${apart.css}">${there.map(b => b.html).join('\n')}</div>`, tall: piled(there.map(b => b.tall), apart.on(screens)) } : undefined
}

/** Words in a style, in a room. `also` are classes of their own. */
export function written(style: Style, words: string, rooms: Rooms, { tag = 'p', also, html = esc(words) }: Written = {}): Block {
  return { html: `<${tag} class="${[styled(style), also, isLong(words, style, rooms) && 'long'].filter(Boolean).join(' ')}"${meant(style, words)}>${html}</${tag}>`, tall: tallOf(words, style, rooms) }
}
export const lineOf = ({ style, words, stacked }: Line, rooms: Rooms, tag: 'h1' | 'p' = 'p'): Block =>
  written(style, words, rooms, stacked ? { tag, html: [...words].map(c => `<span class="piece">${esc(c)}</span>`).join('') } : { tag })

/** A name, which can go on in a new line after each of its dots. */
export const nameHtml = (name: string): string => esc(name).replaceAll('.', '.<wbr>')
export const label = (name: string, also?: string): string => `<p class="${['n', also].filter(Boolean).join(' ')}">${nameHtml(name)}</p>`
