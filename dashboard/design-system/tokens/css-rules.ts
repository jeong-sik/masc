// A small reader for the dashboard stylesheets, used by the shape tests (chip, card, field).
//
// It reads style rules through @media, @supports, @layer and CSS nesting, keeps strings and
// parenthesised text whole, and names the element a selector draws. It is not a full CSS parser:
// it reads the plain CSS this dashboard writes, and css-rules.test.ts pins what it understands.

import { readdirSync, readFileSync } from 'node:fs'
import { join, relative } from 'node:path'

export interface Rule {
  readonly file: string
  readonly selector: string
  readonly declarations: readonly (readonly [string, string])[]
}

/** A value a shape property may take: the exact text, or a pattern for the whole value. */
export type Allowed = readonly (string | RegExp)[]

/** Shape properties and the values each may take. An empty list: the property never belongs. */
export type Shape = readonly (readonly [RegExp, Allowed])[]

export const tokenVar = (name: string): string => `var(--${name})`
export const NO_BORDER: Allowed = ['0', 'none']
export const BORDER_WIDTH_OR_STYLE = /^border(?:-(?:top|right|bottom|left|block|inline)(?:-(?:start|end))?)?(?:-width|-style)?$/
export const BORDER_RADIUS = /^border(?:-[a-z]+)*-radius$/
export const BORDER_COLOR = /^border(?:-[a-z]+)*-color$/

interface Frame {
  /** The full selectors this block's declarations apply to; null outside any style rule. */
  readonly selectors: readonly string[] | null
  readonly declarations: (readonly [string, string])[]
}

/** Splits on a separator that stands outside parentheses, brackets and quotes. */
export function splitTopLevel(text: string, separator: RegExp): string[] {
  const parts: string[] = []
  let depth = 0
  let quote = ''
  let part = ''
  for (const c of text) {
    if (quote) {
      if (c === quote) quote = ''
    } else if (c === '"' || c === "'") {
      quote = c
    } else if (c === '(' || c === '[') {
      depth++
    } else if (c === ')' || c === ']') {
      depth--
    } else if (depth === 0 && separator.test(c)) {
      parts.push(part)
      part = ''
      continue
    }
    part += c
  }
  parts.push(part)
  return parts.map((s) => s.trim()).filter(Boolean)
}

/** The style rules of a stylesheet: through @media, @supports, @layer and CSS nesting. */
export function rulesFromText(text: string, file: string): Rule[] {
  const rules: Rule[] = []
  const stack: Frame[] = []
  const open = (prelude: string): void => {
    const parent = stack.at(-1)?.selectors ?? null
    if (prelude.startsWith('@')) {
      stack.push({ selectors: parent, declarations: [] })
      return
    }
    const own = splitTopLevel(prelude, /,/)
    const selectors = parent === null
      ? own
      : parent.flatMap((p) => own.map((c) => (c.includes('&') ? c.replaceAll('&', p) : `${p} ${c}`)))
    stack.push({ selectors, declarations: [] })
  }
  const statement = (text: string): void => {
    const top = stack.at(-1)
    if (!text || text.startsWith('@') || !top || top.selectors === null) return
    const at = text.indexOf(':')
    if (at < 0) return
    top.declarations.push([text.slice(0, at).trim(), text.slice(at + 1).replace(/\s*!important$/, '').trim()])
  }
  const close = (): void => {
    const frame = stack.pop()
    if (frame?.selectors && frame.declarations.length > 0) {
      for (const selector of frame.selectors) rules.push({ file, selector, declarations: frame.declarations })
    }
  }
  const body = text.replace(/\/\*[\s\S]*?\*\//g, '')
  let buffer = ''
  let quote = ''
  let depth = 0
  for (const c of body) {
    if (quote) {
      if (c === quote) quote = ''
      buffer += c
    } else if (c === '"' || c === "'") {
      quote = c
      buffer += c
    } else if (c === '(') {
      depth++
      buffer += c
    } else if (c === ')') {
      depth--
      buffer += c
    } else if (depth > 0) {
      buffer += c
    } else if (c === '{') {
      open(buffer.trim())
      buffer = ''
    } else if (c === ';') {
      statement(buffer.trim())
      buffer = ''
    } else if (c === '}') {
      statement(buffer.trim())
      buffer = ''
      close()
    } else {
      buffer += c
    }
  }
  return rules
}

/** The classes of the element a selector draws: its last compound, without :not() and :has(). */
export function subjectClasses(selector: string): string[] {
  const compound = splitTopLevel(selector, /[\s>+~]/).at(-1) ?? ''
  if (compound.includes('::')) return []
  let bare = compound
  for (;;) {
    const at = bare.search(/:(?:not|has)\(/)
    if (at < 0) break
    let depth = 0
    let end = bare.indexOf('(', at)
    for (; end < bare.length; end++) {
      if (bare[end] === '(') depth++
      else if (bare[end] === ')' && --depth === 0) break
    }
    bare = bare.slice(0, at) + bare.slice(end + 1)
  }
  return [...bare.matchAll(/\.([a-z][a-z0-9_-]*)/g)].map((m) => m[1]!)
}

function allowedValues(shape: Shape, property: string): Allowed | null {
  for (const [pattern, values] of shape) if (pattern.test(property)) return values
  return null
}

function isAllowed(allowed: Allowed, value: string): boolean {
  return allowed.some((a) => (typeof a === 'string' ? a === value : a.test(value)))
}

/** Each declaration of a rule drawing one of `classes` whose shape value the shape does not allow. */
export function shapeViolations(rules: readonly Rule[], classes: readonly string[], shape: Shape): string[] {
  const violations: string[] = []
  for (const rule of rules) {
    if (!subjectClasses(rule.selector).some((name) => classes.includes(name))) continue
    for (const [property, value] of rule.declarations) {
      const allowed = allowedValues(shape, property)
      if (allowed !== null && !isAllowed(allowed, value)) violations.push(`${rule.file}: ${rule.selector} { ${property}: ${value} }`)
    }
  }
  return violations
}

/** The `--name` tokens a shape names in its exact values. */
export function shapeTokens(shape: Shape): string[] {
  return shape
    .flatMap(([, values]) => values)
    .flatMap((v) => (typeof v === 'string' ? [...v.matchAll(/var\(--([a-z0-9-]+)\)/g)].map((m) => m[1]!) : []))
}

/** Classes in `classes` that have no plain `.name { … }` rule setting `property` to `value`. */
export function missingBaseRules(rules: readonly Rule[], classes: readonly string[], property: string, value: string): string[] {
  return classes.filter((name) => !rules.some((rule) =>
    rule.selector === `.${name}` && rule.declarations.some(([p, v]) => p === property && v === value)))
}

/** Class names a pattern finds in any selector. The pattern's first group is the name. */
export function classNamesMatching(rules: readonly Rule[], pattern: RegExp): Set<string> {
  const found = new Set<string>()
  for (const rule of rules) for (const m of rule.selector.matchAll(pattern)) found.add(m[1]!)
  return found
}

function stylesheets(dir: string): string[] {
  return readdirSync(dir, { withFileTypes: true }).flatMap((entry) => {
    const path = join(dir, entry.name)
    if (entry.isDirectory()) return stylesheets(path)
    return entry.name.endsWith('.css') ? [path] : []
  })
}

/** The stylesheet of a Lanes look (SPEC 4.3). It is put into the shadow root of that look only, so no other screen wears it. */
const LOOK_STYLESHEET = /(?:^|\/)workspaces\/lanes\/looks\/([a-z-]+)\/\1\.css$/

/** Every style rule under `root` that reaches the page itself, each named by its path from `root`. */
export function stylesheetRules(root: string): Rule[] {
  return stylesheets(root).filter((file) => !LOOK_STYLESHEET.test(file)).flatMap((file) => rulesFromText(readFileSync(file, 'utf8'), relative(root, file)))
}
