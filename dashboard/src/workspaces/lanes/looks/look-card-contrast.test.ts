import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { describe, expect, it } from 'vitest'
import { LOOKS, type LookId } from '../../../flow-views/catalogue'
import { PICTURE_THEMES, THEMES } from '../../../lib/appearance-names'
import { FLOW_VIEW_IDS } from '../../../lib/flow-view-ids'
import { contrastRatio, type Rgb } from '../../../lib/srgb-contrast'
import { dressOf } from './look-picker'

type ColorScheme = 'light' | 'dark'
type Oklab = readonly [number, number, number]
interface RgbaColor {
  readonly oklab: Oklab
  readonly alpha: number
}

const LOOKS_DIR = __dirname
const lookFrameCss = readFileSync(resolve(LOOKS_DIR, 'look-frame.css'), 'utf8')
const lookCardCss = readFileSync(resolve(LOOKS_DIR, 'look-card.css'), 'utf8')

const CARD_CSS_FILE: Readonly<Record<LookId, string>> = {
  glass: 'cards/glass.css',
  cult: 'cards/cult.css',
  btop: 'cards/btop.css',
  machine: 'cards/machine.css',
  ink: 'cards/ink.css',
  news: 'cards/news.css',
  metro: 'cards/metro.css',
  stitch: 'cards/stitch.css',
  najeon: 'cards/najeon.css',
  city: 'cards/city.css',
  samguk: 'cards/samguk.css',
  lodge: 'cards/lodge.css',
  quiet: 'cards/ambient.css',
  dusk: 'cards/ambient.css',
  cloud: 'cards/cloud.css',
  carbon: 'cards/carbon.css',
}

function stripComments(css: string): string {
  return css.replace(/\/\*[\s\S]*?\*\//g, '')
}

interface RuleBlock {
  readonly selectors: readonly string[]
  readonly body: string
}

function parseTopLevelRules(css: string): readonly RuleBlock[] {
  const clean = stripComments(css)
  const rules: RuleBlock[] = []
  let i = 0
  while (i < clean.length) {
    while (i < clean.length && /\s/.test(clean[i]!)) i++
    if (i >= clean.length) break
    const brace = clean.indexOf('{', i)
    if (brace === -1) break
    const header = clean.slice(i, brace).trim()
    let depth = 1
    let j = brace + 1
    while (j < clean.length && depth > 0) {
      if (clean[j] === '{') depth++
      else if (clean[j] === '}') depth--
      j++
    }
    const body = clean.slice(brace + 1, j - 1)
    if (!header.startsWith('@')) {
      const selectors = splitTopLevel(header, ',').map((s) => s.trim()).filter(Boolean)
      rules.push({ selectors, body })
    }
    i = j
  }
  return rules
}

function splitTopLevel(text: string, sep: string): string[] {
  const parts: string[] = []
  let depth = 0
  let start = 0
  for (let i = 0; i < text.length; i++) {
    const ch = text[i]
    if (ch === '(' || ch === '[') depth++
    else if (ch === ')' || ch === ']') depth--
    else if (ch === sep && depth === 0) {
      parts.push(text.slice(start, i))
      start = i + 1
    }
  }
  parts.push(text.slice(start))
  return parts
}

function parseDecls(body: string): Readonly<Record<string, string>> {
  const out: Record<string, string> = {}
  for (const raw of splitTopLevel(body, ';')) {
    const colon = raw.indexOf(':')
    if (colon === -1) continue
    const prop = raw.slice(0, colon).trim()
    const val = raw.slice(colon + 1).trim()
    if (prop && val) out[prop] = val
  }
  return out
}

function collectMatchingDecls(css: string, predicate: (selector: string) => boolean): Record<string, string> {
  const out: Record<string, string> = {}
  for (const rule of parseTopLevelRules(css)) {
    if (rule.selectors.some(predicate)) {
      Object.assign(out, parseDecls(rule.body))
    }
  }
  return out
}

function srgbToLinear(c: number): number {
  return c <= 0.04045 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4
}

function linearToSrgb(c: number): number {
  const clamped = Math.max(0, Math.min(1, c))
  return clamped <= 0.0031308 ? 12.92 * clamped : 1.055 * clamped ** (1 / 2.4) - 0.055
}

function srgbToOklab([r, g, b]: Rgb): Oklab {
  const lr = srgbToLinear(r)
  const lg = srgbToLinear(g)
  const lb = srgbToLinear(b)
  const l = Math.cbrt(0.4122214708 * lr + 0.5363325363 * lg + 0.0514459929 * lb)
  const m = Math.cbrt(0.2119034982 * lr + 0.6806995451 * lg + 0.1073969566 * lb)
  const s = Math.cbrt(0.0883024619 * lr + 0.2817188376 * lg + 0.6299787005 * lb)
  return [
    0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
    1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
    0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s,
  ]
}

function oklabToSrgb([L, a, b]: Oklab): Rgb {
  const l_ = L + 0.3963377774 * a + 0.2158037573 * b
  const m_ = L - 0.1055613458 * a - 0.0638541728 * b
  const s_ = L - 0.0894841775 * a - 1.2914855480 * b
  const l = l_ ** 3
  const m = m_ ** 3
  const s = s_ ** 3
  return [
    linearToSrgb(4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s),
    linearToSrgb(-1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s),
    linearToSrgb(-0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s),
  ]
}

function oklchToOklab(L: number, C: number, hDeg: number): Oklab {
  const h = (hDeg * Math.PI) / 180
  return [L, C * Math.cos(h), C * Math.sin(h)]
}

function parseColorLiteral(raw: string): RgbaColor {
  const s = raw.trim()
  if (s === 'transparent') return { oklab: [0, 0, 0], alpha: 0 }
  if (s.startsWith('#')) {
    const h = s.slice(1)
    if (h.length === 6) {
      const r = Number.parseInt(h.slice(0, 2), 16) / 255
      const g = Number.parseInt(h.slice(2, 4), 16) / 255
      const b = Number.parseInt(h.slice(4, 6), 16) / 255
      return { oklab: srgbToOklab([r, g, b]), alpha: 1 }
    }
    if (h.length === 8) {
      const r = Number.parseInt(h.slice(0, 2), 16) / 255
      const g = Number.parseInt(h.slice(2, 4), 16) / 255
      const b = Number.parseInt(h.slice(4, 6), 16) / 255
      const a = Number.parseInt(h.slice(6, 8), 16) / 255
      return { oklab: srgbToOklab([r, g, b]), alpha: a }
    }
  }
  const oklch = /^oklch\(\s*([\d.]+%?)\s+([\d.]+)\s+([\d.]+)(?:\s*\/\s*([\d.]+))?\s*\)$/.exec(s)
  if (oklch?.[1] && oklch[2] && oklch[3]) {
    const L = oklch[1].endsWith('%') ? Number.parseFloat(oklch[1]) / 100 : Number(oklch[1])
    return {
      oklab: oklchToOklab(L, Number(oklch[2]), Number(oklch[3])),
      alpha: oklch[4] ? Number(oklch[4]) : 1,
    }
  }
  const rgb = /^rgb\(\s*(\d+)\s+(\d+)\s+(\d+)(?:\s*\/\s*([\d.]+))?\s*\)$/.exec(s)
  if (rgb?.[1] && rgb[2] && rgb[3]) {
    return {
      oklab: srgbToOklab([Number(rgb[1]) / 255, Number(rgb[2]) / 255, Number(rgb[3]) / 255]),
      alpha: rgb[4] ? Number(rgb[4]) : 1,
    }
  }
  throw new Error(`Unsupported color expression: ${raw}`)
}

function mixOklab(a: RgbaColor, pct: number, b: RgbaColor): RgbaColor {
  const p = pct / 100
  const q = 1 - p
  const alpha = p * a.alpha + q * b.alpha
  if (alpha <= 0) return { oklab: [0, 0, 0], alpha: 0 }
  return {
    oklab: [
      (p * a.alpha * a.oklab[0] + q * b.alpha * b.oklab[0]) / alpha,
      (p * a.alpha * a.oklab[1] + q * b.alpha * b.oklab[1]) / alpha,
      (p * a.alpha * a.oklab[2] + q * b.alpha * b.oklab[2]) / alpha,
    ],
    alpha,
  }
}

function compositeOver(fg: RgbaColor, bg: Rgb): Rgb {
  const fgRgb = oklabToSrgb(fg.oklab)
  const a = fg.alpha
  return [
    a * fgRgb[0] + (1 - a) * bg[0],
    a * fgRgb[1] + (1 - a) * bg[1],
    a * fgRgb[2] + (1 - a) * bg[2],
  ]
}

function resolveExpr(
  expr: string,
  tokens: Readonly<Record<string, string>>,
  scheme: ColorScheme,
  stack: ReadonlySet<string> = new Set(),
): RgbaColor {
  const trimmed = expr.trim()
  const varRef = /^var\((--[a-z0-9-]+)\)$/.exec(trimmed)
  if (varRef?.[1]) {
    const name = varRef[1]
    if (stack.has(name)) throw new Error(`Circular CSS variable: ${name}`)
    const next = tokens[name]
    if (next === undefined) throw new Error(`Missing card-local CSS variable: ${name}`)
    return resolveExpr(next, tokens, scheme, new Set([...stack, name]))
  }
  if (trimmed.startsWith('light-dark(') && trimmed.endsWith(')')) {
    const args = splitTopLevel(trimmed.slice('light-dark('.length, -1), ',')
    if (args.length !== 2) throw new Error(`Invalid light-dark(): ${trimmed}`)
    return resolveExpr(scheme === 'light' ? args[0]! : args[1]!, tokens, scheme, stack)
  }
  if (trimmed.startsWith('color-mix(') && trimmed.endsWith(')')) {
    const inner = trimmed.slice('color-mix('.length, -1)
    const args = splitTopLevel(inner, ',')
    if (args.length !== 3 || args[0]!.trim() !== 'in oklab') {
      throw new Error(`Expected color-mix(in oklab, ...), got: ${trimmed}`)
    }
    const first = args[1]!.trim()
    const pctMatch = /^(.*\S)\s+([\d.]+)%$/.exec(first)
    if (!pctMatch?.[1] || !pctMatch[2]) throw new Error(`Missing mix percentage in: ${trimmed}`)
    const c1 = resolveExpr(pctMatch[1], tokens, scheme, stack)
    const c2 = resolveExpr(args[2]!, tokens, scheme, stack)
    return mixOklab(c1, Number(pctMatch[2]), c2)
  }
  return parseColorLiteral(trimmed)
}

interface CardVariant {
  readonly label: string
  readonly lookId: LookId
  readonly kind?: 'ask' | 'flow-off'
  readonly surfaceOverride?: string
}

const CARD_VARIANTS: readonly CardVariant[] = [
  ...FLOW_VIEW_IDS.map((lookId) => ({ label: lookId, lookId })),
  { label: 'glass[data-kind="ask"]', lookId: 'glass', kind: 'ask' },
  { label: 'glass[data-kind="ask"] (darkest parchment stain)', lookId: 'glass', kind: 'ask', surfaceOverride: '#d4b681' },
  { label: 'ink[data-kind="ask"]', lookId: 'ink', kind: 'ask' },
  { label: 'machine[data-kind="ask"]', lookId: 'machine', kind: 'ask' },
  { label: 'machine[data-kind="flow"]:has(.lk-big[data-off])', lookId: 'machine', kind: 'flow-off' },
]

// Outer dashboard themes (dark, light, plus all 16 real styles/looks/*/theme.css
// token blocks) verify .lk-card isolates itself from every outer dashboard theme.
const OUTER_THEMES: ReadonlyArray<readonly [string, Readonly<Record<string, string>>]> = [
  ['dark', {
    '--bg-0': 'oklch(0.11 0.02 270)',
    '--bg-1': 'oklch(0.14 0.02 270)',
    '--bg-2': 'oklch(0.18 0.03 270)',
    '--fg-1': 'oklch(0.95 0.01 80)',
    '--fg-2': 'oklch(0.84 0.01 80)',
    '--fg-3': 'oklch(0.72 0.01 80)',
    '--input-placeholder': 'oklch(0.72 0.01 80)',
    '--input-border': 'oklch(0.28 0.02 270)',
    '--info-fg': 'oklch(0.80 0.11 228)',
    '--ok-fg': 'oklch(0.80 0.12 155)',
    '--warn-fg': 'oklch(0.85 0.135 90)',
    '--err-fg': 'oklch(0.79 0.145 20)',
    '--err': 'oklch(0.77 0.15 20)',
    '--brass-1': 'oklch(0.84 0.125 76)',
    '--stalled-fg': 'oklch(0.82 0.12 310)',
    '--button-ghost-bg-pressed': 'oklch(0.24 0.04 250)',
    '--button-ghost-fg': 'oklch(0.95 0.01 80)',
  }],
  ['light', {
    '--bg-0': 'oklch(0.98 0.005 90)',
    '--bg-1': 'oklch(0.96 0.005 90)',
    '--bg-2': 'oklch(0.92 0.005 90)',
    '--fg-1': 'oklch(0.20 0.01 90)',
    '--fg-2': 'oklch(0.32 0.01 90)',
    '--fg-3': 'oklch(0.42 0.01 90)',
    '--input-placeholder': 'oklch(0.42 0.01 90)',
    '--input-border': 'oklch(0.78 0.01 90)',
    '--info-fg': 'oklch(0.36 0.13 240)',
    '--ok-fg': 'oklch(0.34 0.11 154)',
    '--warn-fg': 'oklch(0.36 0.115 62)',
    '--err-fg': 'oklch(0.36 0.16 22)',
    '--err': 'oklch(0.38 0.16 22)',
    '--brass-1': 'oklch(0.35 0.12 72)',
    '--stalled-fg': 'oklch(0.35 0.13 305)',
    '--button-ghost-bg-pressed': 'oklch(0.88 0.03 250)',
    '--button-ghost-fg': 'oklch(0.20 0.01 90)',
  }],
  ...PICTURE_THEMES.map((id): readonly [string, Readonly<Record<string, string>>] => {
    const themeCss = readFileSync(resolve(LOOKS_DIR, `../../../styles/looks/${id}/theme.css`), 'utf8')
    return [`look:${id}`, collectMatchingDecls(themeCss, (s) => s === `:root[data-dashboard-look="${id}"]`)]
  }),
]

const frameCardBase = collectMatchingDecls(lookFrameCss, (s) => s === '.lk-card')
const sharedCardTokens = collectMatchingDecls(lookCardCss, (s) => s === '.lk-card')
const sharedLostColor = collectMatchingDecls(lookCardCss, (s) => s === '.lk-lost').color

function resolveCardContext(variant: CardVariant, outerTokens: Readonly<Record<string, string>>): {
  readonly scheme: ColorScheme
  readonly tokens: Readonly<Record<string, string>>
  readonly lostColor: string
} {
  const entry = LOOKS[variant.lookId]
  const dress = dressOf(entry, variant.lookId)
  const cardCss = readFileSync(resolve(LOOKS_DIR, CARD_CSS_FILE[variant.lookId]), 'utf8')
  const baseCardDecls = collectMatchingDecls(cardCss, (s) => s === '.lk-card')
  const askCardDecls = variant.kind === 'ask'
    ? collectMatchingDecls(cardCss, (s) => s === '.lk-card[data-kind="ask"]')
    : {}
  const flowOffDecls = variant.kind === 'flow-off'
    ? collectMatchingDecls(cardCss, (s) => s === '.lk-card[data-kind="flow"]:has(.lk-big[data-off])')
    : {}
  const cardLost = collectMatchingDecls(cardCss, (s) => s === '.lk-lost').color

  const merged: Record<string, string> = {
    ...outerTokens,
    '--lk-ground': entry.ground,
    '--lk-ink': entry.ink,
    '--lk-accent': entry.accent,
    ...frameCardBase,
    ...sharedCardTokens,
    ...baseCardDecls,
    ...askCardDecls,
    ...flowOffDecls,
  }
  if (variant.surfaceOverride) merged['--lk-card'] = variant.surfaceOverride

  const rawScheme = flowOffDecls['color-scheme'] ?? askCardDecls['color-scheme'] ?? baseCardDecls['color-scheme'] ?? dress.colorScheme
  if (rawScheme !== 'light' && rawScheme !== 'dark') {
    throw new Error(`Missing explicit color-scheme for ${variant.label} (got ${String(rawScheme)})`)
  }
  return {
    scheme: rawScheme,
    tokens: merged,
    lostColor: cardLost ?? sharedLostColor ?? 'var(--err-fg)',
  }
}

describe('Lanes picture card polarity isolation and WCAG 2.1 AA contrast', () => {
  it('assigns an explicit color-scheme to every look frame via dressOf', () => {
    for (const id of FLOW_VIEW_IDS) {
      const style = dressOf(LOOKS[id], id)
      expect(style.colorScheme, `${id} colorScheme`).toBe(THEMES[id].scheme)
    }
  })

  it('keeps all 19 card variants at >= 4.5:1 AA (and >= 3.0:1 input border) across all 18 outer dashboard themes', () => {
    for (const [outerName, outerTokens] of OUTER_THEMES) {
      for (const variant of CARD_VARIANTS) {
        const { scheme, tokens, lostColor } = resolveCardContext(variant, outerTokens)
        const tag = `${variant.label} [card=${scheme}, outer=${outerName}]`
        const toRgb = (expr: string, backdrop: Rgb): Rgb => compositeOver(resolveExpr(expr, tokens, scheme), backdrop)

        const cardBg = oklabToSrgb(resolveExpr('var(--bg-1)', tokens, scheme).oklab)
        const preBg = toRgb('var(--bg-0)', cardBg)
        const codeBg = toRgb('var(--bg-2)', cardBg)
        const touchBg = toRgb('var(--lk-touch)', cardBg)
        const fg1 = toRgb('var(--fg-1)', cardBg)
        const fg3 = toRgb('var(--fg-3)', cardBg)
        const placeholder = toRgb('var(--input-placeholder)', touchBg)

        const textPairs: ReadonlyArray<readonly [string, Rgb, Rgb]> = [
          ['body on card', fg1, cardBg],
          ['muted (--fg-3) on card', fg3, cardBg],
          ['placeholder on touch', placeholder, touchBg],
          ['inline code on --bg-2', toRgb('var(--fg-1)', codeBg), codeBg],
          ['pre code on --bg-0', toRgb('var(--fg-1)', preBg), preBg],
          ['.tok-cmt on --bg-0', toRgb('var(--fg-3)', preBg), preBg],
          ['.tok-kw (--brass-1) on --bg-0', toRgb('var(--brass-1)', preBg), preBg],
          ['.tok-str (--ok-fg) on --bg-0', toRgb('var(--ok-fg)', preBg), preBg],
          ['.tok-num (--warn-fg) on --bg-0', toRgb('var(--warn-fg)', preBg), preBg],
          ['.tok-type (--info-fg) on --bg-0', toRgb('var(--info-fg)', preBg), preBg],
          ['.tok-del (--err-fg) on --bg-0', toRgb('var(--err-fg)', preBg), preBg],
          ['link (--info-fg) on card', toRgb('var(--info-fg)', cardBg), cardBg],
          ['--ok-fg on card', toRgb('var(--ok-fg)', cardBg), cardBg],
          ['--warn-fg on card', toRgb('var(--warn-fg)', cardBg), cardBg],
          ['--err-fg on card', toRgb('var(--err-fg)', cardBg), cardBg],
          ['--brass-1 on card', toRgb('var(--brass-1)', cardBg), cardBg],
          ['--stalled-fg on card', toRgb('var(--stalled-fg)', cardBg), cardBg],
          ['--info-fg on --info-soft', toRgb('var(--info-fg)', cardBg), toRgb('var(--info-soft)', cardBg)],
          ['--ok-fg on --ok-soft', toRgb('var(--ok-fg)', cardBg), toRgb('var(--ok-soft)', cardBg)],
          ['--warn-fg on --warn-soft', toRgb('var(--warn-fg)', cardBg), toRgb('var(--warn-soft)', cardBg)],
          ['--err-fg on --err-soft', toRgb('var(--err-fg)', cardBg), toRgb('var(--err-soft)', cardBg)],
          ['--brass-fg on --brass-soft', toRgb('var(--brass-fg)', cardBg), toRgb('var(--brass-soft)', cardBg)],
          ['<mark> (--fg-1 on --warn-soft)', fg1, toRgb('var(--warn-soft)', cardBg)],
          ['.lk-lost on card', toRgb(lostColor, cardBg), cardBg],
          ['::selection on card', fg1, toRgb('color-mix(in oklab, var(--focus) 24%, transparent)', cardBg)],
          ['::selection on inline code', toRgb('var(--fg-1)', codeBg), toRgb('color-mix(in oklab, var(--focus) 24%, transparent)', codeBg)],
          ['.rich-code-seg-btn.is-active', preBg, toRgb('var(--brass-1)', cardBg)],
          ['--button-ghost-fg on --button-ghost-bg-pressed', toRgb('var(--button-ghost-fg)', cardBg), toRgb('var(--button-ghost-bg-pressed)', cardBg)],
        ]

        for (const [pair, fg, bg] of textPairs) {
          expect(contrastRatio(fg, bg), `${tag}: ${pair}`).toBeGreaterThanOrEqual(4.5)
        }

        const inputBorder = toRgb('var(--input-border)', cardBg)
        expect(contrastRatio(inputBorder, cardBg), `${tag}: --input-border on card`).toBeGreaterThanOrEqual(3.0)
      }
    }
  })

  it('keeps surface-invariant inline <code> >= 4.5:1 AA across all 23 dashboard themes x 3 surfaces and all 19 look-card variants', () => {
    const tokensCss = readFileSync(resolve(LOOKS_DIR, '../../../styles/tokens.generated.css'), 'utf8')
    const userPrefsCss = readFileSync(resolve(LOOKS_DIR, '../../../styles/user-prefs.css'), 'utf8')
    const primitivesCss = readFileSync(resolve(LOOKS_DIR, '../../../styles/primitives.css'), 'utf8')
    const inlineCodeDecls = collectMatchingDecls(primitivesCss, (s) => s === '.markdown-content :not(pre) > code')
    const inlineCodeBgExpr = inlineCodeDecls.background
    const inlineCodeFgExpr = inlineCodeDecls.color ?? 'var(--fg-1)'
    expect(inlineCodeBgExpr).toBeTruthy()

    const baseDark = collectMatchingDecls(tokensCss, (s) => s === ':root')
    const baseLight = { ...baseDark, ...collectMatchingDecls(tokensCss, (s) => s === '[data-theme="light"]') }
    const hcDark = { ...baseDark, ...collectMatchingDecls(tokensCss, (s) => s === ':root[data-contrast="high"]') }
    const hcLight = { ...baseLight, ...collectMatchingDecls(tokensCss, (s) => s === '[data-theme="light"][data-contrast="high"]') }

    const allDashboardThemes: ReadonlyArray<readonly [string, ColorScheme, Readonly<Record<string, string>>]> = [
      ['dark', 'dark', baseDark],
      ['light', 'light', baseLight],
      ['midnight', 'dark', { ...baseDark, ...collectMatchingDecls(userPrefsCss, (s) => s.includes('midnight')) }],
      ['ash', 'dark', { ...baseDark, ...collectMatchingDecls(userPrefsCss, (s) => s.includes('ash')) }],
      ['paper-sepia', 'light', { ...baseLight, ...collectMatchingDecls(userPrefsCss, (s) => s.includes('paper-sepia')) }],
      ['hc-dark', 'dark', hcDark],
      ['hc-light', 'light', hcLight],
      ...PICTURE_THEMES.map((id): readonly [string, ColorScheme, Readonly<Record<string, string>>] => {
        const scheme: ColorScheme = THEMES[id].scheme
        const themeCss = readFileSync(resolve(LOOKS_DIR, `../../../styles/looks/${id}/theme.css`), 'utf8')
        const base = scheme === 'light' ? baseLight : baseDark
        return [`look:${id}`, scheme, { ...base, ...collectMatchingDecls(themeCss, (s) => s === `:root[data-dashboard-look="${id}"]`) }]
      }),
    ]

    for (const [name, scheme, tokens] of allDashboardThemes) {
      for (const surface of ['--bg-1', '--bg-2', '--bg-3'] as const) {
        const parentBg = oklabToSrgb(resolveExpr(`var(${surface})`, tokens, scheme).oklab)
        const chipBg = compositeOver(resolveExpr(inlineCodeBgExpr!, tokens, scheme), parentBg)
        const chipFg = compositeOver(resolveExpr(inlineCodeFgExpr, tokens, scheme), chipBg)
        expect(contrastRatio(chipFg, chipBg), `${name} inline code on ${surface}`).toBeGreaterThanOrEqual(4.5)
      }
    }

    for (const variant of CARD_VARIANTS) {
      const { scheme, tokens } = resolveCardContext(variant, OUTER_THEMES[0]![1])
      const cardBg = oklabToSrgb(resolveExpr('var(--bg-1)', tokens, scheme).oklab)
      const chipBg = compositeOver(resolveExpr(inlineCodeBgExpr!, tokens, scheme), cardBg)
      const chipFg = compositeOver(resolveExpr(inlineCodeFgExpr, tokens, scheme), chipBg)
      expect(contrastRatio(chipFg, chipBg), `${variant.label} inline code on card`).toBeGreaterThanOrEqual(4.5)
    }
  })

  it('keeps world-live --wl-beacon at >= 3.0:1 UI contrast on all 6 light looks and scoped off light-surface root', () => {
    const tokensCss = readFileSync(resolve(LOOKS_DIR, '../../../styles/tokens.generated.css'), 'utf8')
    const liveWorldCss = readFileSync(resolve(LOOKS_DIR, '../../knowledge/world-live/live-world.css'), 'utf8')
    const baseDark = collectMatchingDecls(tokensCss, (s) => s === ':root')
    const baseLight = { ...baseDark, ...collectMatchingDecls(tokensCss, (s) => s === '[data-theme="light"]') }

    // `.wl-world[data-illustration]` must not override `--wl-beacon` at the root with a pale dark-only yellow.
    const rootIllusDecls = collectMatchingDecls(liveWorldCss, (s) => s === '.wl-world[data-illustration]')
    expect(rootIllusDecls['--wl-beacon']).toBeUndefined()

    const worldRootDecls = collectMatchingDecls(liveWorldCss, (s) => s === '.wl-world')
    const beaconExpr = worldRootDecls['--wl-beacon']
    expect(beaconExpr).toBeTruthy()

    const lightLooks = PICTURE_THEMES.filter((id) => THEMES[id].scheme === 'light')
    expect(lightLooks).toHaveLength(6)
    for (const id of lightLooks) {
      const themeCss = readFileSync(resolve(LOOKS_DIR, `../../../styles/looks/${id}/theme.css`), 'utf8')
      const tokens: Record<string, string> = {
        ...baseLight,
        ...collectMatchingDecls(themeCss, (s) => s === `:root[data-dashboard-look="${id}"]`),
      }
      // Standard brass accent maps --brass-1 to --theme-accent (user-prefs.css).
      if (tokens['--theme-accent']) tokens['--brass-1'] = tokens['--theme-accent']
      for (const surface of ['--bg-1', '--bg-2'] as const) {
        const bg = oklabToSrgb(resolveExpr(`var(${surface})`, tokens, 'light').oklab)
        const beacon = compositeOver(resolveExpr(beaconExpr!, tokens, 'light'), bg)
        expect(contrastRatio(beacon, bg), `world-live --wl-beacon on look:${id} ${surface}`).toBeGreaterThanOrEqual(3.0)
      }
    }
  })

  it('keeps Glass Parchment wax-seal .lk-press gradient stops at >= 4.5:1 AA against button text', () => {
    const glassCss = readFileSync(resolve(LOOKS_DIR, 'cards/glass.css'), 'utf8')
    const sealDecls = collectMatchingDecls(glassCss, (s) => s === '.lk-card[data-kind="ask"] .lk-press:not(:disabled)')
    expect(sealDecls.color).toBeTruthy()
    expect(sealDecls.background).toBeTruthy()

    const fg = oklabToSrgb(parseColorLiteral(sealDecls.color!).oklab)
    const stops = [...sealDecls.background!.matchAll(/oklch\([^)]+\)/g)].map((m) => m[0])
    expect(stops.length).toBeGreaterThanOrEqual(3)

    for (const stop of stops) {
      const bg = oklabToSrgb(parseColorLiteral(stop).oklab)
      expect(contrastRatio(fg, bg), `glass wax-seal .lk-press stop ${stop}`).toBeGreaterThanOrEqual(4.8)
    }
  })
})
