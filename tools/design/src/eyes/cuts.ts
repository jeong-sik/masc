// The fonts that the words of a page are set in. Runs inside the page, before
// its fonts are there, and holds all it uses.
import { koreanCounterLetters } from '../letters.ts'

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
    if (!text.trim()) return
    const weight = Number(s.fontWeight), italic = s.fontStyle !== 'normal', key = `${s.fontFamily}|${weight}|${italic}`
    let cut = found.get(key)
    if (!cut) { cut = { stack: s.fontFamily.split(',').map(f => f.replace(/["']/g, '').trim()), weight, italic, seen: new Set() }; found.set(key, cut) }
    // A font holds a syllable of Hangul as one letter, and a text can hold it as three.
    for (const letter of (s.textTransform === 'uppercase' ? text.toUpperCase() : text).normalize('NFC')) if (letter > ' ') cut.seen.add(letter)
  }
  const words = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT)
  for (let node = words.nextNode() as Text | null; node; node = words.nextNode() as Text | null) {
    const e = node.parentElement
    if (e && node.data.trim() && !e.closest('script,style,noscript,template,title') && e.checkVisibility()) add(getComputedStyle(e), node.data)
  }

  // What is written without standing in the page as a text.
  const DIGITS = '0123456789', MARKS = '“”‘’', DRAWN = /^(disc|circle|square|disclosure-(open|closed))$/, TICKED = /^(checkbox|radio|hidden|range|color|file|image|password)$/
  const counter = (style: string) => DIGITS + koreanCounterLetters(style)
  const written = (content: string) => [...content.matchAll(/"((?:[^"\\]|\\.)*)"/g)].map(m => m[1]!).join('')
    + (/\bcounters?\(/.test(content) ? counter(content) : '')
    + (/\b(open|close)-quote\b/.test(content) ? MARKS : '')
  for (const e of document.body.querySelectorAll('*')) {
    if (!e.checkVisibility()) continue
    const s = getComputedStyle(e)
    for (const side of ['::before', '::after']) { const beside = getComputedStyle(e, side); add(beside, written(beside.content)) }
    for (const [piece, most] of [['::first-letter', 3], ['::first-line', Infinity]] as const) {
      const first = getComputedStyle(e, piece)
      if (first.fontFamily !== s.fontFamily || first.fontWeight !== s.fontWeight || first.fontStyle !== s.fontStyle) add(first, (e.textContent ?? '').trim().slice(0, most))
    }
    if (s.display === 'list-item' && s.listStyleType !== 'none') {
      const point = getComputedStyle(e, '::marker')
      if (point.content !== 'normal') add(point, written(point.content))
      else if (!DRAWN.test(s.listStyleType)) add(point, written(s.listStyleType) || counter(s.listStyleType))
    }
    if ((e instanceof HTMLInputElement && !TICKED.test(e.type)) || e instanceof HTMLTextAreaElement) add(e.value ? s : getComputedStyle(e, '::placeholder'), e.value || e.placeholder)
    if (e instanceof HTMLSelectElement) add(s, e.selectedOptions[0]?.text ?? '')
  }
  return [...found.values()].map(({ seen, ...cut }) => ({ ...cut, letters: [...seen].sort().join('') }))
}
readCuts.uses = [koreanCounterLetters]
