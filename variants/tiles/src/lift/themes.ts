// What a page has to wear for a style sheet to give it its custom properties.
// Many design systems give them to a class or an attribute, so that a page can
// go from one theme to another.
import { parted, termsOf } from '../syntax.ts'
import type { Statement } from './places.ts'

/** Classes and attributes of the page, each attribute with its value. */
export type Wears = readonly (readonly [name: string, value: string])[]
export interface Themes {
  /** Nothing where the page has its custom properties anyway. */
  readonly light: Wears
  /** None where the style sheet has no theme that is called dark, or no other one. */
  readonly dark: Wears | undefined
}

const PIECE = /\.([\w-]+)|\[\s*([\w-]+)\s*(?:[~|^$*]?=\s*["']?([^"'\]]*?)["']?\s*)?\]/g, NOT = /:not\((?:[^()]|\([^()]*\))*\)/gi
/** What the page wears where a selector means all of it. Undefined where it means something in the page, or a host, which no page is. */
function wornFor(selector: string): Wears | undefined {
  const plain = selector.replace(NOT, '')
  if (!/^(?::root|html|body|:where|:is|[()])*$/i.test(plain.replace(PIECE, ''))) return undefined
  return [...plain.matchAll(PIECE)].map(([, one, name = '', value = '']) => (one === undefined ? [name, value] : ['class', one]))
}
const selectorsOf = ({ region, declaration: { selectors: [all = '', inner] } }: Statement): string[] =>
  (region.kind === 'sheet' && inner === undefined ? parted(termsOf(all), ',').flatMap(part => { const [first] = part, last = part.at(-1); return first && last ? [all.slice(first.from, last.to)] : [] }) : [])

/** Whether one of them is called so, as .dark, .dark-theme and [data-theme="dark"] are. */
const isCalled = (wears: Wears, word: RegExp) => wears.some(([name, value]) => word.test(value || name))
export const LIGHT = /(?:^|[^a-z])light(?:[^a-z]|$)/i, DARK = /(?:^|[^a-z])dark(?:[^a-z]|$)/i

/** Of several themes the one that holds the most of these custom properties. */
export function themesOf(properties: readonly Statement[]): Themes {
  const each = properties.flatMap(s => { const all = selectorsOf(s).flatMap(one => { const wears = wornFor(one); return wears ? [wears] : [] }), anyway = all.some(w => !w.length); return all.map(wears => ({ wears, anyway })) })
  const all = [...Map.groupBy(each, one => JSON.stringify(one.wears)).values()].sort((a, b) => b.length - a.length).flatMap(([first, ...more]) => (first ? [{ wears: first.wears, anyway: first.anyway && more.every(m => m.anyway) }] : []))
  const isDark = ({ wears }: { readonly wears: Wears }) => isCalled(wears, DARK), dark = all.find(isDark), light = all.find(one => isCalled(one.wears, LIGHT) && !isDark(one))
  const base = all.some(one => !one.wears.length) ? [] : all.find(one => !isDark(one))?.wears
  // Where all of it is dark, that is how it looks.
  if (!base) return { light: dark?.wears ?? [], dark: undefined }
  return { light: light && !light.anyway ? over(base, light.wears) : base, dark: dark && over(base, dark.wears) }
}
/** Both of them. An attribute has one value only, that of the second. */
const over = (one: Wears, other: Wears): Wears => [...one.filter(([name, value]) => !other.some(([n, v]) => n === name && (name !== 'class' || v === value))), ...other]

/** As a style sheet writes it. */
export const selectorOf = (wears: Wears): string => wears.map(([name, value]) => (name === 'class' ? `.${value}` : value ? `[${name}="${value}"]` : `[${name}]`)).join('')

/** Takes one theme off the page, and puts another one on. Runs inside it. */
export function dress(off: Wears, on: Wears): void {
  for (const e of [document.documentElement, document.body]) {
    for (const [name, value] of off) if (name === 'class') e.classList.remove(value); else e.removeAttribute(name)
    for (const [name, value] of on) if (name === 'class') e.classList.add(value); else e.setAttribute(name, value)
  }
}
