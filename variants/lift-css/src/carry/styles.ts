// The style sheets of a release. foundation.css holds the names of the
// foundation with their relations still in them, and why each was decided.
// ground.css is what the sheet stands on besides. A site can wear them as a
// whole, or let one element wear them and stay as it was.
import { cssName, cssValue, schemeOf } from '../css.ts'
import { type Definition, FACETS, type Foundation } from '../foundation.ts'
import { ground, pageStyle } from '../ground.ts'
import type { Loss } from '../loss.ts'
import { ended } from '../syntax.ts'
import { screenOf } from '../values.ts'
import { type Decided, hasDark, madeOf, valueOf, writtenOf } from './decided.ts'
import { along, ALONG, alongName, alongWith, KNOWN_WIDTH, living, SCREEN_WIDTH } from './live.ts'

export const FOUNDATION_CSS = 'foundation.css', GROUND_CSS = 'ground.css'
/** Whoever reads such a file again knows it for one of ours by these words. */
export const OPENING = 'Made from foundation.txt, and says the same.'

/** An element that says so wears the foundation alone. The page does where there is none, and is left as it is where there is one. */
const cornerOf = ({ name }: Pick<Foundation, 'name'>) => `[data-wear="${name}"]`
export const wearerOf = (read: Pick<Foundation, 'name'>): string => `:root:where(:not(:has(${cornerOf(read)}))), ${cornerOf(read)}`

/** Words that nobody can end a comment with, nor the page that the styles are written into. */
const comment = (text: string) => `/* ${text.replaceAll('*/', '* /').replaceAll('</', '< /')} */`

interface Row { readonly name: string; readonly value: string; readonly note: string }
const lines = (rows: readonly Row[], indent: string) => rows.map(({ name, value, note }) => `${indent}${name}: ${value};${note && ` ${comment(note)}`}`).join('\n')

export function foundationCss(decided: Decided, faces: readonly string[]): { readonly css: string; readonly lost: readonly Loss[] } {
  const { read, values } = decided, screen = screenOf(values), lost: Loss[] = []

  const row = (d: Definition, dark: boolean): Row & { readonly alive: boolean } => {
    const said = living(madeOf(d, dark), { look: name => valueOf(decided, name, dark), screen }), value = said ?? cssValue(valueOf(decided, d.name, dark), screen)
    // The numbers of a line that grows, and those that stand for a relation, do not tell what was meant.
    const unclear = said === undefined || /clamp\(|--_/.test(value)
    return { name: cssName(d.name), value, alive: said !== undefined, note: [...(unclear ? [writtenOf(d, dark)] : []), ...(d.because && !dark ? [`because ${d.because}`] : [])].join(' ') }
  }
  const rows = read.definitions.map(d => {
    const light = row(d, false), dark = hasDark(decided, d.name) ? row(d, true) : undefined
    if (!light.alive || dark?.alive === false) lost.push({ in: FOUNDATION_CSS, what: d.name, outcome: 'frozen', say: 'CSS cannot work it out as it was worked out here, so its number stands there. Change that too when what it is made of changes.' })
    // What is made of names that change in the dark changes with them by itself.
    return { facet: d.facet, light, dark: dark?.value === light.value ? undefined : dark }
  })
  const light = [undefined, ...FACETS].flatMap(facet => {
    const some = rows.filter(r => r.facet === facet).map(r => r.light)
    return some.length ? [`${facet ? `\n  ${comment(facet)}\n` : ''}${lines(some, '  ')}`] : []
  }).join('\n')
  const night = lines(rows.flatMap(r => r.dark ?? []), '    ')

  // How the products grow, for the names that they are made of.
  const ways = (dark: boolean): Row[] => read.definitions.flatMap(({ name }) => {
    if (!`${light}${night}`.includes(`var(${alongName(name)})`) || (dark && !hasDark(decided, name))) return []
    const by = valueOf(decided, name, dark)
    return by.kind === 'number' ? [{ name: alongName(name), value: alongWith(by), note: '' }] : []
  })
  const grows = `${light}${night}`.includes(ALONG)
  const helpers = grows ? `  ${comment(`How far this screen is on the way from ${screen.narrow}px to ${screen.wide}px, from 0 to 1. What is multiplied by a size that grows itself goes the way that is weighed by that size, and so grows in a straight line, as it was drawn.`)}
${lines([{ name: SCREEN_WIDTH, value: '100vw', note: '' }, { name: ALONG, value: along(screen), note: '' }, ...ways(false)], '  ')}\n` : ''
  const dark = [lines(ways(true), '    '), night].filter(Boolean).join('\n'), worn = wearerOf(read)
  const css = [
    comment(`${read.name}${read.about ? `, "${read.about}"` : ''}. ${OPENING} Write var(--name) in your styles, never the number. The whole page has them, and where an element has ${cornerOf(read).slice(1, -1)}, only that one.`),
    ...faces,
    ...(grows ? [KNOWN_WIDTH] : []),
    `${worn} {\n  color-scheme: ${schemeOf(values)};\n${helpers}${light}\n}`,
    ...(dark ? [`@media (prefers-color-scheme: dark) {\n  ${worn} {\n${dark}\n  }\n}`] : []),
    `${comment('What the page itself wears in ground.css, for an element that wears this alone. A class of Tailwind on that element does not win over it, and one inside it does.')}\n${cornerOf(read)} { ${pageStyle(values)}; }`,
  ].join('\n\n')
  return { css: `${css}\n`, lost }
}

export const groundCss = ({ read, values }: Decided): string => `${comment(
  'What a page stands on: no leftovers of the look of the browser, and the paper, ink and text of the foundation. Load it before every other style sheet. Around an element that wears the foundation alone it changes nothing.',
)}\n${ground(values, wearerOf(read))}`

const LEADING_GLOBAL = /^@(?:charset|import|namespace)(?![\w-])/i
const GLOBAL_AT = /^@(?:(?:-\w+-)?keyframes|font-face|property|counter-style|font-feature-values|font-palette-values|position-try|view-transition)(?![\w-])/i
const GROUPING_AT = /^@(?:media|supports|container|layer|starting-style)(?![\w-])/i
const LAYER_STATEMENT = /^@layer(?![\w-])[^{]*;$/i
const LEGACY_PSEUDO_ELEMENT = /^:(?:before|after|first-line|first-letter)(?![\w-])/i

/** Splits balanced CSS into top-level rules and statements while preserving comments and quoted strings. */
function topLevelRules(css: string): string[] {
  const rules: string[] = []
  let start = 0, brace = 0, paren = 0, bracket = 0
  for (let i = 0; i < css.length; i++) {
    const c = css[i]!
    if (c === '\\') { i++; continue }
    if (c === '/' && css[i + 1] === '*') {
      const end = css.indexOf('*/', i + 2)
      i = end < 0 ? css.length - 1 : end + 1
      continue
    }
    if (c === '"' || c === "'") {
      for (i++; i < css.length; i++) {
        if (css[i] === '\\') i++
        else if (css[i] === c) break
      }
      continue
    }
    if (c === '{') brace++
    else if (c === '}') {
      if (brace === 0 && paren === 0 && bracket === 0) {
        // Discard stray top-level closing braces so malformed part CSS (or `ended()` padding) can never escape `@scope` or `@layer`.
        const before = css.slice(start, i).trim()
        if (before) rules.push(before)
        start = i + 1
        continue
      }
      if (brace > 0) brace--
      if (brace === 0 && paren === 0 && bracket === 0) {
        const chunk = css.slice(start, i + 1).trim()
        if (chunk && chunk !== '{}') rules.push(chunk)
        start = i + 1
      }
    } else if (c === '(') paren++
    else if (c === ')') { if (paren > 0) paren-- }
    else if (c === '[') bracket++
    else if (c === ']') { if (bracket > 0) bracket-- }
    else if (c === ';' && brace === 0 && paren === 0 && bracket === 0) {
      const chunk = css.slice(start, i + 1).trim()
      if (chunk) rules.push(chunk)
      start = i + 1
    }
  }
  const tail = css.slice(start).trim()
  if (tail) rules.push(tail)
  return rules
}

/** Splits a CSS selector list on top-level commas while ignoring comments, strings, brackets, and parens. */
function splitSelectors(list: string): string[] {
  const out: string[] = []
  let start = 0, paren = 0, bracket = 0
  for (let i = 0; i < list.length; i++) {
    const c = list[i]!
    if (c === '\\') { i++; continue }
    if (c === '/' && list[i + 1] === '*') {
      const end = list.indexOf('*/', i + 2)
      i = end < 0 ? list.length - 1 : end + 1
      continue
    }
    if (c === '"' || c === "'") {
      for (i++; i < list.length; i++) {
        if (list[i] === '\\') i++
        else if (list[i] === c) break
      }
      continue
    }
    if (c === '(') paren++
    else if (c === ')') { if (paren > 0) paren-- }
    else if (c === '[') bracket++
    else if (c === ']') { if (bracket > 0) bracket-- }
    else if (c === ',' && paren === 0 && bracket === 0) {
      const item = list.slice(start, i).trim()
      if (item) out.push(item)
      start = i + 1
    }
  }
  const tail = list.slice(start).trim()
  if (tail) out.push(tail)
  return out
}

/** Skips leading whitespace and CSS comments and returns the index of the first meaningful token. */
function skipLeading(text: string): number {
  let i = 0
  while (i < text.length) {
    if (/\s/.test(text[i]!)) { i++; continue }
    if (text[i] === '/' && text[i + 1] === '*') {
      const end = text.indexOf('*/', i + 2)
      i = end < 0 ? text.length : end + 2
      continue
    }
    break
  }
  return i
}

/** Whether a selector already anchors itself to `:scope`/`&` or starts with a relative combinator. */
function hasOwnScope(selector: string): boolean {
  const start = skipLeading(selector)
  if (start >= selector.length || /[>+~]/.test(selector[start]!)) return true
  for (let i = start; i < selector.length; i++) {
    const c = selector[i]!
    if (c === '\\') { i++; continue }
    if (c === '/' && selector[i + 1] === '*') {
      const end = selector.indexOf('*/', i + 2)
      i = end < 0 ? selector.length - 1 : end + 1
      continue
    }
    if (c === '"' || c === "'") {
      for (i++; i < selector.length; i++) {
        if (selector[i] === '\\') i++
        else if (selector[i] === c) break
      }
      continue
    }
    if (c === '&') return true
    if (c === ':' && selector[i - 1] !== ':' && /^:scope(?![\w-])/i.test(selector.slice(i))) return true
  }
  return false
}

/** Index immediately after the first compound selector (before any combinator or pseudo-element). */
function firstCompoundEnd(selector: string): number {
  const start = skipLeading(selector)
  let paren = 0, bracket = 0
  for (let i = start; i < selector.length; i++) {
    const c = selector[i]!
    if (c === '\\') { i++; continue }
    if (c === '/' && selector[i + 1] === '*') {
      const end = selector.indexOf('*/', i + 2)
      i = end < 0 ? selector.length - 1 : end + 1
      continue
    }
    if (c === '"' || c === "'") {
      for (i++; i < selector.length; i++) {
        if (selector[i] === '\\') i++
        else if (selector[i] === c) break
      }
      continue
    }
    if (c === '(') paren++
    else if (c === ')') { if (paren > 0) paren-- }
    else if (c === '[') bracket++
    else if (c === ']') { if (bracket > 0) bracket-- }
    else if (paren === 0 && bracket === 0) {
      if (/[\s>+~]/.test(c)) return i
      if (c === ':' && (selector[i + 1] === ':' || LEGACY_PSEUDO_ELEMENT.test(selector.slice(i)))) return i
    }
  }
  return selector.length
}

/**
 * Inside `@scope (<root>)`, bare selectors implicitly become `:scope <selector>`, which skips the scoping root itself.
 * Adding a zero-specificity `:where(:scope)` twin to each selector's first compound matches `[data-part="..."]` roots
 * (React components and expanded non-element parts like `<tr>`) while the bare selector still matches descendants
 * (custom element hosts).
 */
function includeScopeRoot(selectorList: string): string {
  return splitSelectors(selectorList).flatMap(sel => {
    if (hasOwnScope(sel)) return [sel]
    const at = firstCompoundEnd(sel)
    return [`${sel.slice(0, at)}:where(:scope)${sel.slice(at)}`, sel]
  }).join(', ')
}

/** Finds the first top-level `{` in a CSS rule outside strings and comments. */
function firstOpenBrace(chunk: string): number {
  for (let i = 0; i < chunk.length; i++) {
    const c = chunk[i]!
    if (c === '\\') { i++; continue }
    if (c === '/' && chunk[i + 1] === '*') {
      const end = chunk.indexOf('*/', i + 2)
      i = end < 0 ? chunk.length - 1 : end + 1
      continue
    }
    if (c === '"' || c === "'") {
      for (i++; i < chunk.length; i++) {
        if (chunk[i] === '\\') i++
        else if (chunk[i] === c) break
      }
      continue
    }
    if (c === '{') return i
  }
  return -1
}

/** Rewrites style rules inside `@scope` (and nested conditional at-rules) to match both the scope root and its descendants. */
function scopeRule(chunk: string): string {
  const open = firstOpenBrace(chunk), close = chunk.lastIndexOf('}')
  if (open < 0 || close <= open) return chunk
  const head = chunk.slice(0, open).trimEnd(), body = chunk.slice(open + 1, close)
  const start = skipLeading(head), lead = head.slice(0, start), bare = head.slice(start)
  if (!bare) return chunk
  if (bare.startsWith('@')) {
    if (!GROUPING_AT.test(bare)) return chunk
    const inner = topLevelRules(body).map(scopeRule)
    if (!inner.length) return chunk
    return body.includes('\n') ? `${head} {\n${inner.map(s => indent(s, '  ')).join('\n')}\n}` : `${head} { ${inner.join(' ')} }`
  }
  return `${lead}${includeScopeRoot(bare)} {${body}}`
}

const indent = (text: string, by: string) => text.split('\n').map(line => (line ? `${by}${line}` : line)).join('\n')

/**
 * Wraps a part's style sheet in `@layer components` and (when `root` is given) `@scope (<root>)` so its rules
 * beat `@layer ground`, yield to unlayered page/site styles, and do not leak outside the component. Global
 * name-defining at-rules such as `@keyframes` and `@font-face` stay outside `@scope` so browsers parse them cleanly.
 */
export function scopeCss(css: string, root: string | undefined): string {
  const leading: string[] = [], statements: string[] = [], scoped: string[] = [], trailing: string[] = []
  for (const chunk of topLevelRules(ended(css))) {
    const head = chunk.replace(/^(?:\s|\/\*[^]*?\*\/)+/, '')
    if (!head) { trailing.push(chunk); continue }
    if (LEADING_GLOBAL.test(head)) leading.push(chunk)
    else if (GLOBAL_AT.test(head)) trailing.push(chunk)
    else if (LAYER_STATEMENT.test(head)) statements.push(chunk)
    else scoped.push(chunk)
  }
  const blocks: string[] = [...leading]
  if (statements.length || scoped.length) {
    blocks.push('@layer ground, components;')
    const inner = [
      ...statements.map(s => indent(s, '  ')),
      ...(scoped.length
        ? [root ? `  @scope (${root}) {\n${scoped.map(s => indent(scopeRule(s), '    ')).join('\n')}\n  }` : scoped.map(s => indent(s, '  ')).join('\n')]
        : []),
    ]
    blocks.push(`@layer components {\n${inner.join('\n')}\n}`)
  }
  blocks.push(...trailing)
  return blocks.length ? `${blocks.join('\n\n')}\n` : ''
}
