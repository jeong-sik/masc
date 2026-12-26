// Puts a sheet together: the values of its foundation, the fonts and pictures
// it carries, the parts it is built from, and the markup its author wrote.
import { type Level, type Levelled, levelled } from './level.ts'
import { marked } from './nodes.ts'

export interface Part { readonly name: string; readonly html: string }
export interface Asset { readonly name: string; readonly type: string; readonly data: Buffer }
export interface Cut {
  readonly family: string
  /** One weight, or the lightest and the heaviest of a font that varies. */
  readonly weight: string
  readonly italic: boolean
  readonly stretch: string | undefined
  readonly level: Level | undefined
  readonly data: Buffer
}

export interface Sheet {
  readonly html: string
  readonly lang: string
  readonly css: string
  readonly parts: readonly Part[]
  readonly assets: ReadonlyMap<string, Asset>
}

const dataUrl = (type: string, data: Buffer) => `data:${type};base64,${data.toString('base64')}`
const ASSET = /asset:([\w-][\w./-]*)/g
// The letters are inside the page, so a link to the font service asks for nothing.
const FONT_LINK = /<link\b[^>]*\bhref=["']?https:\/\/fonts\.(?:googleapis|gstatic)\.com\b[^>]*>\s*/gi

const percent = (n: number) => `${Math.round(n * 1000) / 10}%`
const even = ({ scale, above, below }: Levelled) => ` size-adjust: ${percent(scale)}; ascent-override: ${percent(above)}; descent-override: ${percent(below)}; line-gap-override: 0%;`

/** The rule of a font that a page carries, levelled with the others. */
export function face({ family, weight, italic, stretch, level, data }: Cut, packed?: Buffer): string {
  const src = packed ? `url(${dataUrl('font/woff2', packed)}) format("woff2")` : `url(${dataUrl('font/ttf', data)}) format("truetype")`
  return `@font-face { font-family: "${family}"; font-weight: ${weight}; font-style: ${italic ? 'italic' : 'normal'};${stretch ? ` font-stretch: ${stretch};` : ''}${level ? even(levelled(level)) : ''} src: ${src}; }`
}

/** The names of the assets that a text asks for. */
export const assetsIn = (text: string): string[] => [...new Set([...text.matchAll(ASSET)].map(m => m[1]!))]

/** A whole page to draw. What the engine adds comes first, so the author's styles win. */
export function compose({ html, lang, css, parts, assets }: Sheet): string {
  const filled = (text: string) => text.replace(ASSET, (whole, name: string) => { const a = assets.get(name); return a ? dataUrl(a.type, a.data) : whole })
  const head = [
    '<meta charset="utf-8">',
    '<meta name="viewport" content="width=device-width, initial-scale=1">',
    `<style data-from="foundation">\n${css}</style>`,
    // Filled when it is known which fonts the words are set in.
    '<style data-from="fonts"></style>',
    ...parts.map(p => `<template data-part="${p.name}">${filled(marked(p.html))}</template>`),
  ].join('\n')
  const body = filled(marked(html)).replace(FONT_LINK, ''), opened = /<head(?:\s[^>]*)?>/i.exec(body)
  if (opened) return body.slice(0, opened.index + opened[0].length) + head + body.slice(opened.index + opened[0].length)
  const root = /<html(?:\s[^>]*)?>/i.exec(body)
  if (root) return `${body.slice(0, root.index + root[0].length)}<head>${head}</head>${body.slice(root.index + root[0].length)}`
  return `<!doctype html>\n<html lang="${lang}">\n<head>\n${head}\n</head>\n<body>\n${body}\n</body>\n</html>\n`
}

export interface Expanded { readonly used: readonly string[]; readonly unknown: readonly string[]; readonly circular: readonly string[] }

/**
 * Puts the parts where the sheet names them. Runs inside the page. A part is
 * written as an element of its name: its attributes fill `{name}` in the
 * markup of the part, and what is inside it goes where the part has a slot.
 */
export function expand(): Expanded {
  const parts = new Map([...document.querySelectorAll<HTMLTemplateElement>('template[data-part]')].map(t => [t.dataset['part']!, t.content]))
  const used = new Set<string>(), circular = new Set<string>()
  const DEEPEST = 12
  const fill = (root: DocumentFragment, given: Element) => {
    const say = (text: string) => text.replace(/\{([\w-]+)(?:=([^}]*))?\}/g, (_, name: string, otherwise?: string) => given.getAttribute(name) ?? otherwise ?? '')
    const all = document.createTreeWalker(root, NodeFilter.SHOW_ELEMENT | NodeFilter.SHOW_TEXT)
    for (let n = all.nextNode(); n; n = all.nextNode()) {
      if (n instanceof Element) for (const a of [...n.attributes]) { if (a.value.includes('{')) { const said = say(a.value); if (said || !/^\{[\w-]+\}$/.test(a.value)) a.value = said; else n.removeAttribute(a.name) } }
      else if (n.nodeValue?.includes('{') && n.parentElement?.tagName !== 'STYLE') n.nodeValue = say(n.nodeValue)
    }
    for (const slot of root.querySelectorAll('slot')) {
      const name = slot.getAttribute('name')
      const inside = [...given.childNodes].filter(c => (c instanceof Element ? c.getAttribute('slot') : null) === name)
      if (inside.length) slot.replaceWith(...inside.map(c => { const copy = c.cloneNode(true); if (copy instanceof Element) copy.removeAttribute('slot'); return copy }))
      else slot.replaceWith(...slot.childNodes)
    }
  }
  const styled = new Set<string>()
  const build = (within: ParentNode, above: readonly string[]) => {
    for (const [name, content] of parts) for (const given of [...within.querySelectorAll(name)]) {
      if (above.includes(name) || above.length >= DEEPEST) { circular.add(name); given.remove(); continue }
      const copy = content.cloneNode(true) as DocumentFragment, mark = given.getAttribute('data-n')
      // What a part draws carries the mark of the element that asked for it.
      if (mark) {
        for (const e of copy.querySelectorAll('[data-n]')) e.setAttribute('data-n', `${mark}/${e.getAttribute('data-n')!}`)
        // It also says which parts drew it, the outer one first, and what the inner one was given.
        const drawnBy = [given.getAttribute('data-n-of'), name].filter(Boolean).join(' ')
        const said = [...given.attributes].filter(a => !['data-n', 'data-n-of', 'data-n-given'].includes(a.name)).map(a => [a.name, a.value])
        const words = [...given.childNodes].filter(c => c instanceof Text).map(c => c.data).join(' ').replace(/\s+/g, ' ').trim()
        for (const e of copy.children) {
          if (e.matches('style')) continue
          e.setAttribute('data-n', mark)
          e.setAttribute('data-n-of', drawnBy)
          e.setAttribute('data-n-given', JSON.stringify(Object.fromEntries(words ? [...said, ['', words]] : said)))
        }
      }
      // The styles of a part are written once, however often it is used.
      for (const s of copy.querySelectorAll('style')) { if (!styled.has(name)) { s.setAttribute('data-part-style', name); document.head.append(s) } else s.remove() }
      styled.add(name); used.add(name)
      fill(copy, given)
      build(copy, [...above, name])
      given.replaceWith(copy)
    }
  }
  build(document.body, [])
  for (const t of document.querySelectorAll('template[data-part]')) t.remove()
  const unknown = new Set([...document.body.querySelectorAll('*')].map(e => e.localName).filter(n => n.includes('-') && !(document.querySelector(n)?.namespaceURI ?? '').endsWith('svg')))
  return { used: [...used], unknown: [...unknown], circular: [...circular] }
}
