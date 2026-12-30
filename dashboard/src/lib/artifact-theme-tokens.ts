/**
 * MASC HTML Artifact Foundation theme token bridging, sanitization, author
 * color-styling detection, and `@layer masc-foundation` stylesheet synthesis.
 */

import { THEMES, THEME_PRESETS } from './appearance-names'
import { isInsideSynthesizedChart } from './artifact-html-dom'
import { NEUTRAL_COLOR_CSS_KEYWORDS, getInlineStyleProp } from './artifact-svg-contrast'
import FOUNDATION_TOKENS from './artifact-foundation/tokens.json'
import COMPONENT_CSS from './artifact-foundation/components.css?raw'
import ELEMENT_CSS from './artifact-foundation/elements.css?raw'
import FONT_CSS from './artifact-foundation/fonts.css?raw'
import KIND_CSS from './artifact-foundation/kinds.css?raw'

export type ArtifactColorScheme = 'dark' | 'light'

export interface ArtifactFoundationTheme {
  readonly colorScheme: ArtifactColorScheme
  readonly tokens: Readonly<Record<string, string>>
}


export const FOUNDATION_STYLE_ATTR = 'data-masc-artifact-foundation'
export const FOUNDATION_STYLE_VERSION = 'v1'

const DEFAULT_FONT_SANS = FOUNDATION_TOKENS.shared['--font-sans']
const DEFAULT_FONT_MONO = FOUNDATION_TOKENS.shared['--font-mono']

const DARK_DEFAULTS: Readonly<Record<string, string>> = { ...FOUNDATION_TOKENS.dark, ...FOUNDATION_TOKENS.shared }
const LIGHT_DEFAULTS: Readonly<Record<string, string>> = { ...FOUNDATION_TOKENS.light, ...FOUNDATION_TOKENS.shared }

const BRIDGED_TOKEN_KEYS: readonly string[] = Object.keys(DARK_DEFAULTS)

// Shared links set the keys in tokens.json on every document. Keep these
// dashboard properties separate so they cannot mask an author's fallbacks.
const SURFACE_KEYS = ['--look-panel', '--look-shadow', '--focus', '--cta-bg', '--cta-fg', '--cta-bg-hover']
const MASC_SURFACE_COLOR_TOKEN_SET = new Set(
  BRIDGED_TOKEN_KEYS.filter(
    (key) =>
      !key.startsWith('--sp-') &&
      !key.startsWith('--radius-') &&
      key !== '--font-sans' &&
      key !== '--font-mono',
  ),
)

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


const NON_HARDCODED_SVG_PAINT_VALUES = new Set([
  'none',
  'currentcolor',
  'transparent',
  'inherit',
  'context-fill',
  'context-stroke',
])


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

function surfaceTokens(read: (key: string) => string | undefined): Record<string, string> {
  const values: Record<string, string> = {}
  for (const key of SURFACE_KEYS) {
    const raw = read(key)
    // Gradients, shadows and colours need no strings. An image-set() can
    // fetch an image from a quoted address even without a url() function.
    if (!raw || /["']/.test(raw)) continue
    const value = sanitizeCssTokenValue(raw)
    if (value !== null) values[key] = value
  }
  return values
}

function detectColorScheme(
  root: Element | null,
  computed: CSSStyleDeclaration | null,
): ArtifactColorScheme {
  const attrTheme = root?.getAttribute('data-theme')?.trim().toLowerCase() ?? ''
  if (attrTheme === 'light') return 'light'
  if (attrTheme === 'dark') return 'dark'

  const attrPreset = root?.getAttribute('data-theme-preset')?.trim().toLowerCase() ?? ''
  const preset = THEME_PRESETS.find(id => id === attrPreset)
  if (preset !== undefined && preset !== 'system') return THEMES[preset].scheme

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
    Object.assign(tokens, surfaceTokens(key => computed.getPropertyValue(key)))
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
      isHardcodedSvgPaint(getInlineStyleProp(svg, 'fill') ?? svg.getAttribute('fill')) ||
      isHardcodedSvgPaint(getInlineStyleProp(svg, 'stroke') ?? svg.getAttribute('stroke'))
    ) {
      return true
    }
    for (const el of svg.querySelectorAll('[fill], [stroke], [style]')) {
      if (isInsideSynthesizedChart(el)) continue
      if (
        isHardcodedSvgPaint(getInlineStyleProp(el, 'fill') ?? el.getAttribute('fill')) ||
        isHardcodedSvgPaint(getInlineStyleProp(el, 'stroke') ?? el.getAttribute('stroke'))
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

export function shouldApplyFoundationElementTheme(doc: Document): boolean {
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
 * are kept), then the primitives and the page kinds, all in the low-priority masc-foundation layer.
 */
export function buildFoundationStylesheet(
  theme: ArtifactFoundationTheme,
  applyElementTheme: boolean,
  includeSurfaces: boolean,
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
  if (applyElementTheme && includeSurfaces) {
    const surfaces = surfaceTokens(key => theme.tokens[key])
    for (const [key, value] of Object.entries(surfaces)) rootDecls.push(`${key}: ${value};`)
  }

  return `@layer masc-fallback, masc-foundation;

@layer masc-foundation {
  :root {
${rootDecls.map((decl) => `    ${decl}`).join('\n')}
  }

${indentCss(applyElementTheme ? ELEMENT_CSS : FONT_CSS)}

${indentCss(COMPONENT_CSS)}

${indentCss(KIND_CSS)}
}`
}

