// Which declaration of a page won, on which element. Beside each one a custom
// property is written that is as strong as it is, so the cascade of the browser
// carries it to the same elements; there it can be read.
import type { Hex } from '../colour.ts'
import { inside } from '../eyes/inside.ts'
import { type Edit, inPage, type Region, spliced, type Statement } from './places.ts'

/** An element, or what a style puts before or after what is inside it. */
export interface Wearer {
  /** The same at every width, such as 12 or 12::before. */
  readonly id: string
  readonly parent: string | undefined
  /** h1, or ::before. */
  readonly tag: string
  readonly shown: boolean
  /** Letters of its own, and the lines they fill. */
  readonly chars: number
  readonly rows: number
  readonly pressed: boolean
  readonly x: number; readonly y: number; readonly w: number; readonly h: number
  /** The plain colour behind its words. None where that cannot be told, as over a picture or in a drawing. */
  readonly on: Hex | undefined
  /** By property, the statement that decided it, counted from 1. */
  readonly won: Readonly<Record<string, number>>
  /** What the browser came to. Colours are in hex. */
  readonly styles: Readonly<Record<string, string>>
}

export interface Dressed {
  readonly wearers: readonly Wearer[]
  /** The custom properties of the whole page, as text that has no names in it, and the statements that gave them. */
  readonly rooted: Readonly<Record<string, string>>
  readonly held: Readonly<Record<string, number>>
}

/** What stands beside a declaration: in a style sheet a custom property, on an element of a drawing an attribute. */
const WON = '--won-', DREW = 'data-won-'
export const markOf = (property: string): string => WON + property

/** The page with a mark beside each of these declarations. It looks the same. */
export function marked(source: string, said: readonly Statement[]): string {
  const within = new Map<Region, Edit[]>(), beside: Edit[] = []
  said.forEach(({ region, declaration: { from, important }, covers }, i) => {
    if (region.kind === 'paint') { beside.push({ from: region.at.to, to: region.at.to, text: covers.map(p => ` ${DREW}${p}="${i + 1}"`).join('') }); return }
    const edit = { from, to: from, text: covers.map(p => `${markOf(p)}:${i + 1}${important ? '!important' : ''};`).join('') }, list = within.get(region)
    if (list) list.push(edit); else within.set(region, [edit])
  })
  return spliced(source, [...beside, ...[...within].map(([region, edits]) => inPage(region, edits))])
}

/**
 * Reads every element of the page as it is laid out now. Runs inside the page.
 * `mark` holds the mark of an element, `watched` are the properties to read,
 * and `own` the custom properties that the page gives itself.
 */
export function wear(mark: string, watched: readonly string[], own: readonly string[]): Dressed {
  const { root, tenth, paint, hex, style, shown, under } = inside(mark)
  const range = document.createRange(), found: Wearer[] = [], ids = new Map<Element, string>(), read = new Map<string, string>()
  const byte = (n: number) => Math.round(n * 255).toString(16).padStart(2, '0')
  /** Of a colour that lets much through a canvas keeps a few steps only, so it is read from the same text without its share. */
  const coloured = (css: string): string => {
    let is = read.get(css)
    if (is === undefined) {
      const share = paint(css)[3]
      is = share === 0 ? '#00000000' : share === 1 ? hex(paint(css)) : hex(paint(css.replace(/(?:,| \/) [\d.]+%?\)$/, ')'))) + byte(share)
      read.set(css, is)
    }
    return is
  }
  // A gradient between old colours runs in the same space whether it says so or not.
  const plain = (value: string) => value.replace(/\b(?:rgba?|hsla?|hwb|lab|lch|oklab|oklch|color)\([^()]*\)/g, coloured).replaceAll(' in srgb,', ',').replaceAll('(in srgb, ', '(')
  const wonBy = (s: CSSStyleDeclaration, e: Element | undefined, p: string) => Number(s.getPropertyValue(`--won-${p}`).trim() || e?.getAttribute(`data-won-${p}`) || 0)

  let count = 0
  for (const e of document.querySelectorAll('*')) {
    if (e.matches('head, head *, script, style, template, noscript, title')) continue
    const id = String(++count), texts = [...e.childNodes].filter((n): n is Text => n instanceof Text && n.data.trim() !== ''), r = e.getBoundingClientRect()
    const bottoms = new Set(texts.flatMap(t => { range.selectNodeContents(t); return [...range.getClientRects()].map(q => Math.round(q.bottom)) }))
    ids.set(e, id)
    for (const part of ['', '::before', '::after']) {
      const s = part ? getComputedStyle(e, part) : style(e)
      if (part && /^(?:none|normal)$/.test(s.content)) continue
      const won: Record<string, number> = {}, styles: Record<string, string> = {}
      for (const p of watched) {
        const by = wonBy(s, part ? undefined : e, p)
        if (by) won[p] = by
        styles[p] = plain(s.getPropertyValue(p))
      }
      const chars = part ? /^"(.*)"/.exec(s.content)?.[1]?.length ?? 0 : texts.reduce((n, t) => n + t.data.trim().length, 0), behind = chars && !(e instanceof SVGElement) ? under(e) : null
      found.push({
        id: id + part, parent: part ? id : e.parentElement ? ids.get(e.parentElement) : undefined, tag: part || e.localName, shown: shown(e), chars, rows: part ? 1 : bottoms.size,
        pressed: !!e.closest('a[href], button, input, select, textarea, summary, [role="button"], [role="tab"], [role="switch"]'),
        x: tenth(r.x + scrollX), y: tenth(r.y + scrollY), w: tenth(r.width), h: tenth(r.height), on: behind ? hex(behind) : undefined, won, styles,
      })
    }
  }
  const page = style(document.body), rooted: Record<string, string> = {}, held: Record<string, number> = {}
  for (const p of own) {
    // What stands on the body comes later than what stands on the page around it.
    const by = wonBy(page, undefined, p) || wonBy(style(root), undefined, p)
    if (by) { held[p] = by; rooted[p] = page.getPropertyValue(p).trim() }
  }
  return { wearers: found, rooted, held }
}
wear.uses = [inside]
