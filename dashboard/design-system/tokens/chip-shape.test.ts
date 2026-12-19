// One chip shape for the dashboard (design-system chip-* tokens).
//
// A chip draws its shape only from the chip tokens: its height, padding, corners, border and
// face. Classes still to move are listed in PENDING; a migration removes a name from PENDING
// and lowers PENDING_CEILING, and a new chip class starts drawn from the tokens.

import { readdirSync, readFileSync } from 'node:fs'
import { join, relative, resolve } from 'node:path'
import { describe, expect, it } from 'vitest'
import { source } from './source'

// Keeps every stylesheet on this file's module graph, so a CSS-only change
// selects this test under `vitest related`; the body reads the text from disk.
import.meta.glob('../../src/**/*.css', { eager: true })

/** Chip classes drawn from the chip tokens. */
const CHIPS: readonly string[] = ['kp-pill', 'pulse-pill', 'kp-status-label']

/** Chip classes that still draw their own shape. */
const PENDING: ReadonlySet<string> = new Set([
  'ap-badge', 'ap-fast-pill', 'ap-feedback-badge', 'ap-mobile-badge', 'ap-otab-badge', 'ap-pill',
  'ap-rail-badge', 'ap-subtab-badge', 'att-audio-badge', 'att-card-badge', 'att-chip',
  'chat-preview-tag', 'conn-oauth-keeper-chip', 'dpv-format-badge', 'hem-format-badge',
  'hst-badge', 'kb-chip', 'kgb-chip', 'kgb-member-pill', 'kn-badge', 'kn-chip', 'kn-doc-tab-badge',
  'kn-draft-export-chip', 'kn-react-pill', 'kn-status-pill', 'kp-addon-chip', 'kp-channel-chip',
  'kp-identity-chip', 'kp-queue-meta-pill', 'kp-queue-more-badge', 'kp-queue-next-tag',
  'kp-shared-badge', 'kp-turn-cache-pill', 'kpt-badge', 'kpt-filter-pill', 'kpt-turn-chip',
  'kst-badge', 'kst-exit-pill', 'kst-status-pill', 'ln-pill', 'masc-badge', 'masc-embed-badge',
  'mg-cat-chip', 'mg-node-badge', 'mg-node-tag', 'pb-cable-tag', 'pb-custom-badge', 'pb-flow-chip',
  'pb-goal-tag', 'pb-lock-tag', 'pb-more-chip', 'pb-pop-badge', 'pb-unsaved-tag', 'pb-wh-badge',
  'pb-wh-proto-chip', 'pb-wh-proto-tag', 'pb-wiz-tunnel-badge', 'pb-wt-pill', 'pb-wt-tag',
  'qo-meta-chip', 'qo-pill', 'qo-wchip', 'rack-wh-chip', 'rack-wh-pill', 'rich-code-badge',
  'rich-synth-badge', 'rp-chip', 'rt-cap-chip', 'sbx-pill', 'set-pill', 'storage-account-pill',
  'storage-keeper-chip', 'udiff-stat-badge', 'up-accent-chip', 'up-preview-chip',
  'uplot-brush-pill', 'uplot-zoom-pill', 'v2-sandbox-keeper-chip', 'v2-sync-pill', 'wk-badge',
  'wk-chip', 'wk-status-pill',
])
const PENDING_CEILING = 82

const chipVar = (name: string): string => `var(--${name})`
const NO_BORDER: readonly string[] = ['0', 'none']

/**
 * The shape properties and the only values a chip may give them. An empty list means the
 * property never belongs on a chip: a chip has no border to color, and the `font` shorthand
 * hides which face and size it sets.
 */
const SHAPE: readonly (readonly [RegExp, readonly string[]])[] = [
  [/^(?:(?:min-|max-)?(?:height|block-size)|line-height)$/, [chipVar('chip-h')]],
  [/^padding$/, ['0', `0 ${chipVar('chip-pad-x')}`]],
  [/^padding-(?:inline(?:-start|-end)?|left|right)$/, ['0', chipVar('chip-pad-x')]],
  [/^padding-(?:block(?:-start|-end)?|top|bottom)$/, ['0']],
  [/^border(?:-[a-z]+)*-radius$/, [chipVar('chip-radius')]],
  [/^border(?:-[a-z]+)*-color$/, []],
  [/^border(?:-(?:top|right|bottom|left|block|inline)(?:-(?:start|end))?)?(?:-width|-style)?$/, NO_BORDER],
  [/^font$/, []],
  [/^font-family$/, [chipVar('chip-font-family')]],
  [/^font-size$/, [chipVar('chip-font-size')]],
  [/^font-weight$/, [chipVar('chip-font-weight')]],
]

function allowedValues(property: string): readonly string[] | null {
  for (const [pattern, values] of SHAPE) if (pattern.test(property)) return values
  return null
}

interface Rule {
  readonly file: string
  readonly selector: string
  readonly declarations: readonly (readonly [string, string])[]
}

interface Frame {
  /** The full selectors this block's declarations apply to; null outside any style rule. */
  readonly selectors: readonly string[] | null
  readonly declarations: (readonly [string, string])[]
}

/** Splits on a separator that stands outside parentheses, brackets and quotes. */
function splitTopLevel(text: string, separator: RegExp): string[] {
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
  const styleOf = (): readonly string[] | null => stack.at(-1)?.selectors ?? null
  const open = (prelude: string): void => {
    const parent = styleOf()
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
function subjectClasses(selector: string): string[] {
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

function shapeViolations(rules: readonly Rule[]): string[] {
  const violations: string[] = []
  for (const rule of rules) {
    if (!subjectClasses(rule.selector).some((name) => CHIPS.includes(name))) continue
    for (const [property, value] of rule.declarations) {
      const allowed = allowedValues(property)
      if (allowed !== null && !allowed.includes(value)) violations.push(`${rule.file}: ${rule.selector} { ${property}: ${value} }`)
    }
  }
  return violations
}

const ROOT = resolve(process.cwd(), 'src')

function stylesheets(dir: string): string[] {
  return readdirSync(dir, { withFileTypes: true }).flatMap((entry) => {
    const path = join(dir, entry.name)
    if (entry.isDirectory()) return stylesheets(path)
    return entry.name.endsWith('.css') ? [path] : []
  })
}

const RULES: readonly Rule[] = stylesheets(ROOT).flatMap((file) => rulesFromText(readFileSync(file, 'utf8'), relative(ROOT, file)))

const CHIP_NAME = /\.((?:[a-z][a-z0-9-]*)?(?:pill|chip|badge|tag))(?![\w-])/g

describe('chip rule reader', () => {
  it('reads nesting, top-level statements, :has() and :is() lists, strings and !important', () => {
    const rules = rulesFromText(
      [
        '@import "x.css";',
        '.kp-pill { height: 30px; &:hover { border-radius: 4px } }',
        '.row > .kp-pill:has(> .icon) { padding: var(--chip-pad-x) }',
        ':is(.kp-pill, .x) { font-family: var(--font-mono) !important }',
        '.kp-pill::before { height: 6px; content: "{;}" }',
        '.kp-pill { background: url("data:image/svg+xml;utf8,<svg/>") }',
        '@media (width < 1px) { .a { .kp-pill { line-height: 1 } } }',
      ].join('\n'),
      'fixture.css',
    )
    expect(shapeViolations(rules)).toEqual([
      'fixture.css: .kp-pill:hover { border-radius: 4px }',
      'fixture.css: .kp-pill { height: 30px }',
      'fixture.css: .row > .kp-pill:has(> .icon) { padding: var(--chip-pad-x) }',
      'fixture.css: :is(.kp-pill, .x) { font-family: var(--font-mono) }',
      'fixture.css: .a .kp-pill { line-height: 1 }',
    ])
  })
})

describe('one chip shape (design-system chip-* tokens)', () => {
  it('names only chip tokens the design system defines', () => {
    const defined = new Set([...source.raw, ...source.semantic].map((t) => t.name))
    const named = SHAPE.flatMap(([, values]) => values).flatMap((v) => [...v.matchAll(/var\(--([a-z0-9-]+)\)/g)].map((m) => m[1]!))
    expect(named.filter((name) => !defined.has(name))).toEqual([])
  })

  it('draws every migrated chip only from the chip tokens', () => {
    expect(shapeViolations(RULES)).toEqual([])
  })

  it('gives every migrated chip a base rule of its own that takes the chip height and corners', () => {
    const missing = CHIPS.filter((name) => !RULES.some((rule) =>
      rule.selector === `.${name}`
      && rule.declarations.some(([property, value]) => property === 'height' && value === chipVar('chip-h'))
      && rule.declarations.some(([property, value]) => property === 'border-radius' && value === chipVar('chip-radius'))))
    expect(missing).toEqual([])
  })

  it('names every chip class in the stylesheets as migrated or pending, and pending only shrinks', () => {
    const found = new Set<string>()
    for (const rule of RULES) for (const m of rule.selector.matchAll(CHIP_NAME)) found.add(m[1]!)
    expect([...found].filter((name) => !CHIPS.includes(name) && !PENDING.has(name)).sort()).toEqual([])
    expect([...PENDING].filter((name) => !found.has(name)).sort()).toEqual([])
    expect(PENDING.size).toBeLessThanOrEqual(PENDING_CEILING)
  })
})
