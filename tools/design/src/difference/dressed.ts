// How elements look otherwise: their letters, their colours and the rest of
// their dress, each with what was changed of the styles that decide it.
import { BEGINS } from '../eyes/worn.ts'
import type { Remembered } from '../remember.ts'
import type { Causes, Such } from './causes.ts'
import type { Finding, Kind } from './finding.ts'
import type { Laid, One, Thing } from './laid.ts'
import { sayers } from './said.ts'
import { compared, further, piece, plain, sized, step } from './say.ts'
import type { Other } from './shared.ts'

const LETTERS = /^(font|line-height|letter-spacing|word-spacing|text-indent|text-align|text-transform|text-wrap|writing-mode|white-space|word-break|-webkit-text-stroke)/
const HUES = /^(color|background-color|text-decoration-color|-webkit-text-fill-color)$/
/** Nobody sees these themselves. What comes of them is told where it shows. */
const UNSEEN = /^(display|position|float)$/
/** What a child has from what holds it, when nothing on it says otherwise. */
const HANDED_DOWN = /^(font|line-height|letter-spacing|word-spacing|text-|writing-mode|white-space|word-break|color|visibility|-webkit-text|list-style|accent-color|paints)/

/** The declarations that decide a property. */
function deciding(property: string): Such {
  switch (property) {
    case 'line-height': return d => d === 'line-height' || d === 'font'
    case 'transform': case 'rotate': case 'scale': return d => /^(transform|rotate|scale|translate)$/.test(d)
    case 'paints': return d => /^(fill|stroke|stop|opacity|color|transform|rotate|display|font)/.test(d)
    case 'text-wrap-mode': case 'white-space-collapse': return d => /^(white-space|text-wrap)/.test(d)
    // What is laid out by an element that is placed was laid out by the page or the screen before.
    case 'width': case 'height': return d => /^(position|width|height|inline-size|block-size|inset|top|right|bottom|left|padding|border|aspect-ratio|min-|max-)/.test(d)
    case 'x': case 'y': return d => /^(margin|inset|top|right|bottom|left|transform|position)/.test(d)
  }
  if (property.startsWith('radius')) return d => d.startsWith('border') && d.endsWith('radius')
  if (property === 'border' || property.startsWith('border-')) return d => d.startsWith('border') && !d.endsWith('radius')
  if (property.startsWith('text-decoration')) return d => d.startsWith('text-decoration')
  // `font` decides `font-size`, `mask` decides `mask-image`, and `outline-color` decides `outline`.
  return d => property === d || property.startsWith(`${d}-`) || d.startsWith(`${property}-`)
}

const asked = new Map<string, Such>()
export function decides(property: string): Such {
  const such = asked.get(property) ?? deciding(property)
  asked.set(property, such)
  return such
}

/** What a property is called, and what is said of it where nothing sets it. The others are called by their own names. */
const LABELS: Readonly<Record<string, readonly [name: string, begins: string]>> = {
  'font-size': ['letters', '0'],
  'font-weight': ['weight', '400'],
  'line-height': ['line height', 'normal'],
  'letter-spacing': ['letter spacing', '0'],
  'text-align': ['aligned', 'start'],
  'text-overflow': ['cut line', 'clip'],
  'text-decoration-line': ['line on words', 'none'],
  'color': ['words', 'none'],
  'background-color': ['fill', 'none'],
  'border': ['border', 'none'],
  'radius': ['corners', '0px'],
  'opacity': ['opacity', '1'],
  'box-shadow': ['shadow', 'none'],
  'rotate': ['turned', '0deg'],
  'z-index': ['z-index', 'auto'],
}
const UNSET = { ...BEGINS.letters, ...BEGINS.paint }
const COLOUR = /#[\da-f]{6,8}\b/g
/** Of longer values only the place where they differ is told, and never more letters than the most. */
const LONG = 40, MOST = 60

type Style = Readonly<Record<string, string>>
type Side = '' | '::before' | '::after'
interface Change { readonly kind: Kind; readonly property: string; readonly side: Side; readonly was: string | undefined; readonly is: string | undefined }

/** Spaces of letters and lines are kept in em. The same length in px is no change of its own. */
function sameInPx(property: string, wore: Style, wears: Style): boolean {
  const inPx = (style: Style) => parseFloat(style[property] ?? '') * parseFloat(style['font-size'] ?? ''), SEEN = 0.1
  return Math.abs(inPx(wore) - inPx(wears)) < SEEN && !!wore[property]?.endsWith('em')
}

/** A value without its colours. */
const bare = (value: string) => plain(value).replace(COLOUR, '#').replace(/(rgba|oklab|oklch|color|color-mix)\([^)]*\)/g, '#')

function kindOf(property: string, was: string | undefined, is: string | undefined): Kind {
  if (UNSEEN.test(property)) return 'place'
  if (LETTERS.test(property)) return 'letters'
  // A border or a shadow can be the same one in another colour.
  const recoloured = was !== undefined && is !== undefined && bare(was) === bare(is)
  return recoloured || HUES.test(property) ? 'colour' : 'look'
}

const LINE = 'text-decoration-line', OF_LINE = /^text-.*(decoration|underline)/, ASIDE = /^[xy]$/
/** These are read only where there are words, as in `eyes/worn.ts`. */
const OF_WORDS = /^(color$|font|line-height|letter-spacing|word-|text-(?!overflow)|writing-mode|white-space|-webkit-text)/
const isWorded = (style: Style) => style['font-size'] !== undefined

function changesOf(was: One, is: One): Change[] {
  const found: Change[] = []
  for (const [part, side] of [['style', ''], ['before', '::before'], ['after', '::after']] as const) {
    const wore = was.dress[part] ?? {}, wears = is.dress[part] ?? {}, still = isWorded(wore) === isWorded(wears)
    for (const property of new Set([...Object.keys(wore), ...Object.keys(wears)])) {
      const a = wore[property], b = wears[property]
      if (plain(a ?? '') === plain(b ?? '') || sameInPx(property, wore, wears)) continue
      // What has no words any more, or had none, has not set them otherwise.
      if (!still && OF_WORDS.test(property)) continue
      // How a line on words is drawn is told with the line, where there was none or is none now.
      if (property !== LINE && OF_LINE.test(property) && wore[LINE] !== wears[LINE]) continue
      // What is drawn beside the words for the first time has not come from anywhere.
      if (ASIDE.test(property) && (a === undefined || b === undefined)) continue
      found.push({ property, side, was: a, is: b, kind: kindOf(property, a, b) })
    }
  }
  if (was.look.paints !== is.look.paints) found.push({ property: 'paints', side: '', was: '', is: '', kind: 'colour' })
  return found
}

/** Names of the foundation by their values in this frame. One that the styles of the element name comes first. */
type Named = (value: string, first: ReadonlySet<string>) => string
function namesIn({ names }: Remembered): Named {
  const all = Map.groupBy(Object.entries(names).filter(([, n]) => n.kind === 'colour'), ([, { is }]) => is)
  return (value, first) => {
    const same = all.get(value) ?? [], one = same.find(([name]) => first.has(name)) ?? same[0]
    return one ? one[0] : ''
  }
}

const faceOf = (value = '') => (value.split(',')[0] ?? '').replace(/["']/g, '')

function told({ property, was, is }: Change, before: Named, after: Named, hangs: ReadonlySet<string>): string {
  const [name, begins] = LABELS[property] ?? [property.replace('radius-', 'corner ').replaceAll('-', ' '), UNSET[property] || (property.startsWith('radius') ? '0px' : 'none')]
  switch (property) {
    case 'paints': return 'strokes painted otherwise'
    case 'shows': return is ?? ''
    case 'font-family': return `set in ${faceOf(is)}, was ${faceOf(was)}`
    case 'font-size': return `${name} ${step(parseFloat(was ?? begins), parseFloat(is ?? begins))}`
    case 'background-image':
      if (was === undefined) return 'has a picture or gradient behind it now'
      return is === undefined ? 'has no picture or gradient behind it any more' : 'has another picture or gradient behind it'
  }
  const one = (value: string | undefined, named: Named): string => {
    if (value === undefined) return begins
    return plain(value).replace(/em$/, '').replace(COLOUR, hex => {
      const colour = named(hex, hangs)
      return colour ? `${hex} (${colour})` : hex
    })
  }
  const a = one(was, before), b = one(is, after)
  if (HUES.test(property)) {
    // Under one name on both sides, it is told once.
    const same = was !== undefined && is !== undefined && before(was, hangs) === after(is, hangs)
    return `${name} ${same ? was : a} → ${b}`
  }
  const [short, other] = compared(a, b, LONG)
  return `${name} ${piece(short, 0, MOST)} → ${piece(other, 0, MOST)}`
}

/** What the styles draw beside the words is no element, so its size and its place are told with its look. */
const isBox = ({ side, property }: Change) => side !== '' && /^(width|height|x|y)$/.test(property)
function boxed(was: One, is: One, side: Side, changed: readonly Change[]): string[] {
  const read = (one: One, property: string) => parseFloat((side === '::before' ? one.dress.before : one.dress.after)?.[property] ?? '') || 0
  const [moved, grown] = [changed.filter(c => ASIDE.test(c.property)), changed.filter(c => !ASIDE.test(c.property))]
  return [
    ...(grown.length ? [`${side} ${[was, is].map(one => sized(read(one, 'width'), read(one, 'height'))).join(' → ')}`] : []),
    ...(moved.length ? [`${side} ${further(read(is, 'x') - read(was, 'x'), read(is, 'y') - read(was, 'y'))}`] : []),
  ]
}

/** `key` tells what an element hangs on where its markup is another, and `shared` what it shows from elsewhere. */
export function dressed(laid: Laid, causes: Causes, key: (thing: Thing) => string | undefined, shared: (thing: Thing) => Other | undefined): Finding[] {
  const { before, after, things, page, text: { holder } } = laid, old = namesIn(before), now = namesIn(after), sayer = sayers(laid)
  /** How words look otherwise since another element says them. A line on them is drawn by whatever holds them, so it is still there. */
  const handed = (t: Thing): Change[] => {
    const { was, is } = t
    if (!is?.node || !isWorded(is.dress.style) || (was && isWorded(was.dress.style))) return []
    const said = sayer(t)
    return said ? changesOf(said, is).filter(c => c.side === '' && OF_WORDS.test(c.property) && !OF_LINE.test(c.property)) : []
  }
  const hangsOn = (t: Thing, { property, was = '', is = '' }: Change): ReadonlySet<string> => {
    const down = HANDED_DOWN.test(property), direct = down ? causes.handed(t, decides(property)) : causes.of(t, decides(property))
    if (direct.size) return direct
    // Nothing says so itself: it is measured by the letters or has the colour of the words, or something else holds it now.
    const found = new Set<string>(), both = `${was} ${is}`
    if (/[\d.](em|px)/.test(both)) for (const k of causes.handed(t, decides('font-size'))) found.add(k)
    if (/#|rgb|okl|color/.test(both) || property === 'paints') for (const k of causes.handed(t, decides('color'))) found.add(k)
    for (const side of ['is', 'was'] as const) for (let h: Thing | undefined = t; h; h = down ? holder(h, side) : undefined) {
      const written = key(h)
      if (written !== undefined) found.add(written)
    }
    return found
  }
  return [...page, ...things].flatMap((t): Finding[] => {
    const { was, is } = t, own = was && is && (page.includes(t) || (was.node && is.node)) ? changesOf(was, is) : []
    const { drawn, painted } = shared(t) ?? {}, from = { side: '', was: '' } as const, itself = key(t)
    // That a drawing has other strokes is told with what was written. How they are painted is told beside that where something else had a hand in it.
    const isTold = (property: string, hangs: ReadonlySet<string>) => property === 'paints' && was?.look.inner !== is?.look.inner && itself !== undefined && [...hangs].every(k => k === itself)
    const all = [
      ...[...own, ...handed(t)].map(c => ({ ...c, hangs: hangsOn(t, c) })).filter(c => !isTold(c.property, c.hangs)),
      ...(drawn ? [{ ...from, property: 'shows', is: drawn.text, kind: 'look' as const, hangs: drawn.hangs }] : []),
      ...(painted ? [{ ...from, property: 'paints', is: '', kind: 'colour' as const, hangs: painted }] : []),
    ]
    // What is drawn beside its words grows with them. It is told when something says so.
    const seen = all.filter(c => !isBox(c) || causes.of(t, decides(c.property)).size > 0)
    return [...Map.groupBy(seen, c => c.kind)].map(([kind, changes]) => {
      const rest = changes.filter(c => !isBox(c)).map(c => `${c.side ? `${c.side} ` : ''}${told(c, old, now, c.hangs)}`)
      const boxes = was && is ? [...Map.groupBy(changes.filter(isBox), c => c.side)].flatMap(([side, all]) => boxed(was, is, side, all)) : []
      return {
        key: `${t.mark} ${kind === 'place' ? 'dress' : kind}`, kind, thing: t, untold: kind === 'place', hangs: new Set(changes.flatMap(c => [...c.hangs])),
        what: { text: [...new Set([...rest, ...boxes])] },
      }
    })
  })
}
