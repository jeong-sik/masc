// What a sheet stands on before its author writes a line: no leftovers of the
// browser's own look, Korean lines that end between words, and the page itself
// in the paper, ink and text that the foundation decided. It lies in a cascade
// layer, so whatever the author writes wins over it.
import { cssName } from './css.ts'
import type { Values } from './values.ts'

/** The names that a foundation puts on the page itself, when it decides them. */
const ON_THE_PAGE = {
  'paper': 'background-color', 'ink': 'color', 'text.face': 'font-family', 'text.size': 'font-size',
  'text.weight': 'font-weight', 'text.lead': 'line-height', 'text.track': 'letter-spacing',
} as const

export function ground(values: Values): string {
  const page = Object.entries(ON_THE_PAGE).flatMap(([name, property]) => (values.has(name) ? [`${property}: var(${cssName(name)})`] : []))
  // A word is cut where it would run out of its box, and not to make a box narrower:
  // with `anywhere`, or with a `min-inline-size` of 0, a time or a price breaks beside a long text.
  return `@layer ground {
  *, ::before, ::after { box-sizing: border-box; margin: 0; font-synthesis: none; }
  html { -webkit-text-size-adjust: 100%; }
  body { ${[...page, 'overflow-wrap: break-word'].join('; ')}; }
  :lang(ko) { word-break: keep-all; }
  h1, h2, h3, h4, h5, h6 { font: inherit; letter-spacing: inherit; text-wrap: balance; }
  p, li, dd, figcaption, blockquote { text-wrap: pretty; }
  a, button, input, select, textarea { font: inherit; letter-spacing: inherit; color: inherit; }
  button { background: none; border: 0; padding: 0; cursor: pointer; }
  img, svg, video, canvas { display: block; }
  img, video { max-width: 100%; height: auto; }
  table { border-collapse: collapse; }
}
`
}
