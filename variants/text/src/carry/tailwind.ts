// tailwind.css hands the names of a foundation to Tailwind v4 as its theme, and
// takes away the theme that Tailwind comes with: what nobody decided has no
// class. Its classes say var(--title-size), so foundation.css stays the one
// place that decides, also in the dark.
import { cssName } from '../css.ts'
import type { Value } from '../expression.ts'
import { dashed, type Definition } from '../foundation.ts'
import type { Loss } from '../loss.ts'
import { type Decided, valueOf } from './decided.ts'

export const TAILWIND = 'tailwind.css'
/** Whoever reads such a file again knows it for one of ours by these words. */
export const OPENING = 'as classes of Tailwind v4: bg-paper, text-title, p-gap.'

/** The namespaces of the theme, https://tailwindcss.com/docs/theme#theme-variable-namespaces, with what begins their classes. Where two of them share that, one name would stand for two things. */
const CLASSES = {
  '--color': 'bg text border shadow', '--text': 'text', '--font': 'font', '--font-weight': 'font', '--leading': 'leading', '--tracking': 'tracking',
  '--spacing': 'p', '--radius': 'rounded', '--border-width': 'border', '--shadow': 'shadow', '--ease': 'ease', '--transition-duration': 'duration', '--transition-delay': 'delay',
} as const
type Space = keyof typeof CLASSES

const words = (list: string): ReadonlySet<string> => new Set(list.split(' '))
/** What ends a class that Tailwind 4.2 has without any theme, such as text-center and w-full. A class of that name would do both. */
const ITS_OWN: Partial<Record<Space, ReadonlySet<string>>> = {
  '--color': words('auto b balance be bottom bs center clip collapse conic contain cover current dashed dotted double e ellipsis end fixed hidden inherit initial inset justify l left local none nowrap pretty r radial repeat right s scroll separate solid start t top transparent wavy wrap x y'),
  '--text': words('balance center clip current ellipsis end inherit justify left nowrap pretty right start transparent wrap'),
  '--spacing': words('auto block dvh dvw fit flex full grid lh lvh lvw max min none px reverse ring screen svh svw table'),
  '--radius': words('b bl br e ee es l r s se ss t tl tr'),
}

/** Where a decision goes in the theme. `short` is as much of its name as says it there, and `part` what a size of the same name takes along. */
interface Place { readonly spaces: readonly Space[]; readonly short: string; readonly part?: 'line-height' | 'letter-spacing' | 'font-weight' }

function placeOf({ name, facet }: Definition, value: Value): Place | undefined {
  const parts = name.split('.'), last = parts.at(-1), whole = dashed(name), of = parts.slice(0, -1).join('-') || whole
  /** `card.radius` and `radius.card` are both rounded-card, and `radius` is rounded. */
  const without = (word: string) => parts.filter(p => p !== word).join('-')
  switch (value.kind) {
    case 'colour': return { spaces: ['--color'], short: whole }
    case 'face': return { spaces: ['--font'], short: last === 'face' ? of : whole }
    case 'curve': return { spaces: ['--ease'], short: without('ease') }
    case 'shadow': return { spaces: ['--shadow'], short: without('shadow') }
    case 'number': {
      if (value.unit === 'ms') return { spaces: ['--transition-duration', '--transition-delay'], short: whole }
      if (facet === 'type' || facet === 'scale') {
        if (last === 'size') return { spaces: ['--text'], short: of }
        if (last === 'lead') return { spaces: ['--leading'], short: of, part: 'line-height' }
        if (last === 'track') return { spaces: ['--tracking'], short: of, part: 'letter-spacing' }
        if (last === 'weight') return { spaces: ['--font-weight'], short: of, part: 'font-weight' }
        if (value.unit === 'px') return { spaces: ['--text'], short: whole }
      }
      if (facet === 'shape' && parts.includes('radius')) return { spaces: ['--radius'], short: without('radius') }
      if (facet === 'shape' && last === 'width') return { spaces: ['--border-width'], short: whole }
      return facet && facet !== 'colour' && value.unit !== '' && value.unit !== 'deg' ? { spaces: ['--spacing'], short: whole } : undefined
    }
  }
}

export function tailwind(decided: Decided): { readonly css: string; readonly lost: readonly Loss[] } {
  const { read } = decided, lost: Loss[] = [], owners = new Map<string, string>(), called = new Map<string, string>()
  const all = read.definitions.map(d => ({ name: d.name, facet: d.facet, whole: dashed(d.name), place: placeOf(d, valueOf(decided, d.name, false)) }))
  const classesOf = (place: Place, name: string) => place.spaces.flatMap(space => CLASSES[space].split(' ').map(begins => (name ? `${begins}-${name}` : begins)))

  /** A name that cannot be shorter keeps it. Of the others a face chooses first: font-title is the face of a title sooner than its weight. */
  const turn = ({ whole, place }: (typeof all)[number]) => (place?.short === whole ? 0 : place?.spaces.includes('--font') ? 1 : 2)
  for (const { name, whole, place } of all.toSorted((a, b) => turn(a) - turn(b))) {
    if (!place) continue
    const isFree = (one: string) => !place.spaces.some(space => ITS_OWN[space]?.has(one)) && !classesOf(place, one).some(c => owners.has(c))
    const one = [place.short, whole, `${dashed(read.name)}-${whole}`].find(isFree)
    if (one === undefined) continue
    called.set(name, one)
    if (one !== place.short) {
      const wanted = classesOf(place, place.short).find(c => owners.has(c)), is = classesOf(place, one)[0]!
      lost.push({ in: TAILWIND, what: name, outcome: 'approximated', say: wanted ? `${wanted} stands for ${owners.get(wanted)!}, so this one is ${is}.` : `Tailwind has a class of its own for ${place.short}, so this one is ${is}.` })
    }
    for (const c of classesOf(place, one)) owners.set(c, name)
  }

  const sizes = new Map(all.flatMap(({ name, place }) => (place?.spaces.includes('--text') && called.has(name) ? [[name, called.get(name)!]] : [])))
  const rows = all.flatMap(({ name, facet, place }) => {
    const one = called.get(name)
    if (!place || one === undefined) {
      if (facet) lost.push({ in: TAILWIND, what: name, outcome: 'dropped', say: 'Tailwind has no class for such a value. Write its name where it is needed, as in scale-(--ratio).' })
      return []
    }
    // What belongs to a size comes with its class: text-title sets the line height too.
    const size = place.part && sizes.get(`${name.split('.').slice(0, -1).join('.')}.size`)
    return [...place.spaces.map(space => (one ? `${space}-${one}` : space)), ...(size === undefined ? [] : [`--text-${size}--${place.part}`])].map(to => `  ${to}: var(${cssName(name)});`)
  })
  return { lost, css: `/* The names of ${read.name} ${OPENING} Your style sheet begins with

     @import "./ground.css";
     @import "./foundation.css";
     @import "tailwindcss/utilities.css" layer(utilities);
     @import "./tailwind.css";

   These are the classes of Tailwind without its reset. That one would come over ground.css, which the parts were drawn on.
   What the foundation does not decide has no class, so neither p-4 nor text-sm is there. A width at which the layout changes is written out, as in min-[700px]:flex. */
@theme reference inline {
  --*: initial;
  --spacing-0: 0px;
${rows.join('\n')}
}
` }
}
