// tailwind.css hands the names of a foundation to Tailwind v4 as its theme, and
// takes away the theme that Tailwind comes with: what nobody decided has no
// class. Its classes say var(--title-size), so foundation.css stays the one
// place that decides, also in the dark.
import { cssName } from '../css.ts'
import type { Value } from '../expression.ts'
import type { Definition } from '../foundation.ts'
import type { Loss } from '../loss.ts'
import { type Decided, valueOf } from './decided.ts'

export const TAILWIND = 'tailwind.css'

/** Sizes, faces and colours of the foundation, which decide what the others can be called. */
interface Kin { readonly sizes: ReadonlySet<string>; readonly faces: ReadonlySet<string>; readonly colours: ReadonlySet<string> }
const isOfWords = ({ facet }: Definition) => facet === 'type' || facet === 'scale'

/** The names of the theme that a decision goes under, https://tailwindcss.com/docs/theme#theme-variable-namespaces. */
function placesOf(d: Definition, value: Value, { sizes, faces, colours }: Kin): readonly string[] {
  const words = d.name.split('.'), last = words.at(-1), of = words.slice(0, -1).join('.'), whole = words.join('-')
  // text-note is the colour where there is one, and the size has to go by its whole name.
  const short = (word = last) => [...(of ? [of.replaceAll('.', '-')] : []), ...(of && !colours.has(of) ? [] : [word])].join('-')
  /** The namespace itself for `radius`, and the rest of the name for `card.radius` and `radius.card`. */
  const under = (space: string) => { const rest = words.filter(w => w !== space).join('-'); return [`--${space}${rest && `-${rest}`}`] }
  switch (value.kind) {
    case 'colour': return [`--color-${whole}`]
    case 'face': return [`--font-${last === 'face' ? short() : whole}`]
    case 'curve': return under('ease')
    case 'shadow': return last === 'shadow' && of ? [`--shadow-${short()}`] : under('shadow')
    case 'number': {
      if (value.unit === 'ms') return [`--transition-duration-${whole}`, `--transition-delay-${whole}`]
      if (isOfWords(d)) {
        // What belongs to a size comes with its class: text-title sets the line height too.
        const beside = (part: string) => (sizes.has(`${of}.size`) ? [`--text-${short('size')}--${part}`] : [])
        if (last === 'size') return [`--text-${short()}`]
        if (last === 'lead') return [`--leading-${short()}`, ...beside('line-height')]
        if (last === 'track') return [`--tracking-${short()}`, ...beside('letter-spacing')]
        // font-title is the face where there is one.
        if (last === 'weight') return [`--font-weight-${faces.has(`${of}.face`) ? whole : short()}`, ...beside('font-weight')]
        if (value.unit === 'px') return [`--text-${whole}`]
      }
      if (d.facet === 'shape' && words.includes('radius')) return under('radius')
      if (d.facet === 'shape' && last === 'width') return [`--border-width-${whole}`]
      return d.facet && d.facet !== 'colour' && value.unit !== '' && value.unit !== 'deg' ? [`--spacing-${whole}`] : []
    }
  }
}

export function tailwind(decided: Decided): { readonly css: string; readonly lost: readonly Loss[] } {
  const { read } = decided, lost: Loss[] = []
  const named = (is: (d: Definition, value: Value) => boolean) => new Set(read.definitions.filter(d => is(d, valueOf(decided, d.name, false))).map(d => d.name))
  const kin: Kin = { sizes: named((d, { kind }) => kind === 'number' && isOfWords(d)), faces: named((_, { kind }) => kind === 'face'), colours: named((_, { kind }) => kind === 'colour') }
  const rows = read.definitions.flatMap(d => {
    const places = placesOf(d, valueOf(decided, d.name, false), kin)
    if (!places.length && d.facet) lost.push({ in: TAILWIND, what: d.name, outcome: 'dropped', say: 'Tailwind has no class for such a value. Write its name where it is needed, as in scale-(--ratio).' })
    return places.map(place => `  ${place}: var(${cssName(d.name)});`)
  })
  return { lost, css: `/* The names of ${read.name} as classes of Tailwind v4: bg-paper, text-title, p-gap. Your style sheet begins with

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
