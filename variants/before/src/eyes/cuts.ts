// The fonts that the words of a page are set in. Runs inside the page, before
// its fonts are there, and holds all it uses.

export interface Used {
  /** The families in the order they are tried: each letter is drawn by the first one that has it. */
  readonly stack: readonly string[]
  readonly weight: number
  readonly italic: boolean
  readonly letters: string
}

export function readCuts(): Used[] {
  const found = new Map<string, { stack: string[]; weight: number; italic: boolean; seen: Set<string> }>()
  const add = (s: CSSStyleDeclaration, text: string) => {
    const weight = Number(s.fontWeight), italic = s.fontStyle !== 'normal', key = `${s.fontFamily}|${weight}|${italic}`
    let cut = found.get(key)
    if (!cut) { cut = { stack: s.fontFamily.split(',').map(f => f.replace(/["']/g, '').trim()), weight, italic, seen: new Set() }; found.set(key, cut) }
    for (const letter of s.textTransform === 'uppercase' ? text.toUpperCase() : text) if (letter > ' ') cut.seen.add(letter)
  }
  const words = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT)
  for (let node = words.nextNode() as Text | null; node; node = words.nextNode() as Text | null) {
    const e = node.parentElement
    if (e && node.data.trim() && !e.closest('script,style,noscript,template,title') && e.checkVisibility()) add(getComputedStyle(e), node.data)
  }
  for (const e of document.body.querySelectorAll('*')) for (const side of ['::before', '::after']) {
    const s = getComputedStyle(e, side), said = /^"((?:[^"\\]|\\.)*)"$/.exec(s.content)?.[1]
    if (said?.trim()) add(s, said)
  }
  return [...found.values()].map(({ seen, ...cut }) => ({ ...cut, letters: [...seen].sort().join('') }))
}
