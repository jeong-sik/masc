// The values that the drawing's own style sheets write out, where a name of
// the foundation could stand. Runs inside the page and holds all it uses.

export type Sort = 'colour' | 'size' | 'face' | 'time'
export interface Written {
  readonly sort: Sort
  readonly value: string
  /** What a size comes to, when it stands alone and does not hang on where it is used, as em does. */
  readonly pixels?: number
  readonly property: string
  readonly at: string
  readonly times: number
}

export function readStyles(): Written[] {
  const COLOUR = /#[0-9a-f]{3,8}\b|\b(?:rgba?|hsla?|hwb|oklch|oklab|lch|lab|color)\([^()]*\)/gi
  const COLOURED = /^(color|fill|stroke|background|background-color|background-image|box-shadow|text-shadow|outline|outline-color|text-decoration|text-decoration-color|caret-color|accent-color|column-rule|column-rule-color|stop-color)$|^border(-\w+)*$/
  // Named colours show up as text; the browser says which words are colours.
  const word = /\b[a-z]{3,20}\b/gi
  const plain = new Set(['transparent', 'currentcolor', 'inherit', 'initial', 'unset', 'revert', 'none', 'solid', 'dashed', 'dotted', 'double', 'inset', 'auto', 'url', 'var', 'calc', 'linear', 'radial', 'conic', 'gradient', 'deg', 'repeat', 'center', 'top', 'left', 'right', 'bottom', 'cover', 'contain', 'to', 'at', 'in', 'from'])
  const isColour = new Map<string, boolean>()
  // Black and white in a mixture only say where another colour is moved to.
  const ends = (mixture: string) => mixture.replace(/\b(?:black|white)\b/gi, ' ')
  const named = (text: string) => (text.replace(/url\([^)]*\)|var\([^)]*\)|"[^"]*"/g, ' ').replace(/\bcolor-mix\([^()]*\)/gi, ends).match(word) ?? []).filter(w => {
    const l = w.toLowerCase()
    if (plain.has(l)) return false
    let is = isColour.get(l)
    if (is === undefined) { is = CSS.supports('color', l); isColour.set(l, is) }
    return is
  })

  const root = parseFloat(getComputedStyle(document.documentElement).fontSize)
  const inPixels = (size: string) => { const m = /^(\d*\.?\d+)(px|rem)$/.exec(size); return m ? { pixels: Number(m[1]) * (m[2] === 'rem' ? root : 1) } : {} }

  const found = new Map<string, { sort: Sort; value: string; pixels?: number; property: string; at: string; times: number }>()
  const add = (sort: Sort, value: string, property: string, at: string) => {
    const key = `${sort} ${value}`, seen = found.get(key)
    if (seen) seen.times++
    else found.set(key, { sort, value, ...(sort === 'size' ? inPixels(value) : {}), property, at, times: 1 })
  }
  /** Within an svg with a viewBox a px is a unit of the drawing, and no name for a size of the page fits there. */
  const areDrawn = (wearers: readonly Element[]) => wearers.length > 0 && wearers.every(e => e.closest('svg[viewBox]'))
  const outside = (value: string) => value.replace(/var\((?:[^()]|\([^()]*\))*\)/g, '')
  const read = (style: CSSStyleDeclaration, at: string, wearers: () => readonly Element[]) => {
    // Colours and sizes stand in the text of a declaration; a semicolon in quotes or brackets ends nothing.
    for (const [, property = '', value = ''] of style.cssText.matchAll(/([-\w]+)\s*:\s*((?:"[^"]*"|\((?:[^()]|\((?:[^()]|\([^()]*\))*\))*\)|[^;"(])+)/g)) {
      if (property.startsWith('--')) { for (const c of value.match(COLOUR) ?? []) add('colour', c, property, at); continue }
      const own = outside(value)
      if (COLOURED.test(property)) for (const c of [...(own.match(COLOUR) ?? []), ...named(own.replace(COLOUR, ' '))]) add('colour', c, property, at)
      if ((property === 'font-size' || property === 'font') && /\d(px|rem|em|pt|vw)/.test(own) && !/var\(/.test(value) && !areDrawn(wearers())) add('size', value.trim(), property, at)
      if (property === 'font-family' && !/var\(/.test(value) && !/^(inherit|initial|unset|revert|revert-layer)$/.test(value.trim())) add('face', value.trim(), property, at)
      if (/^(transition|animation)(-duration)?$/.test(property)) for (const t of own.match(/\b\d*\.?\d+m?s\b/g) ?? []) if (!/^0m?s$/.test(t)) add('time', t, property, at)
    }
  }
  const walk = (rules: CSSRuleList) => {
    for (const rule of rules) {
      if (rule instanceof CSSStyleRule) read(rule.style, rule.selectorText.slice(0, 60), () => [...document.querySelectorAll(rule.selectorText)])
      if ('cssRules' in rule) walk((rule as CSSGroupingRule).cssRules)
    }
  }
  for (const sheet of document.styleSheets) {
    // One with an address was refused, so it has no rules to read.
    if (sheet.href || (sheet.ownerNode instanceof Element && sheet.ownerNode.hasAttribute('data-from'))) continue
    walk(sheet.cssRules)
  }
  // A field of a form can be named "style", and hides that of the form from whoever asks the form.
  for (const e of document.body.querySelectorAll('[style]')) {
    if (!('style' in e)) continue
    const style = e instanceof HTMLFormElement ? Reflect.get(HTMLElement.prototype, 'style', e) : e.style as CSSStyleDeclaration
    read(style, `${e.tagName.toLowerCase()}[style]`, () => [e])
  }
  for (const e of document.body.querySelectorAll('svg [fill], svg [stroke], svg [stop-color], svg[fill], svg[stroke]')) {
    for (const name of ['fill', 'stroke', 'stop-color']) {
      const value = e.getAttribute(name)
      if (value && !/^(none|currentcolor|url\(|var\(|transparent|inherit)/i.test(value)) add('colour', value, name, `svg ${e.tagName.toLowerCase()}`)
    }
  }
  return [...found.values()]
}
