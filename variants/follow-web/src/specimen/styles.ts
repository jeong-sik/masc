// Which letters go with which size. A foundation names the parts of a style by
// the words that wear it: title.size, title.face, title.weight.
import type { Decided } from '../carry/decided.ts'
import { cssName } from '../css.ts'
import type { Expression, Span, Value } from '../expression.ts'

/** Words of one size, with what else is decided about them. */
export interface Style {
  /** The name of its size, or of the words that wear it where no line decides a size. */
  readonly name: string
  /** The size as CSS, and in px. */
  readonly size: string
  readonly span: Span
  /** The names of the rest, as far as lines decide it. */
  readonly face: string | undefined
  readonly weight: string | undefined
  readonly lead: string | undefined
  readonly track: string | undefined
  readonly bold: boolean
  /** The height of a line, and what stands between two letters, in em. */
  readonly leading: number
  readonly spread: number
  /** All letters are as wide as each other, as on a typewriter. */
  readonly even: boolean
}

export interface Styles {
  /** One for each size, the largest first. What looks the same is here once. */
  readonly all: readonly Style[]
  /** What is read first. None where nothing is decided about words, and the foundation says nothing of itself. */
  readonly title: Style | undefined
  /** Running text. */
  readonly reading: Style
  /** A sentence that is seen from some way off. */
  readonly loud: Style
  /** A heading of the sheet: as large as that, in the letters of the title. */
  readonly heading: Style
}

const px = (narrow: number, wide = narrow): Span => ({ kind: 'number', unit: 'px', narrow, wide })
/** The sizes that a sheet takes where no line decides one. */
const OWN = {
  title: { size: 'clamp(40px, 6vw, 84px)', span: px(40, 84) }, loud: { size: 'clamp(20px, 2vw, 26px)', span: px(20, 26) }, text: { size: '16px', span: px(16) },
} as const
const LEAD = 1.5, BOLD = 700
/** No line decides a name like this one. */
const HEADING = 'as.heading'

const nameIn = (expression: Expression | undefined): string | undefined => (expression?.kind === 'name' ? expression.name : undefined)
const inEm = (value: Value | undefined, { wide }: Span): number | undefined =>
  value?.kind !== 'number' ? undefined : value.unit === 'px' ? value.wide / wide : value.unit === '%' ? value.wide / 100 : value.wide

/** Hangul below this cannot be read. */
const LEAST = 12
const TEXT = 16, MOST_TEXT = 20, MOST_LOUD = 42
/** So many times the size of the text make a heading. */
const HEAD = 1.4
export const leastOf = ({ span }: Style): number => Math.min(span.narrow, span.wide)

export function stylesOf({ read: { about, definitions }, values }: Decided): Styles {
  const written = new Map(definitions.map(d => [d.name, d])), valueOf = (name: string | undefined) => (name === undefined ? undefined : values.get(name)?.light)
  const text = valueOf('text.size'), usual = text?.kind === 'number' ? text.wide : TEXT

  /** What is decided for the words of these names, by the first that has it. */
  const dressed = (name: string, { size, span }: Pick<Style, 'size' | 'span'>, stems: readonly string[]): Style => {
    const part = (kind: string) => stems.map(stem => `${stem}.${kind}`).find(n => written.has(n)), weight = part('weight')
    // Whoever takes the weight of other words takes their letters too.
    const lender = /^(.+)\.weight$/.exec(nameIn(written.get(weight ?? '')?.value) ?? '')?.[1], lent = lender === undefined ? undefined : `${lender}.face`
    const face = part('face') ?? (lent !== undefined && written.has(lent) ? lent : undefined), track = part('track')
    const lead = part('lead') ?? (span.wide >= usual * HEAD && written.has('title.lead') ? 'title.lead' : undefined)
    const heavy = valueOf(weight ?? 'text.weight'), family = valueOf(face ?? 'text.face')
    return {
      name, size, span, face, weight, lead, track, bold: heavy?.kind === 'number' && heavy.narrow >= BOLD,
      leading: inEm(valueOf(lead ?? 'text.lead'), span) ?? LEAD, spread: inEm(valueOf(track ?? 'text.track'), span) ?? 0,
      even: family?.kind === 'face' && family.families.at(-1) === 'monospace',
    }
  }

  const sized = definitions.flatMap(({ name, facet }) => { const span = valueOf(name); return facet === 'scale' && span?.kind === 'number' && span.unit === 'px' && span.narrow > 0 && span.wide > 0 ? [{ name, span }] : [] })
    .sort((a, b) => b.span.wide - a.span.wide).map(({ name, span }, i) => {
      const own = name.replace(/\.size$/, ''), isTitle = i === 0 && !written.has('title.size') && !written.has(`${own}.face`)
      return dressed(name, { size: `var(${cssName(name)})`, span }, isTitle ? ['title', own] : [own])
    })
  const lookOf = ({ span, face, weight, leading, spread }: Style) => JSON.stringify([span, valueOf(face ?? 'text.face'), valueOf(weight ?? 'text.weight'), leading, spread])
  const all = [...Map.groupBy(sized, lookOf).values()].flatMap(([first]) => first ?? [])
  if (!all.length) {
    const stems = [...new Set(definitions.flatMap(({ name, facet }) => (facet === 'type' ? /^(.+)\.(?:face|weight|lead|track)$/.exec(name)?.[1] ?? [] : [])))]
    const first = stems.includes('title') ? 'title' : stems[0], running = stems.includes('text') ? ['text'] : [], own = first === undefined ? [] : [first]
    return {
      all, title: first === undefined && about === undefined ? undefined : dressed('title', OWN.title, own), reading: dressed('text', OWN.text, running), loud: dressed('loud', OWN.loud, running),
      heading: dressed(HEADING, OWN.loud, own),
    }
  }

  const readable = all.filter(s => leastOf(s) >= LEAST), small = readable.filter(s => s.span.wide <= MOST_TEXT)
  const reading = small.find(s => s.name === 'text.size') ?? small.toSorted((a, b) => Math.abs(a.span.wide - TEXT) - Math.abs(b.span.wide - TEXT))[0] ?? readable.at(-1) ?? dressed('text', OWN.text, ['text'])
  const title = all.find(s => s.name === 'title.size') ?? all.find(s => s.span.wide > reading.span.wide)
  const loud = readable.find(s => s !== title && s.span.wide <= MOST_LOUD && s.span.wide > reading.span.wide) ?? reading
  return { all, title, reading, loud, heading: dressed(HEADING, loud, ['title', ...(title ? [title.name.replace(/\.size$/, '')] : [])]) }
}

/** WCAG 2.2, 1.4.3: large words are 24px, or 18.66px in bold. */
const LARGE = 24, LARGE_BOLD = 18.66
export const isLarge = (style: Style): boolean => leastOf(style) >= (style.bold ? LARGE_BOLD : LARGE)
