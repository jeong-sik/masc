/**
 * MASC HTML Artifact Foundation Design System & Zero-JS Chart Preview Synthesizer.
 *
 * Bridges the active dashboard OKLCH theme tokens into sandboxed (`sandbox=""`)
 * HTML artifact previews via a low-precedence `@layer masc-foundation` stylesheet,
 * and synthesizes accessible inline `<svg>` previews for semantic
 * `<figure data-masc-chart="column|bar|line|pie">` data tables.
 *
 * Invariants:
 * - Zero network requests (`fetch`, `url(...)`, external fonts/CDNs are never emitted).
 * - Never mutates stored or copied artifact bytes (`doc.content` stays raw).
 * - The CSS and token defaults live in ./artifact-foundation/. The server's shared-link
 *   view (lib/server/server_artifact_foundation.ml) builds its stylesheet from the same files.
 * - Always preserves a leading `<!DOCTYPE html>\n` (or existing doctype + `\n`).
 * - Honors `<html data-masc-foundation="off">` opt-out without modification.
 * - Idempotent across repeated calls.
 */

import { htmlTemplateContents, keepLeadingNewlines } from './artifact-html-dom'
import FOUNDATION_TOKENS from './artifact-foundation/tokens.json'
import COMPONENT_CSS from './artifact-foundation/components.css?raw'
import ELEMENT_CSS from './artifact-foundation/elements.css?raw'
import FONT_CSS from './artifact-foundation/fonts.css?raw'

export type ArtifactColorScheme = 'dark' | 'light'

export interface ArtifactFoundationTheme {
  readonly colorScheme: ArtifactColorScheme
  readonly tokens: Readonly<Record<string, string>>
}

export type MascChartKind = 'column' | 'bar' | 'line' | 'pie'

export interface MascChartSeries {
  readonly name: string
  readonly values: readonly (number | null)[]
}

export interface MascChartData {
  readonly kind: MascChartKind
  readonly categoryHeader: string
  readonly categories: readonly string[]
  readonly series: readonly MascChartSeries[]
}

const FOUNDATION_STYLE_ATTR = 'data-masc-artifact-foundation'
const FOUNDATION_STYLE_VERSION = 'v1'
const SVG_NS = 'http://www.w3.org/2000/svg'

const DEFAULT_FONT_SANS = FOUNDATION_TOKENS.shared['--font-sans']
const DEFAULT_FONT_MONO = FOUNDATION_TOKENS.shared['--font-mono']

const DARK_DEFAULTS: Readonly<Record<string, string>> = { ...FOUNDATION_TOKENS.dark, ...FOUNDATION_TOKENS.shared }
const LIGHT_DEFAULTS: Readonly<Record<string, string>> = { ...FOUNDATION_TOKENS.light, ...FOUNDATION_TOKENS.shared }

const BRIDGED_TOKEN_KEYS: readonly string[] = Object.keys(DARK_DEFAULTS)

const MASC_SURFACE_COLOR_TOKEN_SET = new Set(
  BRIDGED_TOKEN_KEYS.filter(
    (key) =>
      !key.startsWith('--sp-') &&
      !key.startsWith('--radius-') &&
      key !== '--font-sans' &&
      key !== '--font-mono',
  ),
)

const LIGHT_THEME_PRESETS = new Set(['light', 'paper-sepia'])

const CHART_PALETTE: readonly string[] = [
  'var(--brass-1)',
  'var(--info)',
  'var(--ok)',
  'var(--stalled)',
  'var(--k-1)',
  'var(--k-2)',
  'var(--k-4)',
  'var(--k-6)',
  'var(--k-8)',
  'var(--k-9)',
  'var(--k-10)',
  'var(--k-12)',
]

const SYNTHESIZED_MASC_CLASSES = new Set([
  'masc-chart-wrap',
  'masc-chart-svg',
  'masc-chart-data',
  'masc-chart-legend',
])

const MASC_FALLBACK_LAYER_RE = /@layer\s+masc-fallback\b/i

const CSS_CUSTOM_PROP_DECL_RE = /(?:^|[;{\s])(--[a-zA-Z0-9_-]+)\s*:/g

const CSS_VAR_REF_RE = /(?:^|[^a-zA-Z0-9_-])var\(\s*(--[a-zA-Z0-9_-]+)\s*(?=[,)])/gi

const AUTHOR_COLOR_DECL_RE =
  /(?:^|[;{\s])(?:color|background(?:-color|-image)?|color-scheme)\s*:\s*([^;{}]+)/gi

const NEUTRAL_COLOR_CSS_KEYWORDS = new Set([
  'inherit',
  'currentcolor',
  'transparent',
  'initial',
  'unset',
  'revert',
  'revert-layer',
])

const DARK_SVG_TEXT_NAMED_COLORS = new Set(['black'])

const DARK_SVG_TEXT_HEX_COLORS = new Set([
  '#000',
  '#000000',
  '#111',
  '#111111',
  '#111827',
  '#0f172a',
  '#1e293b',
  '#1f2937',
  '#222',
  '#222222',
  '#333',
  '#333333',
])

const LIGHT_NAMED_COLORS = new Set([
  'white',
  'ivory',
  'snow',
  'linen',
  'beige',
  'whitesmoke',
  'ghostwhite',
  'aliceblue',
  'floralwhite',
  'seashell',
  'oldlace',
  'mintcream',
  'honeydew',
  'azure',
  'cornsilk',
  'lavender',
  'lightgray',
  'lightgrey',
  'silver',
  'gainsboro',
])

const RGB_FUNC_RE = /rgba?\(\s*([^)]+)\)/gi
const HEX_COLOR_RE = /#([0-9a-f]{3,8})\b/gi
const LIGHT_BG_STYLE_DECL_RE = /(?:^|;)\s*(?:background(?:-color)?|fill)\s*:\s*([^;]+)/gi
const SVG_BACKDROP_EXCLUDE_SELECTOR = 'defs, clipPath, mask, pattern, symbol'

function hasAuthorColorCss(css: string): boolean {
  AUTHOR_COLOR_DECL_RE.lastIndex = 0
  for (let match = AUTHOR_COLOR_DECL_RE.exec(css); match !== null; match = AUTHOR_COLOR_DECL_RE.exec(css)) {
    const value = (match[1] ?? '').replace(/!important\s*$/i, '').trim().toLowerCase()
    if (!value) continue
    const tokens = value.split(/\s+/)
    if (tokens.some((tok) => !NEUTRAL_COLOR_CSS_KEYWORDS.has(tok))) {
      return true
    }
  }
  return false
}

function parseRgbChannel(raw: string): number | null {
  const token = raw.trim()
  if (token.endsWith('%')) {
    const pct = Number.parseFloat(token.slice(0, -1))
    return Number.isFinite(pct) ? Math.max(0, Math.min(255, (pct / 100) * 255)) : null
  }
  const num = Number.parseFloat(token)
  return Number.isFinite(num) ? Math.max(0, Math.min(255, num)) : null
}

function parseRgbTuple(rawArgs: string): readonly [number, number, number, number] | null {
  const [colorPart, slashAlpha] = rawArgs.split('/')
  const parts = (colorPart ?? '').trim().split(/[\s,]+/).filter(Boolean)
  if (parts.length < 3) return null
  const r = parseRgbChannel(parts[0]!)
  const g = parseRgbChannel(parts[1]!)
  const b = parseRgbChannel(parts[2]!)
  if (r === null || g === null || b === null) return null
  let alpha = 1
  const rawAlpha = slashAlpha !== undefined ? slashAlpha.trim() : parts[3]
  if (rawAlpha !== undefined) {
    const parsed = rawAlpha.endsWith('%')
      ? Number.parseFloat(rawAlpha.slice(0, -1)) / 100
      : Number.parseFloat(rawAlpha)
    if (Number.isFinite(parsed)) alpha = parsed
  }
  return [r, g, b, alpha]
}

function parseHexTuple(hex: string): readonly [number, number, number, number] | null {
  if (hex.length === 3 || hex.length === 4) {
    const r = Number.parseInt(hex[0]! + hex[0]!, 16)
    const g = Number.parseInt(hex[1]! + hex[1]!, 16)
    const b = Number.parseInt(hex[2]! + hex[2]!, 16)
    const a = hex.length === 4 ? Number.parseInt(hex[3]! + hex[3]!, 16) / 255 : 1
    return [r, g, b, a]
  }
  if (hex.length === 6 || hex.length === 8) {
    const r = Number.parseInt(hex.slice(0, 2), 16)
    const g = Number.parseInt(hex.slice(2, 4), 16)
    const b = Number.parseInt(hex.slice(4, 6), 16)
    const a = hex.length === 8 ? Number.parseInt(hex.slice(6, 8), 16) / 255 : 1
    return [r, g, b, a]
  }
  return null
}

function isLightTuple(tuple: readonly [number, number, number, number]): boolean {
  const [r, g, b, a] = tuple
  if (a <= 0.2) return false
  return 0.2126 * r + 0.7152 * g + 0.0722 * b >= 160
}

function isLightColorValue(raw: string | null): boolean {
  if (!raw) return false
  const value = raw.replace(/!important\s*$/i, '').trim().toLowerCase()
  if (!value || NEUTRAL_COLOR_CSS_KEYWORDS.has(value) || value === 'none') return false

  HEX_COLOR_RE.lastIndex = 0
  for (let m = HEX_COLOR_RE.exec(value); m !== null; m = HEX_COLOR_RE.exec(value)) {
    const tuple = parseHexTuple(m[1]!)
    if (tuple && isLightTuple(tuple)) return true
  }

  RGB_FUNC_RE.lastIndex = 0
  for (let m = RGB_FUNC_RE.exec(value); m !== null; m = RGB_FUNC_RE.exec(value)) {
    const tuple = parseRgbTuple(m[1]!)
    if (tuple && isLightTuple(tuple)) return true
  }

  for (const tok of value.split(/[\s,()]+/)) {
    if (LIGHT_NAMED_COLORS.has(tok)) return true
  }
  return false
}

function isNearBlackSvgFill(raw: string | null): boolean {
  if (!raw) return false
  const normalized = raw.trim().toLowerCase()
  if (!normalized) return false
  if (DARK_SVG_TEXT_NAMED_COLORS.has(normalized)) return true
  if (DARK_SVG_TEXT_HEX_COLORS.has(normalized)) return true
  const rgbMatch = /^rgba?\(\s*([^)]+)\s*\)$/.exec(normalized)
  if (!rgbMatch) return false
  const tuple = parseRgbTuple(rgbMatch[1]!)
  if (!tuple) return false
  const [r, g, b, a] = tuple
  return a > 0.5 && Math.max(r, g, b) <= 60
}

function getInlineSvgLength(raw: string | null, axisSize: number): number | null {
  if (!raw) return null
  const trimmed = raw.trim().toLowerCase()
  if (trimmed.endsWith('%')) {
    const pct = Number.parseFloat(trimmed.slice(0, -1))
    return Number.isFinite(pct) && pct > 0 && axisSize > 0 ? (pct / 100) * axisSize : null
  }
  const num = Number.parseFloat(trimmed)
  return Number.isFinite(num) && num > 0 ? num : null
}

function readSvgCanvasSize(svg: Element): readonly [number, number] | null {
  const viewBox = svg.getAttribute('viewBox')
  if (viewBox) {
    const nums = viewBox.trim().split(/[\s,]+/).map(Number)
    if (nums.length === 4 && Number.isFinite(nums[2]) && Number.isFinite(nums[3]) && nums[2]! > 0 && nums[3]! > 0) {
      return [nums[2]!, nums[3]!]
    }
  }
  const width = getInlineSvgLength(svg.getAttribute('width'), 0)
  const height = getInlineSvgLength(svg.getAttribute('height'), 0)
  return width !== null && height !== null ? [width, height] : null
}

function hasLightInlineStyleBackground(el: Element): boolean {
  const style = el.getAttribute('style')
  if (!style) return false
  LIGHT_BG_STYLE_DECL_RE.lastIndex = 0
  for (let m = LIGHT_BG_STYLE_DECL_RE.exec(style); m !== null; m = LIGHT_BG_STYLE_DECL_RE.exec(style)) {
    if (isLightColorValue(m[1] ?? null)) return true
  }
  return false
}

function getInlineStyleProp(el: Element, propName: string): string | null {
  const style = el.getAttribute('style')
  if (!style) return null
  const lowerProp = propName.toLowerCase()
  for (const decl of style.split(';')) {
    const colon = decl.indexOf(':')
    if (colon === -1) continue
    if (decl.slice(0, colon).trim().toLowerCase() === lowerProp) {
      return decl.slice(colon + 1).trim()
    }
  }
  return null
}

function hasExplicitLightBackdrop(svg: Element): boolean {
  let cur: Element | null = svg
  while (cur) {
    if (isLightColorValue(cur.getAttribute('bgcolor'))) return true
    if (cur === svg && isLightColorValue(cur.getAttribute('fill'))) return true
    if (hasLightInlineStyleBackground(cur)) return true
    cur = cur.parentElement
  }

  const size = readSvgCanvasSize(svg)
  if (!size) return false
  const [vbW, vbH] = size
  const svgArea = vbW * vbH
  if (!(svgArea > 0)) return false

  for (const rect of svg.querySelectorAll('rect')) {
    if (rect.closest(SVG_BACKDROP_EXCLUDE_SELECTOR)) continue
    const w = getInlineSvgLength(rect.getAttribute('width'), vbW)
    const h = getInlineSvgLength(rect.getAttribute('height'), vbH)
    if (w === null || h === null) continue
    if ((w * h) / svgArea < 0.5) continue
    const fill = getInlineStyleProp(rect, 'fill') ?? rect.getAttribute('fill')
    if (isLightColorValue(fill)) return true
  }
  return false
}

function rescueDarkThemeSvgTextContrast(doc: Document): void {
  for (const svg of doc.querySelectorAll('svg')) {
    if (isInsideSynthesizedChart(svg)) continue
    if (hasExplicitLightBackdrop(svg)) continue
    for (const el of svg.querySelectorAll('text, tspan')) {
      if (isNearBlackSvgFill(el.getAttribute('fill'))) {
        el.setAttribute('fill', 'var(--fg-1)')
      }
    }
  }
}

const NON_HARDCODED_SVG_PAINT_VALUES = new Set([
  'none',
  'currentcolor',
  'transparent',
  'inherit',
  'context-fill',
  'context-stroke',
])

const PLAIN_NUMBER_RE = /^[+-]?(?:\d+\.?\d*|\.\d+)$/

const FORBIDDEN_CSS_TOKEN_RE = /url\s*\(|@import|expression\s*\(/i

/**
 * Sanitizes a computed CSS custom property value before interpolating into a `<style>` block.
 * Rejects CSS backslash escapes (`\`) and subresource triggers (`url(`, `@import`, `expression(`)
 * both before and after stripping comments/delimiters (`/*...*\/`, `;`, `{`, `}`, `</style`).
 */
function sanitizeCssTokenValue(raw: string): string | null {
  const collapsed = raw.replace(/[\r\n\t]+/g, ' ').trim()
  if (!collapsed) return null
  if (collapsed.includes('\\')) return null
  if (FORBIDDEN_CSS_TOKEN_RE.test(collapsed)) return null
  const stripped = collapsed
    .replace(/\/\*[\s\S]*?\*\//g, '')
    .replace(/\/\*|\*\//g, '')
    .replace(/<\/style/gi, '')
    .replace(/[;{}<>]/g, '')
    .trim()
  if (!stripped) return null
  if (FORBIDDEN_CSS_TOKEN_RE.test(stripped)) return null
  return stripped
}

function detectColorScheme(
  root: Element | null,
  computed: CSSStyleDeclaration | null,
): ArtifactColorScheme {
  const attrTheme = root?.getAttribute('data-theme')?.trim().toLowerCase() ?? ''
  if (attrTheme === 'light') return 'light'
  if (attrTheme === 'dark') return 'dark'

  const attrPreset = root?.getAttribute('data-theme-preset')?.trim().toLowerCase() ?? ''
  if (LIGHT_THEME_PRESETS.has(attrPreset)) return 'light'
  if (attrPreset === 'dark' || attrPreset === 'midnight' || attrPreset === 'ash') return 'dark'

  const cs = computed?.getPropertyValue('color-scheme').trim().toLowerCase() ?? ''
  if (cs === 'light' || cs.startsWith('light ')) return 'light'
  return 'dark'
}

function resolveFontPrefValue(
  rawPref: string | null,
  baseSans: string,
  baseMono: string,
  selfVarName: '--font-sans' | '--font-mono',
): string | null {
  if (!rawPref) return null
  const normalized = rawPref.trim()
  if (!normalized) return null
  if (/^var\(\s*--font-sans\s*\)$/.test(normalized)) return baseSans
  if (/^var\(\s*--font-mono\s*\)$/.test(normalized)) return baseMono
  if (normalized.includes(`var(${selfVarName})`)) return null
  return normalized
}

export function readArtifactFoundationTheme(root?: Element | null): ArtifactFoundationTheme {
  const target = root !== undefined
    ? root
    : (typeof document !== 'undefined' ? document.documentElement : null)
  const computed = target && typeof window !== 'undefined' && typeof window.getComputedStyle === 'function'
    ? window.getComputedStyle(target)
    : null

  const colorScheme = detectColorScheme(target, computed)
  const defaults = colorScheme === 'light' ? LIGHT_DEFAULTS : DARK_DEFAULTS
  const tokens: Record<string, string> = {}

  for (const key of BRIDGED_TOKEN_KEYS) {
    const raw = computed ? computed.getPropertyValue(key) : ''
    const clean = sanitizeCssTokenValue(raw)
    tokens[key] = clean ?? defaults[key]!
  }

  if (computed) {
    const baseSans = tokens['--font-sans'] ?? DEFAULT_FONT_SANS
    const baseMono = tokens['--font-mono'] ?? DEFAULT_FONT_MONO
    const uiFontRaw = sanitizeCssTokenValue(computed.getPropertyValue('--ui-font-family'))
    const codeFontRaw = sanitizeCssTokenValue(computed.getPropertyValue('--code-font-family'))
    const resolvedSans = resolveFontPrefValue(uiFontRaw, baseSans, baseMono, '--font-sans')
    const resolvedMono = resolveFontPrefValue(codeFontRaw, baseSans, baseMono, '--font-mono')
    if (resolvedSans) tokens['--font-sans'] = resolvedSans
    if (resolvedMono) tokens['--font-mono'] = resolvedMono
  }

  return { colorScheme, tokens }
}

function stripCssComments(css: string): string {
  return css.replace(/\/\*[\s\S]*?\*\//g, '')
}

function isInsideSynthesizedChart(el: Element): boolean {
  return el.closest('.masc-chart-wrap, [data-masc-chart-preview]') !== null
}

function hasAuthorMascClass(doc: Document): boolean {
  const candidates = doc.querySelectorAll('[class]')
  for (const el of candidates) {
    if (isInsideSynthesizedChart(el)) continue
    const rawClass = el.getAttribute('class')
    if (!rawClass) continue
    const tokens = rawClass.trim().split(/\s+/)
    for (const token of tokens) {
      if (token.startsWith('masc-') && !SYNTHESIZED_MASC_CLASSES.has(token)) {
        return true
      }
    }
  }
  return false
}

function isHardcodedSvgPaint(raw: string | null): boolean {
  if (raw === null) return false
  const normalized = raw.trim().toLowerCase()
  if (!normalized) return false
  if (NON_HARDCODED_SVG_PAINT_VALUES.has(normalized)) return false
  if (normalized.startsWith('var(') || /^url\(\s*#/.test(normalized)) return false
  return true
}

function hasAuthorSvgHardcodedColor(doc: Document): boolean {
  for (const svg of doc.querySelectorAll('svg')) {
    if (isInsideSynthesizedChart(svg)) continue
    if (
      isHardcodedSvgPaint(svg.getAttribute('fill')) ||
      isHardcodedSvgPaint(svg.getAttribute('stroke'))
    ) {
      return true
    }
    for (const el of svg.querySelectorAll('[fill], [stroke]')) {
      if (isInsideSynthesizedChart(el)) continue
      if (
        isHardcodedSvgPaint(el.getAttribute('fill')) ||
        isHardcodedSvgPaint(el.getAttribute('stroke'))
      ) {
        return true
      }
    }
  }
  return false
}

function hasUndeclaredMascTokenRef(authorCssChunks: readonly string[]): boolean {
  const declaredCustomProps = new Set<string>()
  for (const css of authorCssChunks) {
    CSS_CUSTOM_PROP_DECL_RE.lastIndex = 0
    for (let match = CSS_CUSTOM_PROP_DECL_RE.exec(css); match !== null; match = CSS_CUSTOM_PROP_DECL_RE.exec(css)) {
      if (match[1]) declaredCustomProps.add(match[1])
    }
  }

  for (const css of authorCssChunks) {
    CSS_VAR_REF_RE.lastIndex = 0
    for (let match = CSS_VAR_REF_RE.exec(css); match !== null; match = CSS_VAR_REF_RE.exec(css)) {
      const name = match[1]
      if (name && MASC_SURFACE_COLOR_TOKEN_SET.has(name) && !declaredCustomProps.has(name)) {
        return true
      }
    }
  }

  return false
}

function hasAuthorColorStyling(doc: Document, authorCssChunks: readonly string[]): boolean {
  for (const linkEl of doc.querySelectorAll('link[rel]')) {
    const relTokens = (linkEl.getAttribute('rel') ?? '').trim().toLowerCase().split(/\s+/)
    if (relTokens.includes('stylesheet')) {
      return true
    }
  }

  if (doc.querySelector('[bgcolor], [text], font[color], [link], [vlink], [alink]') !== null) {
    return true
  }

  for (const css of authorCssChunks) {
    if (hasAuthorColorCss(css)) {
      return true
    }
  }

  return hasAuthorSvgHardcodedColor(doc)
}

function shouldApplyFoundationElementTheme(doc: Document): boolean {
  const htmlEl = doc.documentElement
  const optAttr = htmlEl?.getAttribute('data-masc-foundation')?.trim().toLowerCase() ?? ''
  if (optAttr === 'on' || optAttr === 'theme') {
    return true
  }

  if (hasAuthorMascClass(doc)) {
    return true
  }

  const authorStyleChunks: string[] = []
  for (const styleEl of doc.querySelectorAll('style')) {
    if (styleEl.hasAttribute(FOUNDATION_STYLE_ATTR)) continue
    const stripped = stripCssComments(styleEl.textContent ?? '')
    if (stripped) authorStyleChunks.push(stripped)
  }

  for (const css of authorStyleChunks) {
    if (MASC_FALLBACK_LAYER_RE.test(css)) {
      return true
    }
  }

  const authorCssChunks: string[] = [...authorStyleChunks]
  for (const styledEl of doc.querySelectorAll('[style]')) {
    if (isInsideSynthesizedChart(styledEl)) continue
    const stripped = stripCssComments(styledEl.getAttribute('style') ?? '')
    if (stripped) authorCssChunks.push(stripped)
  }

  if (hasUndeclaredMascTokenRef(authorCssChunks)) {
    return true
  }

  return !hasAuthorColorStyling(doc, authorCssChunks)
}

function indentCss(css: string): string {
  return css.trimEnd().split('\n').map((line) => (line ? `  ${line}` : line)).join('\n')
}

/**
 * Tokens on :root, then the element rules (or only the fonts when the author's own colours
 * are kept), then the primitives, all in the low-priority masc-foundation layer.
 */
function buildFoundationStylesheet(
  theme: ArtifactFoundationTheme,
  applyElementTheme: boolean,
): string {
  const fallbackMap = theme.colorScheme === 'light' ? LIGHT_DEFAULTS : DARK_DEFAULTS
  const rootDecls = applyElementTheme
    ? [
        `color-scheme: ${theme.colorScheme};`,
        ...BRIDGED_TOKEN_KEYS.map((key) => `${key}: ${theme.tokens[key] ?? fallbackMap[key]};`),
      ]
    : BRIDGED_TOKEN_KEYS.map((key) => {
        const val =
          key === '--font-sans' || key === '--font-mono'
            ? (theme.tokens[key] ?? LIGHT_DEFAULTS[key])
            : LIGHT_DEFAULTS[key]
        return `${key}: ${val};`
      })

  return `@layer masc-fallback, masc-foundation;

@layer masc-foundation {
  :root {
${rootDecls.map((decl) => `    ${decl}`).join('\n')}
  }

${indentCss(applyElementTheme ? ELEMENT_CSS : FONT_CSS)}

${indentCss(COMPONENT_CSS)}
}`
}

function parseMascChartKind(raw: string | null): MascChartKind | null {
  switch (raw?.trim().toLowerCase()) {
    case 'column':
      return 'column'
    case 'bar':
      return 'bar'
    case 'line':
      return 'line'
    case 'pie':
      return 'pie'
    default:
      return null
  }
}

function hasMergedSpan(cell: Element): boolean {
  const rsAttr = cell.getAttribute('rowspan')
  if (rsAttr !== null) {
    const rs = Number.parseInt(rsAttr, 10)
    if (!Number.isFinite(rs) || rs !== 1) return true
  }
  const csAttr = cell.getAttribute('colspan')
  if (csAttr !== null) {
    const cs = Number.parseInt(csAttr, 10)
    if (!Number.isFinite(cs) || cs !== 1) return true
  }
  const tableCell = cell as HTMLTableCellElement
  if (typeof tableCell.rowSpan === 'number' && tableCell.rowSpan > 1) return true
  if (typeof tableCell.colSpan === 'number' && tableCell.colSpan > 1) return true
  return false
}

function getDirectTableRows(table: HTMLTableElement): HTMLTableRowElement[] {
  const rows: HTMLTableRowElement[] = []
  for (const child of Array.from(table.children)) {
    const tag = child.tagName.toUpperCase()
    if (tag === 'TR') {
      rows.push(child as HTMLTableRowElement)
    } else if (tag === 'THEAD' || tag === 'TBODY' || tag === 'TFOOT') {
      for (const sectionChild of Array.from(child.children)) {
        if (sectionChild.tagName.toUpperCase() === 'TR') {
          rows.push(sectionChild as HTMLTableRowElement)
        }
      }
    }
  }
  return rows
}

function getRowCells(row: HTMLTableRowElement): HTMLTableCellElement[] {
  return Array.from(row.children).filter((el): el is HTMLTableCellElement => {
    const tag = el.tagName.toUpperCase()
    return tag === 'TH' || tag === 'TD'
  })
}

export function parseMascChartTable(
  table: HTMLTableElement,
  kind: MascChartKind,
): MascChartData | null {
  const rows = getDirectTableRows(table)
  if (rows.length < 2) return null

  const headerCells = getRowCells(rows[0]!)
  if (headerCells.length < 2) return null
  if (headerCells.some(hasMergedSpan)) return null

  const categoryHeader = headerCells[0]!.textContent?.trim() ?? ''
  if (!categoryHeader) return null

  const seriesCount = headerCells.length - 1
  if (kind === 'pie' && seriesCount !== 1) return null

  const seriesNames: string[] = []
  for (let i = 1; i < headerCells.length; i += 1) {
    const name = headerCells[i]!.textContent?.trim() ?? ''
    if (!name) return null
    seriesNames.push(name)
  }

  const categories: string[] = []
  const columns: Array<Array<number | null>> = seriesNames.map(() => [])
  let nonNullCount = 0

  for (let r = 1; r < rows.length; r += 1) {
    const cells = getRowCells(rows[r]!)
    if (cells.length !== headerCells.length) return null
    if (cells.some(hasMergedSpan)) return null

    const category = cells[0]!.textContent?.trim() ?? ''
    if (!category) return null
    categories.push(category)

    for (let s = 0; s < seriesCount; s += 1) {
      const raw = cells[s + 1]!.textContent?.trim() ?? ''
      if (raw === '') {
        columns[s]!.push(null)
        continue
      }
      if (!PLAIN_NUMBER_RE.test(raw)) return null
      const parsed = Number(raw)
      if (!Number.isFinite(parsed)) return null
      columns[s]!.push(parsed)
      nonNullCount += 1
    }
  }

  if (categories.length === 0 || nonNullCount === 0) return null

  if (kind === 'pie') {
    const pieValues = columns[0]!
    let sum = 0
    for (const v of pieValues) {
      if (v === null) continue
      if (v < 0) return null
      sum += v
    }
    if (sum <= 0) return null
  }

  return {
    kind,
    categoryHeader,
    categories,
    series: seriesNames.map((name, idx) => ({
      name,
      values: columns[idx]!,
    })),
  }
}

function createSvgEl(
  doc: Document,
  tag: string,
  attrs: Readonly<Record<string, string | number>> = {},
  text?: string,
): SVGElement {
  const el = doc.createElementNS(SVG_NS, tag)
  for (const [k, v] of Object.entries(attrs)) {
    el.setAttribute(k, String(v))
  }
  if (text !== undefined) {
    el.textContent = text
  }
  return el
}

function appendTitle(doc: Document, parent: SVGElement, text: string): void {
  parent.appendChild(createSvgEl(doc, 'title', {}, text))
}

function trimTrailingZeros(s: string): string {
  return s.replace(/\.0+$|(\.\d*[1-9])0+$/, '$1')
}

function addThousandsCommas(numStr: string): string {
  const dotIdx = numStr.indexOf('.')
  if (dotIdx === -1) {
    return numStr.replace(/\B(?=(\d{3})+(?!\d))/g, ',')
  }
  const intPart = numStr.slice(0, dotIdx).replace(/\B(?=(\d{3})+(?!\d))/g, ',')
  return `${intPart}${numStr.slice(dotIdx)}`
}

function normalizeFormattedNumber(formatted: string): string {
  if (/^-0+(?:,0+)*(?:\.0+)?(?:[KMB]|e[+-]?\d+)?$/i.test(formatted)) {
    return '0'
  }
  return formatted
}

function decimalPlacesForStep(step: number): number {
  if (!Number.isFinite(step) || step <= 0) return 0
  const cleaned = Number(step.toPrecision(6))
  if (cleaned >= 1 && Number.isInteger(cleaned)) return 0
  const expStr = cleaned.toExponential()
  const match = expStr.match(/^(\d)(?:\.(\d+))?e([+-]\d+)$/)
  if (!match) return Math.max(0, Math.ceil(-Math.log10(step) - 1e-9))
  const fracLen = match[2] ? match[2].length : 0
  const exp = Number.parseInt(match[3]!, 10)
  return Math.max(0, fracLen - exp)
}

function formatAxisTickNumber(value: number, step: number): string {
  if (!Number.isFinite(value)) return String(value)
  if (value === 0 || Object.is(value, -0)) return '0'
  const abs = Math.abs(value)
  const sign = value < 0 ? '-' : ''
  const safeStep = Number.isFinite(step) && step > 0 ? step : 0

  if (abs >= 10_000 && safeStep > 0) {
    const [unit, suffix] =
      abs >= 1_000_000_000
        ? ([1_000_000_000, 'B'] as const)
        : abs >= 1_000_000
          ? ([1_000_000, 'M'] as const)
          : ([1_000, 'K'] as const)
    const unitDecimals = decimalPlacesForStep(safeStep / unit)
    if (unitDecimals <= 2) {
      return normalizeFormattedNumber(
        `${sign}${trimTrailingZeros((abs / unit).toFixed(unitDecimals))}${suffix}`,
      )
    }
  }

  if (safeStep > 0 && safeStep < 1e-6) {
    return normalizeFormattedNumber(value.toExponential(2).replace(/\.?0+e/, 'e'))
  }

  const decimals =
    safeStep > 0
      ? Math.min(8, decimalPlacesForStep(safeStep))
      : Number.isInteger(value)
        ? 0
        : abs >= 100
          ? 1
          : 2
  const fixed = trimTrailingZeros(abs.toFixed(decimals))
  const grouped = abs >= 10_000 ? addThousandsCommas(fixed) : fixed
  return normalizeFormattedNumber(`${sign}${grouped}`)
}

function formatAxisTicks(ticks: readonly number[], step: number): readonly string[] {
  const labels = ticks.map((t) => formatAxisTickNumber(t, step))
  const distinctTicks = new Set(ticks.map((t) => (t === 0 ? 0 : t))).size
  if (new Set(labels).size >= distinctTicks) {
    return labels
  }
  return ticks.map((t) => {
    if (!Number.isFinite(t)) return String(t)
    if (t === 0 || Object.is(t, -0)) return '0'
    const abs = Math.abs(t)
    const sign = t < 0 ? '-' : ''
    if (abs < 1e-6) {
      return normalizeFormattedNumber(t.toExponential(4).replace(/\.?0+e/, 'e'))
    }
    const exact = String(Number(abs.toPrecision(10)))
    return normalizeFormattedNumber(`${sign}${abs >= 10_000 ? addThousandsCommas(exact) : exact}`)
  })
}

function formatDataValueNumber(value: number, step?: number): string {
  if (!Number.isFinite(value)) return String(value)
  if (value === 0 || Object.is(value, -0)) return '0'
  const abs = Math.abs(value)
  const sign = value < 0 ? '-' : ''
  const safeStep = step !== undefined && Number.isFinite(step) && step > 0 ? step : 0

  if (abs >= 10_000) {
    const [unit, suffix] =
      abs >= 1_000_000_000
        ? ([1_000_000_000, 'B'] as const)
        : abs >= 1_000_000
          ? ([1_000_000, 'M'] as const)
          : ([1_000, 'K'] as const)
    if (safeStep > 0) {
      const unitDecimals = decimalPlacesForStep(safeStep / unit)
      if (unitDecimals <= 2) {
        const dec = Math.min(2, Math.max(1, unitDecimals))
        return normalizeFormattedNumber(
          `${sign}${trimTrailingZeros((abs / unit).toFixed(dec))}${suffix}`,
        )
      }
      const exactDecimals = Math.min(6, decimalPlacesForStep(safeStep))
      const fixed = trimTrailingZeros(abs.toFixed(exactDecimals))
      return normalizeFormattedNumber(`${sign}${addThousandsCommas(fixed)}`)
    }
    return normalizeFormattedNumber(
      `${sign}${trimTrailingZeros((abs / unit).toFixed(1))}${suffix}`,
    )
  }

  if (Number.isInteger(value)) {
    return normalizeFormattedNumber(`${sign}${Math.trunc(abs)}`)
  }

  if (abs < 1e-6) {
    return normalizeFormattedNumber(value.toExponential(2).replace(/\.?0+e/, 'e'))
  }

  const stepDecimals = safeStep > 0 ? decimalPlacesForStep(safeStep) : 0
  if (abs < 0.01) {
    const leadingZeros = Math.max(0, Math.floor(-Math.log10(abs)))
    const decimals = Math.min(8, Math.max(stepDecimals, leadingZeros + 3))
    return normalizeFormattedNumber(`${sign}${trimTrailingZeros(abs.toFixed(decimals))}`)
  }

  if (abs >= 100) {
    const decimals = Math.min(4, Math.max(1, stepDecimals))
    return normalizeFormattedNumber(`${sign}${trimTrailingZeros(abs.toFixed(decimals))}`)
  }

  const decimals = Math.min(6, Math.max(2, stepDecimals))
  return normalizeFormattedNumber(`${sign}${trimTrailingZeros(abs.toFixed(decimals))}`)
}

function isWideCodePoint(cp: number): boolean {
  return (
    (cp >= 0x1100 && cp <= 0x115f) ||
    (cp >= 0x2e80 && cp <= 0xa4cf) ||
    (cp >= 0xac00 && cp <= 0xd7a3) ||
    (cp >= 0xf900 && cp <= 0xfaff) ||
    (cp >= 0xfe10 && cp <= 0xfe6f) ||
    (cp >= 0xff01 && cp <= 0xff60) ||
    (cp >= 0xffe0 && cp <= 0xffe6) ||
    (cp >= 0x20000 && cp <= 0x2fffd) ||
    (cp >= 0x30000 && cp <= 0x3fffd)
  )
}

function visualWidthUnits(text: string): number {
  let units = 0
  for (const ch of text) {
    const cp = ch.codePointAt(0) ?? 0
    units += isWideCodePoint(cp) ? 2 : 1
  }
  return units
}

function estimateTextWidthPx(text: string, fontSize: number): number {
  let px = 0
  for (const ch of text) {
    const cp = ch.codePointAt(0) ?? 0
    if (isWideCodePoint(cp)) {
      px += fontSize * 1.02
    } else if (ch === ' ' || ch === '.' || ch === ',' || ch === ':' || ch === 'i' || ch === 'l') {
      px += fontSize * 0.36
    } else {
      px += fontSize * 0.66
    }
  }
  return px
}

function truncateToVisualWidth(text: string, maxUnits: number): string {
  const budget = Math.max(2, maxUnits)
  if (visualWidthUnits(text) <= budget) return text
  const limit = Math.max(1, budget - 1)
  let units = 0
  let out = ''
  for (const ch of text) {
    const w = isWideCodePoint(ch.codePointAt(0) ?? 0) ? 2 : 1
    if (units + w > limit) break
    out += ch
    units += w
  }
  return `${out || Array.from(text)[0]!}…`
}

interface AxisScale {
  readonly min: number
  readonly max: number
  readonly step: number
  readonly ticks: readonly number[]
}

function computeNiceScale(rawMin: number, rawMax: number, includeZero: boolean, targetTicks = 4): AxisScale {
  let lo = includeZero ? Math.min(0, rawMin) : rawMin
  let hi = includeZero ? Math.max(0, rawMax) : rawMax

  if (lo === hi) {
    if (lo === 0) {
      hi = 1
    } else if (lo > 0) {
      lo = includeZero ? 0 : lo * 0.8
      hi = hi * 1.2
    } else {
      lo = lo * 1.2
      hi = includeZero ? 0 : hi * 0.8
    }
  }

  const range = hi - lo
  const roughStep = range / Math.max(1, targetTicks)
  const magnitude = Math.pow(10, Math.floor(Math.log10(roughStep)))
  const residual = roughStep / magnitude
  const niceFactor = residual <= 1 ? 1 : residual <= 2 ? 2 : residual <= 2.5 ? 2.5 : residual <= 5 ? 5 : 10
  const step = Number((niceFactor * magnitude).toPrecision(10))

  const niceMin = Math.floor(lo / step) * step
  const niceMax = Math.ceil(hi / step) * step
  const ticks: number[] = []
  const count = Math.min(12, Math.round((niceMax - niceMin) / step))
  for (let i = 0; i <= count; i += 1) {
    const val = niceMin + i * step
    ticks.push(Math.abs(val) < step * 1e-9 ? 0 : Number(val.toPrecision(10)))
  }
  const cleanMin = Math.abs(niceMin) < step * 1e-9 ? 0 : Number(niceMin.toPrecision(10))
  const cleanMax = Math.abs(niceMax) < step * 1e-9 ? 0 : Number(niceMax.toPrecision(10))
  return { min: cleanMin, max: cleanMax, step, ticks }
}

function seriesColor(index: number): string {
  return CHART_PALETTE[index % CHART_PALETTE.length]!
}

interface LegendItemLayout {
  readonly index: number
  readonly name: string
  readonly label: string
  readonly x: number
  readonly row: number
}

interface SeriesLegendLayout {
  readonly items: readonly LegendItemLayout[]
  readonly rowCount: number
  readonly height: number
}

const LEGEND_ROW_STEP = 18

function layoutSeriesLegend(
  series: readonly MascChartSeries[],
  xStart: number,
  maxX = 620,
): SeriesLegendLayout {
  if (series.length <= 1) {
    return { items: [], rowCount: 0, height: 0 }
  }
  const items: LegendItemLayout[] = []
  let cursorX = xStart
  let row = 0
  for (let i = 0; i < series.length; i += 1) {
    const label = truncateToVisualWidth(series[i]!.name, 20)
    const itemWidth = 10 + 5 + Math.ceil(estimateTextWidthPx(label, 11)) + 16
    if (cursorX > xStart && cursorX + itemWidth > maxX) {
      row += 1
      cursorX = xStart
    }
    items.push({ index: i, name: series[i]!.name, label, x: cursorX, row })
    cursorX += itemWidth
  }
  const rowCount = row + 1
  return {
    items,
    rowCount,
    height: rowCount * LEGEND_ROW_STEP + 14,
  }
}

function appendSeriesLegend(
  doc: Document,
  svg: SVGElement,
  layout: SeriesLegendLayout,
  yBaseline = 20,
): void {
  if (layout.items.length === 0) return
  const group = createSvgEl(doc, 'g', { class: 'masc-chart-legend' })
  for (const item of layout.items) {
    const y = yBaseline + item.row * LEGEND_ROW_STEP
    group.appendChild(
      createSvgEl(doc, 'rect', {
        x: item.x,
        y: y - 9,
        width: 10,
        height: 10,
        rx: 2,
        fill: seriesColor(item.index),
      }),
    )
    const txt = createSvgEl(
      doc,
      'text',
      {
        x: item.x + 15,
        y,
        fill: 'var(--fg-2)',
        'font-size': 11,
        'font-weight': 500,
      },
      item.label,
    )
    appendTitle(doc, txt, item.name)
    group.appendChild(txt)
  }
  svg.appendChild(group)
}

function collectFiniteValues(series: readonly MascChartSeries[]): number[] {
  const vals: number[] = []
  for (const s of series) {
    for (const v of s.values) {
      if (v !== null) vals.push(v)
    }
  }
  return vals
}

function renderColumnChart(doc: Document, svg: SVGElement, data: MascChartData): number {
  const width = 640
  const allVals = collectFiniteValues(data.series)
  const scale = computeNiceScale(Math.min(...allVals), Math.max(...allVals), true, 4)
  const tickLabels = formatAxisTicks(scale.ticks, scale.step)
  const maxTickWidthPx = tickLabels.reduce(
    (acc, lbl) => Math.max(acc, estimateTextWidthPx(lbl, 11)),
    0,
  )

  const marginLeft = Math.max(56, Math.min(140, Math.ceil(maxTickWidthPx) + 16))
  const marginRight = 20
  const marginBottom = 46
  const legendLayout = layoutSeriesLegend(data.series, marginLeft, width - marginRight)
  const marginTop = legendLayout.rowCount > 0 ? legendLayout.height + 6 : 18
  const plotH = legendLayout.rowCount > 0 ? 220 : 212
  const height = marginTop + plotH + marginBottom
  const plotW = width - marginLeft - marginRight

  const yOf = (v: number) => marginTop + ((scale.max - v) / (scale.max - scale.min)) * plotH
  const yZero = yOf(0)

  appendSeriesLegend(doc, svg, legendLayout, 20)

  for (let i = 0; i < scale.ticks.length; i += 1) {
    const tick = scale.ticks[i]!
    const label = tickLabels[i]!
    const y = yOf(tick)
    const isZero = tick === 0
    svg.appendChild(
      createSvgEl(doc, 'line', {
        x1: marginLeft,
        y1: y.toFixed(1),
        x2: width - marginRight,
        y2: y.toFixed(1),
        stroke: isZero ? 'var(--line-2)' : 'var(--line-1)',
        'stroke-width': isZero ? 1.25 : 1,
        'stroke-dasharray': isZero ? 'none' : '3 3',
      }),
    )
    svg.appendChild(
      createSvgEl(
        doc,
        'text',
        {
          x: marginLeft - 8,
          y: (y + 3.5).toFixed(1),
          'text-anchor': 'end',
          fill: 'var(--fg-3)',
          'font-size': 11,
          style: 'font-variant-numeric: tabular-nums;',
        },
        label,
      ),
    )
  }

  const catCount = data.categories.length
  const seriesCount = data.series.length
  const slotW = plotW / catCount
  const groupPad = Math.min(18, slotW * 0.22)
  const groupW = Math.max(seriesCount, slotW - groupPad)
  const barGap = seriesCount > 1 ? Math.min(4, Math.max(0, (groupW - seriesCount) * 0.12)) : 0
  const barW = Math.max(1, Math.min(44, (groupW - barGap * (seriesCount - 1)) / seriesCount))
  const totalBarsW = barW * seriesCount + barGap * (seriesCount - 1)
  const barRadius = Math.min(3, barW / 2)
  const labelStride = catCount > 12 ? Math.ceil(catCount / 10) : 1
  const maxLabelUnits = Math.max(4, Math.floor((slotW * labelStride) / 7.5))

  for (let c = 0; c < catCount; c += 1) {
    const cat = data.categories[c]!
    const slotCenter = marginLeft + slotW * (c + 0.5)
    const startX = slotCenter - totalBarsW / 2

    for (let s = 0; s < seriesCount; s += 1) {
      const val = data.series[s]!.values[c]
      if (val === null || val === undefined) continue
      const yVal = yOf(val)
      const rectY = Math.min(yVal, yZero)
      const rectH = Math.max(val === 0 ? 1.5 : 2, Math.abs(yZero - yVal))
      const x = startX + s * (barW + barGap)
      const rect = createSvgEl(doc, 'rect', {
        x: x.toFixed(1),
        y: rectY.toFixed(1),
        width: barW.toFixed(1),
        height: rectH.toFixed(1),
        rx: barRadius.toFixed(1),
        fill: seriesColor(s),
      })
      appendTitle(doc, rect, `${cat} · ${data.series[s]!.name}: ${val}`)
      svg.appendChild(rect)
    }

    if (c % labelStride === 0 || c === catCount - 1) {
      const labelEl = createSvgEl(
        doc,
        'text',
        {
          x: slotCenter.toFixed(1),
          y: (height - 18).toFixed(1),
          'text-anchor': 'middle',
          fill: 'var(--fg-2)',
          'font-size': 11,
        },
        truncateToVisualWidth(cat, maxLabelUnits),
      )
      appendTitle(doc, labelEl, cat)
      svg.appendChild(labelEl)
    }
  }

  return height
}

function renderBarChart(doc: Document, svg: SVGElement, data: MascChartData): number {
  const width = 640
  const marginLeft = 132
  const marginBottom = 30

  const allVals = collectFiniteValues(data.series)
  const scale = computeNiceScale(Math.min(...allVals), Math.max(...allVals), true, 4)
  const tickLabels = formatAxisTicks(scale.ticks, scale.step)

  let maxPosLabelPx = 0
  let maxNegLabelPx = 0
  for (const val of allVals) {
    const lbl = formatDataValueNumber(val, scale.step)
    const px = estimateTextWidthPx(lbl, 10.5)
    if (val >= 0) {
      if (px > maxPosLabelPx) maxPosLabelPx = px
    } else if (px > maxNegLabelPx) {
      maxNegLabelPx = px
    }
  }

  const marginRight = Math.max(68, Math.min(130, Math.ceil(maxPosLabelPx) + 16))
  const negReserve = scale.min < 0 ? Math.max(52, Math.min(120, Math.ceil(maxNegLabelPx) + 16)) : 0
  const plotLeft = marginLeft + negReserve
  const effectivePlotW = width - plotLeft - marginRight

  const legendLayout = layoutSeriesLegend(data.series, plotLeft, width - 16)
  const marginTop = legendLayout.rowCount > 0 ? legendLayout.height + 6 : 16

  const catCount = data.categories.length
  const seriesCount = data.series.length
  const barH = seriesCount === 1 ? 18 : Math.max(9, Math.min(14, Math.floor(32 / seriesCount)))
  const barGap = seriesCount > 1 ? 3 : 0
  const groupH = seriesCount * barH + (seriesCount - 1) * barGap
  const rowStep = Math.max(28, groupH + 14)
  const plotH = catCount * rowStep
  const height = marginTop + plotH + marginBottom

  const xOf = (v: number) => plotLeft + ((v - scale.min) / (scale.max - scale.min)) * effectivePlotW
  const xZero = xOf(0)

  appendSeriesLegend(doc, svg, legendLayout, 20)

  for (let i = 0; i < scale.ticks.length; i += 1) {
    const tick = scale.ticks[i]!
    const label = tickLabels[i]!
    const x = xOf(tick)
    const isZero = tick === 0
    svg.appendChild(
      createSvgEl(doc, 'line', {
        x1: x.toFixed(1),
        y1: marginTop,
        x2: x.toFixed(1),
        y2: marginTop + plotH,
        stroke: isZero ? 'var(--line-2)' : 'var(--line-1)',
        'stroke-width': isZero ? 1.25 : 1,
        'stroke-dasharray': isZero ? 'none' : '3 3',
      }),
    )
    svg.appendChild(
      createSvgEl(
        doc,
        'text',
        {
          x: x.toFixed(1),
          y: (marginTop + plotH + 18).toFixed(1),
          'text-anchor': 'middle',
          fill: 'var(--fg-3)',
          'font-size': 11,
          style: 'font-variant-numeric: tabular-nums;',
        },
        label,
      ),
    )
  }

  for (let c = 0; c < catCount; c += 1) {
    const cat = data.categories[c]!
    const rowTop = marginTop + c * rowStep
    const rowMid = rowTop + rowStep / 2
    const groupTop = rowMid - groupH / 2

    const labelEl = createSvgEl(
      doc,
      'text',
      {
        x: marginLeft - 10,
        y: (rowMid + 4).toFixed(1),
        'text-anchor': 'end',
        fill: 'var(--fg-2)',
        'font-size': 11.5,
      },
      truncateToVisualWidth(cat, 18),
    )
    appendTitle(doc, labelEl, cat)
    svg.appendChild(labelEl)

    for (let s = 0; s < seriesCount; s += 1) {
      const val = data.series[s]!.values[c]
      if (val === null || val === undefined) continue
      const xVal = xOf(val)
      const rectX = Math.min(xZero, xVal)
      const rectW = Math.max(val === 0 ? 2 : 3, Math.abs(xVal - xZero))
      const y = groupTop + s * (barH + barGap)
      const rect = createSvgEl(doc, 'rect', {
        x: rectX.toFixed(1),
        y: y.toFixed(1),
        width: rectW.toFixed(1),
        height: barH.toFixed(1),
        rx: 3,
        fill: seriesColor(s),
      })
      appendTitle(doc, rect, `${cat} · ${data.series[s]!.name}: ${val}`)
      svg.appendChild(rect)

      const valTextX = val >= 0 ? rectX + rectW + 6 : rectX - 6
      const anchor = val >= 0 ? 'start' : 'end'
      svg.appendChild(
        createSvgEl(
          doc,
          'text',
          {
            x: valTextX.toFixed(1),
            y: (y + barH / 2 + 3.5).toFixed(1),
            'text-anchor': anchor,
            fill: 'var(--fg-2)',
            'font-size': 10.5,
            style: 'font-variant-numeric: tabular-nums;',
          },
          formatDataValueNumber(val, scale.step),
        ),
      )
    }
  }

  return height
}

function renderLineChart(doc: Document, svg: SVGElement, data: MascChartData): number {
  const width = 640
  const allVals = collectFiniteValues(data.series)
  const rawMin = Math.min(...allVals)
  const rawMax = Math.max(...allVals)
  const includeZero = rawMin >= 0 && rawMax > 0 && rawMin <= rawMax * 0.35
  const scale = computeNiceScale(rawMin, rawMax, includeZero, 4)
  const tickLabels = formatAxisTicks(scale.ticks, scale.step)
  const maxTickWidthPx = tickLabels.reduce(
    (acc, lbl) => Math.max(acc, estimateTextWidthPx(lbl, 11)),
    0,
  )

  const marginLeft = Math.max(56, Math.min(140, Math.ceil(maxTickWidthPx) + 16))
  const marginRight = 24
  const marginBottom = 46
  const legendLayout = layoutSeriesLegend(data.series, marginLeft, width - marginRight)
  const marginTop = legendLayout.rowCount > 0 ? legendLayout.height + 6 : 18
  const plotH = legendLayout.rowCount > 0 ? 220 : 212
  const height = marginTop + plotH + marginBottom
  const plotW = width - marginLeft - marginRight

  const yOf = (v: number) => marginTop + ((scale.max - v) / (scale.max - scale.min)) * plotH

  appendSeriesLegend(doc, svg, legendLayout, 20)

  for (let i = 0; i < scale.ticks.length; i += 1) {
    const tick = scale.ticks[i]!
    const label = tickLabels[i]!
    const y = yOf(tick)
    const isZero = tick === 0
    svg.appendChild(
      createSvgEl(doc, 'line', {
        x1: marginLeft,
        y1: y.toFixed(1),
        x2: width - marginRight,
        y2: y.toFixed(1),
        stroke: isZero ? 'var(--line-2)' : 'var(--line-1)',
        'stroke-width': isZero ? 1.25 : 1,
        'stroke-dasharray': isZero ? 'none' : '3 3',
      }),
    )
    svg.appendChild(
      createSvgEl(
        doc,
        'text',
        {
          x: marginLeft - 8,
          y: (y + 3.5).toFixed(1),
          'text-anchor': 'end',
          fill: 'var(--fg-3)',
          'font-size': 11,
          style: 'font-variant-numeric: tabular-nums;',
        },
        label,
      ),
    )
  }

  const catCount = data.categories.length
  const xOfIndex = (idx: number) =>
    catCount === 1
      ? marginLeft + plotW / 2
      : marginLeft + (idx / (catCount - 1)) * plotW

  const labelStride = catCount > 10 ? Math.ceil(catCount / 8) : 1
  const maxLabelUnits = Math.max(4, Math.floor(((plotW / Math.max(1, catCount)) * labelStride) / 7.5))

  for (let c = 0; c < catCount; c += 1) {
    if (c % labelStride === 0 || c === catCount - 1) {
      const cat = data.categories[c]!
      const labelEl = createSvgEl(
        doc,
        'text',
        {
          x: xOfIndex(c).toFixed(1),
          y: (height - 18).toFixed(1),
          'text-anchor': 'middle',
          fill: 'var(--fg-2)',
          'font-size': 11,
        },
        truncateToVisualWidth(cat, maxLabelUnits),
      )
      appendTitle(doc, labelEl, cat)
      svg.appendChild(labelEl)
    }
  }

  for (let s = 0; s < data.series.length; s += 1) {
    const ser = data.series[s]!
    const color = seriesColor(s)
    const segments: Array<Array<{ x: number; y: number }>> = []
    let currentSegment: Array<{ x: number; y: number }> = []

    for (let c = 0; c < catCount; c += 1) {
      const val = ser.values[c]
      if (val === null || val === undefined) {
        if (currentSegment.length > 0) {
          segments.push(currentSegment)
          currentSegment = []
        }
        continue
      }
      currentSegment.push({ x: xOfIndex(c), y: yOf(val) })
    }
    if (currentSegment.length > 0) {
      segments.push(currentSegment)
    }

    for (const seg of segments) {
      if (seg.length < 2) continue
      const d = seg
        .map((pt, idx) => `${idx === 0 ? 'M' : 'L'} ${pt.x.toFixed(1)} ${pt.y.toFixed(1)}`)
        .join(' ')
      svg.appendChild(
        createSvgEl(doc, 'path', {
          d,
          fill: 'none',
          stroke: color,
          'stroke-width': 2.25,
          'stroke-linecap': 'round',
          'stroke-linejoin': 'round',
        }),
      )
    }

    for (let c = 0; c < catCount; c += 1) {
      const val = ser.values[c]
      if (val === null || val === undefined) continue
      const pt = createSvgEl(doc, 'circle', {
        cx: xOfIndex(c).toFixed(1),
        cy: yOf(val).toFixed(1),
        r: 3.75,
        fill: color,
        stroke: 'var(--bg-1)',
        'stroke-width': 1.5,
      })
      appendTitle(doc, pt, `${data.categories[c]!} · ${ser.name}: ${val}`)
      svg.appendChild(pt)
    }
  }

  return height
}

function renderPieChart(doc: Document, svg: SVGElement, data: MascChartData): number {
  const ser = data.series[0]!
  const slices: Array<{ readonly label: string; readonly value: number; readonly color: string }> = []
  let total = 0
  for (let i = 0; i < data.categories.length; i += 1) {
    const val = ser.values[i]
    if (val === null || val === undefined) continue
    slices.push({
      label: data.categories[i]!,
      value: val,
      color: seriesColor(slices.length),
    })
    total += val
  }

  const rowHeight = 24
  const height = Math.max(236, 40 + slices.length * rowHeight + 20)
  const cx = 148
  const cy = height / 2
  const outerR = 88
  const innerR = 48

  const positiveSlices = slices.filter((s) => s.value > 0)
  if (positiveSlices.length === 1) {
    const only = positiveSlices[0]!
    const midR = (outerR + innerR) / 2
    const ring = createSvgEl(doc, 'circle', {
      cx,
      cy,
      r: midR,
      fill: 'none',
      stroke: only.color,
      'stroke-width': outerR - innerR,
    })
    appendTitle(doc, ring, `${only.label}: ${only.value} (100.0%)`)
    svg.appendChild(ring)
  } else {
    let startAngle = -Math.PI / 2
    for (const slice of positiveSlices) {
      const fraction = slice.value / total
      const sweep = fraction * Math.PI * 2
      const endAngle = startAngle + sweep
      const largeArc = sweep > Math.PI ? 1 : 0

      const ox1 = cx + outerR * Math.cos(startAngle)
      const oy1 = cy + outerR * Math.sin(startAngle)
      const ox2 = cx + outerR * Math.cos(endAngle)
      const oy2 = cy + outerR * Math.sin(endAngle)
      const ix1 = cx + innerR * Math.cos(endAngle)
      const iy1 = cy + innerR * Math.sin(endAngle)
      const ix2 = cx + innerR * Math.cos(startAngle)
      const iy2 = cy + innerR * Math.sin(startAngle)

      const d = [
        `M ${ox1.toFixed(2)} ${oy1.toFixed(2)}`,
        `A ${outerR} ${outerR} 0 ${largeArc} 1 ${ox2.toFixed(2)} ${oy2.toFixed(2)}`,
        `L ${ix1.toFixed(2)} ${iy1.toFixed(2)}`,
        `A ${innerR} ${innerR} 0 ${largeArc} 0 ${ix2.toFixed(2)} ${iy2.toFixed(2)}`,
        'Z',
      ].join(' ')

      const path = createSvgEl(doc, 'path', {
        d,
        fill: slice.color,
        stroke: 'var(--bg-1)',
        'stroke-width': 1.5,
      })
      appendTitle(doc, path, `${slice.label}: ${slice.value} (${(fraction * 100).toFixed(1)}%)`)
      svg.appendChild(path)
      startAngle = endAngle
    }
  }

  // Center total readout
  svg.appendChild(
    createSvgEl(
      doc,
      'text',
      {
        x: cx,
        y: cy - 6,
        'text-anchor': 'middle',
        fill: 'var(--fg-3)',
        'font-size': 10.5,
        'font-weight': 600,
      },
      '합계',
    ),
  )
  svg.appendChild(
    createSvgEl(
      doc,
      'text',
      {
        x: cx,
        y: cy + 14,
        'text-anchor': 'middle',
        fill: 'var(--fg-1)',
        'font-size': 16,
        'font-weight': 700,
        style: 'font-variant-numeric: tabular-nums;',
      },
      formatDataValueNumber(total),
    ),
  )

  // Right-side legend
  const legendX = 278
  const legendStartY = Math.max(24, (height - slices.length * rowHeight) / 2 + 12)
  for (let i = 0; i < slices.length; i += 1) {
    const slice = slices[i]!
    const y = legendStartY + i * rowHeight
    const pct = total > 0 ? ((slice.value / total) * 100).toFixed(1) : '0.0'

    svg.appendChild(
      createSvgEl(doc, 'rect', {
        x: legendX,
        y: y - 9,
        width: 10,
        height: 10,
        rx: 2,
        fill: slice.color,
      }),
    )
    const nameEl = createSvgEl(
      doc,
      'text',
      {
        x: legendX + 18,
        y,
        fill: 'var(--fg-1)',
        'font-size': 12,
      },
      truncateToVisualWidth(slice.label, 22),
    )
    appendTitle(doc, nameEl, slice.label)
    svg.appendChild(nameEl)

    svg.appendChild(
      createSvgEl(
        doc,
        'text',
        {
          x: 620,
          y,
          'text-anchor': 'end',
          fill: 'var(--fg-2)',
          'font-size': 11.5,
          style: 'font-variant-numeric: tabular-nums;',
        },
        `${formatDataValueNumber(slice.value)} (${pct}%)`,
      ),
    )
  }

  return height
}

function buildMascChartSvg(doc: Document, data: MascChartData, caption: string): SVGElement {
  const svg = createSvgEl(doc, 'svg', {
    class: 'masc-chart-svg',
    'data-masc-chart-preview': data.kind,
    role: 'img',
    'aria-label': caption || '차트',
  })

  let height = 280
  switch (data.kind) {
    case 'column':
      height = renderColumnChart(doc, svg, data)
      break
    case 'bar':
      height = renderBarChart(doc, svg, data)
      break
    case 'line':
      height = renderLineChart(doc, svg, data)
      break
    case 'pie':
      height = renderPieChart(doc, svg, data)
      break
  }

  svg.setAttribute('viewBox', `0 0 640 ${height}`)
  return svg
}

function enhanceMascChartFigures(doc: Document): void {
  const figures = doc.querySelectorAll('figure[data-masc-chart]')
  for (const figure of figures) {
    if (figure.querySelector('[data-masc-chart-preview], svg')) continue
    const kind = parseMascChartKind(figure.getAttribute('data-masc-chart'))
    if (kind === null) continue

    const table = figure.querySelector('table')
    if (!table) continue

    const parsedData = parseMascChartTable(table, kind)
    if (!parsedData) continue

    const figcaption = Array.from(figure.children).find(
      (child) => child.tagName.toUpperCase() === 'FIGCAPTION',
    )
    const captionText = figcaption?.textContent?.trim() || '차트'

    const wrap = doc.createElement('div')
    wrap.setAttribute('class', 'masc-chart-wrap')
    wrap.appendChild(buildMascChartSvg(doc, parsedData, captionText))

    if (figcaption && figcaption.parentNode === figure) {
      figcaption.after(wrap)
    } else {
      figure.insertBefore(wrap, figure.firstChild)
    }

    if (table.parentElement?.tagName.toUpperCase() !== 'DETAILS') {
      const details = doc.createElement('details')
      details.setAttribute('class', 'masc-chart-data')
      const summary = doc.createElement('summary')
      summary.textContent = '원본 데이터 표'
      details.appendChild(summary)
      table.replaceWith(details)
      details.appendChild(table)
    }
  }
}

function serializeDoctype(doctype: DocumentType | null): string {
  if (!doctype) return '<!DOCTYPE html>\n'
  if (doctype.publicId) {
    const sys = doctype.systemId ? ` "${doctype.systemId}"` : ''
    return `<!DOCTYPE ${doctype.name} PUBLIC "${doctype.publicId}"${sys}>\n`
  }
  if (doctype.systemId) {
    return `<!DOCTYPE ${doctype.name} SYSTEM "${doctype.systemId}">\n`
  }
  return `<!DOCTYPE ${doctype.name}>\n`
}

const DASHBOARD_STYLE_NONCE_META = 'meta[property="csp-nonce"]'

/**
 * The style nonce of this answer of the dashboard page, from the
 * `<meta property="csp-nonce">` the server puts in its head (the name Vite's
 * own loader reads). Undefined where the page has none: the dev server and
 * tests send no content security policy, so no sheet needs one.
 */
export function readDashboardStyleNonce(
  doc: Document | undefined = typeof document !== 'undefined' ? document : undefined,
): string | undefined {
  const meta = doc?.querySelector<HTMLMetaElement>(DASHBOARD_STYLE_NONCE_META)
  if (!meta) return undefined
  // A browser hides the attribute once the page has a policy; the property keeps it.
  const nonce = meta.nonce || meta.getAttribute('nonce') || ''
  return nonce === '' ? undefined : nonce
}

// A preview is an iframe srcdoc, and a srcdoc document runs under the policy
// of the dashboard page. That policy lets in a <style> only when it carries the
// nonce of the page's answer, so every sheet of the document gets it: the
// foundation's and the author's own, in HTML, in SVG, and in the content of a
// <template> (a declarative shadow root), which querySelectorAll does not enter.
function applyStyleNonce(root: Document | DocumentFragment, nonce: string): void {
  for (const styleEl of root.querySelectorAll('style')) {
    styleEl.setAttribute('nonce', nonce)
  }
  for (const content of htmlTemplateContents(root)) {
    applyStyleNonce(content, nonce)
  }
}

function serializeDocument(doc: Document, htmlEl: HTMLElement): string {
  keepLeadingNewlines(doc)
  return serializeDoctype(doc.doctype) + htmlEl.outerHTML
}

/**
 * Returns true when a prepared HTML preview was emitted in color-preserving mode
 * (no `color-scheme:` declaration inside the injected foundation `<style>` block).
 */
export function isColorPreservingArtifactPreview(preparedHtml: string): boolean {
  if (!preparedHtml) return false
  if (typeof DOMParser !== 'undefined') {
    const parsed = new DOMParser().parseFromString(preparedHtml, 'text/html')
    const foundation = parsed.head?.querySelector(`style[${FOUNDATION_STYLE_ATTR}]`)
      ?? parsed.querySelector(`style[${FOUNDATION_STYLE_ATTR}]`)
    if (!foundation) return false
    return !/color-scheme\s*:/i.test(foundation.textContent ?? '')
  }
  const match = /<style\b[^>]*\bdata-masc-artifact-foundation\b[^>]*>([\s\S]*?)<\/style>/i.exec(preparedHtml)
  if (!match) return false
  return !/color-scheme\s*:/i.test(match[1] ?? '')
}

/**
 * The document an HTML artifact preview shows: the foundation sheet and
 * synthesized charts added to `rawHtml`. With `styleNonce`, every `<style>`
 * carries it, as the dashboard page's policy requires of a preview; a
 * download is prepared without one.
 */
export function prepareArtifactHtmlPreview(
  rawHtml: string,
  theme?: ArtifactFoundationTheme,
  styleNonce?: string,
): string {
  if (typeof DOMParser === 'undefined') {
    return rawHtml
  }

  const parsed = new DOMParser().parseFromString(rawHtml, 'text/html')
  const htmlEl = parsed.documentElement
  if (!htmlEl) return rawHtml

  if (htmlEl.getAttribute('data-masc-foundation')?.trim().toLowerCase() === 'off') {
    if (styleNonce === undefined) return rawHtml
    applyStyleNonce(parsed, styleNonce)
    return serializeDocument(parsed, htmlEl)
  }

  const activeTheme = theme ?? readArtifactFoundationTheme()
  const applyElementTheme = shouldApplyFoundationElementTheme(parsed)
  const cssText = buildFoundationStylesheet(activeTheme, applyElementTheme)

  let head = parsed.head
  if (!head) {
    head = parsed.createElement('head')
    htmlEl.insertBefore(head, htmlEl.firstChild)
  }

  const existingStyles = Array.from(
    parsed.querySelectorAll(`style[${FOUNDATION_STYLE_ATTR}]`),
  )
  let foundationStyle = existingStyles[0] ?? null
  for (let i = 1; i < existingStyles.length; i += 1) {
    existingStyles[i]!.remove()
  }
  if (!foundationStyle) {
    foundationStyle = parsed.createElement('style')
    foundationStyle.setAttribute(FOUNDATION_STYLE_ATTR, FOUNDATION_STYLE_VERSION)
  }
  foundationStyle.textContent = cssText
  if (head.firstChild !== foundationStyle) {
    head.insertBefore(foundationStyle, head.firstChild)
  }

  enhanceMascChartFigures(parsed)
  if (applyElementTheme && activeTheme.colorScheme === 'dark') {
    rescueDarkThemeSvgTextContrast(parsed)
  }
  if (styleNonce !== undefined) applyStyleNonce(parsed, styleNonce)

  return serializeDocument(parsed, htmlEl)
}
