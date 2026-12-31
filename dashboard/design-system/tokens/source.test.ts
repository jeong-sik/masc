import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { describe, it, expect } from 'vitest'
import { source } from './source'
import { PICTURE_THEMES, THEMES, type PictureTheme } from '../../src/lib/appearance-names'
import { contrastRatio, type Rgb } from '../../src/lib/srgb-contrast'

const ALL = [...source.raw, ...source.semantic]
const shellCss = readFileSync(resolve(__dirname, '../../src/styles/shell.css'), 'utf8')
const primitivesCss = readFileSync(resolve(__dirname, '../../src/styles/primitives.css'), 'utf8')
const userPrefsCss = readFileSync(resolve(__dirname, '../../src/styles/user-prefs.css'), 'utf8')

describe('design-system tokens (source.ts)', () => {
  it('emits zero duplicate token names', () => {
    const counts = new Map<string, number>()
    for (const t of ALL) counts.set(t.name, (counts.get(t.name) ?? 0) + 1)
    const dupes = [...counts.entries()].filter(([, c]) => c > 1).map(([name]) => name)
    expect(dupes).toEqual([])
  })
})

function parseOklch(value: string): [number, number, number] {
  const match = value.trim().match(/^oklch\(\s*([\d.]+%?)\s+([\d.]+)\s+([\d.]+)\s*\)$/)
  if (!match) throw new Error(`Expected oklch() token value, got: ${value}`)
  const lightness = match[1]!.endsWith('%') ? parseFloat(match[1]!) / 100 : Number(match[1])
  return [lightness, Number(match[2]), Number(match[3])]
}

function oklchToSrgb(value: string): Rgb {
  return oklchChannelsToSrgb(...parseOklch(value))
}

function oklchChannelsToSrgb(L: number, C: number, hue: number): Rgb {
  const H = hue * (Math.PI / 180)
  const a = C * Math.cos(H)
  const b = C * Math.sin(H)
  const l_ = L + 0.3963377774 * a + 0.2158037573 * b
  const m_ = L - 0.1055613458 * a - 0.0638541728 * b
  const s_ = L - 0.0894841775 * a - 1.2914855480 * b
  const l = l_ ** 3
  const m = m_ ** 3
  const s = s_ ** 3
  const lin: Rgb = [
    4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
    -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
    -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s,
  ]
  const encode = (c: number): number => {
    const clamped = Math.max(0, Math.min(1, c))
    return clamped <= 0.0031308 ? 12.92 * clamped : 1.055 * clamped ** (1 / 2.4) - 0.055
  }
  return [encode(lin[0]), encode(lin[1]), encode(lin[2])]
}

function resolveOklch(value: string, lookup: (name: string) => string): [number, number, number] {
  const alias = /^var\(--([a-z0-9-]+)\)$/.exec(value.trim())?.[1]
  if (alias) return resolveOklch(lookup(alias), lookup)
  return parseOklch(value.trim())
}

function resolveColorOverBg(value: string, background: Rgb, lookup: (name: string) => string): Rgb {
  const trimmed = value.trim()
  const alias = /^var\(--([a-z0-9-]+)\)$/.exec(trimmed)?.[1]
  if (alias) return resolveColorOverBg(lookup(alias), background, lookup)
  const tint = /^color-mix\(in oklch,\s*var\(--([a-z0-9-]+)\)\s+([\d.]+)%,\s*transparent\)$/.exec(trimmed)
  if (tint?.[1]) {
    const fg = resolveColorOverBg(lookup(tint[1]), background, lookup)
    const alpha = Number(tint[2]) / 100
    const blend = (i: 0 | 1 | 2) => fg[i] * alpha + background[i] * (1 - alpha)
    return [blend(0), blend(1), blend(2)]
  }
  const twoColor = /^color-mix\(in oklch,\s*(.+?)\s+([\d.]+)%,\s*(.+)\)$/.exec(trimmed)
  if (twoColor?.[1] && twoColor[3]) {
    const [l1, c1, h1] = resolveOklch(twoColor[1], lookup)
    const [l2, c2, h2] = resolveOklch(twoColor[3], lookup)
    const secondWeight = 1 - Number(twoColor[2]) / 100
    const blend = (first: number, second: number) => first + (second - first) * secondWeight
    // CSS uses the shorter hue arc and borrows the hue of the chromatic color for gray.
    const hueDelta = ((h2 - h1 + 540) % 360) - 180
    const hue = c1 === 0 ? h2 : h1 + (c2 === 0 ? 0 : hueDelta * secondWeight)
    return oklchChannelsToSrgb(blend(l1, l2), blend(c1, c2), hue)
  }
  return oklchToSrgb(trimmed)
}

it('keeps empty inputs and high-contrast controls distinguishable from their panels', () => {
  const minContrast = 3 // WCAG 1.4.11
  for (const id of ['dark', 'light', 'high-contrast-dark', 'high-contrast-light'] as const) {
    const theme = source.themes.find((candidate) => candidate.id === id)
    if (id !== 'dark' && !theme) throw new Error(`Missing theme ${id}`)
    const lookup = (name: string) => {
      const token = theme?.tokens.find((t) => t.name === name) ?? ALL.find((t) => t.name === name)
      if (!token) throw new Error(`Missing ${name} in ${id}`)
      return token.value
    }
    const borders = id === 'dark' || id === 'light'
      ? ['input-edge-border']
      : ['input-edge-border', 'card-border', 'field-border', 'button-ghost-border']
    for (const panel of ['bg-0', 'bg-1', 'bg-2']) {
      // An empty control needs a visible edge even when it has no text or placeholder.
      const bg = oklchToSrgb(lookup(panel))
      for (const border of borders) {
        const edge = resolveColorOverBg(lookup(border), bg, lookup)
        expect(contrastRatio(edge, bg), `${id} ${border} on ${panel}`).toBeGreaterThanOrEqual(minContrast)
      }
    }
  }
})

it('keeps primary, danger, ok, and warn pressed button states distinct from rest/hover and >= 4.5:1 AA on bg-0..2 across all themes', () => {
  const minContrast = 4.5 // WCAG 1.4.3 AA
  const buttons = [
    { tone: 'primary', fg: 'button-primary-fg', rest: 'button-primary-bg', hover: 'button-primary-bg-hover', pressed: 'button-primary-bg-pressed' },
    { tone: 'danger', fg: 'button-danger-fg', rest: 'button-danger-bg', hover: 'button-danger-bg-hover', pressed: 'button-danger-bg-pressed' },
    { tone: 'ok', fg: 'button-ok-fg', rest: 'button-ok-bg', hover: 'button-ok-bg-hover', pressed: 'button-ok-bg-pressed' },
    { tone: 'warn', fg: 'button-warn-fg', rest: 'button-warn-bg', hover: 'button-warn-bg-hover', pressed: 'button-warn-bg-pressed' },
  ] as const
  for (const id of ['dark', 'light', 'high-contrast-dark', 'high-contrast-light'] as const) {
    const lookup = makeThemeLookup(id)
    for (const { tone, fg, rest, hover, pressed } of buttons) {
      expect(lookup(pressed), `${id} button-${tone}-bg-pressed distinct from rest`).not.toBe(lookup(rest))
      expect(lookup(pressed), `${id} button-${tone}-bg-pressed distinct from hover`).not.toBe(lookup(hover))
      for (const panel of ['bg-0', 'bg-1', 'bg-2']) {
        const bg = oklchToSrgb(lookup(panel))
        const fgRgb = resolveColorOverBg(lookup(fg), bg, lookup)
        const restBg = resolveColorOverBg(lookup(rest), bg, lookup)
        const hoverBg = resolveColorOverBg(lookup(hover), bg, lookup)
        const pressedBg = resolveColorOverBg(lookup(pressed), bg, lookup)
        expect(pressedBg, `${id} button-${tone} pressed != rest on ${panel}`).not.toEqual(restBg)
        expect(pressedBg, `${id} button-${tone} pressed != hover on ${panel}`).not.toEqual(hoverBg)
        expect(contrastRatio(fgRgb, pressedBg), `${id} button-${tone} pressed on ${panel}`).toBeGreaterThanOrEqual(minContrast)
      }
    }
  }
})

function parseCssDeclarations(body: string): Record<string, string> {
  const map: Record<string, string> = {}
  for (const match of body.matchAll(/--([a-z0-9-]+)\s*:\s*([^;]+);/g)) {
    map[match[1]!] = match[2]!.trim()
  }
  return map
}

function parseLookTheme(look: PictureTheme): Record<string, string> {
  const css = readFileSync(resolve(__dirname, `../../src/styles/looks/${look}/theme.css`), 'utf8')
    .replace(/\/\*[\s\S]*?\*\//g, '')
  const re = new RegExp(`:root\\[data-dashboard-look="${look}"\\]\\s*\\{([^}]*)\\}`)
  const body = re.exec(css)?.[1]
  if (!body) throw new Error(`Missing :root[data-dashboard-look="${look}"] block in looks/${look}/theme.css`)
  return parseCssDeclarations(body)
}

function parseLookAccentOverrides(look: PictureTheme, accent: 'brass' | 'steel' | 'jade' | 'rose' | 'iris'): Record<string, string> {
  const css = readFileSync(resolve(__dirname, `../../src/styles/looks/${look}/theme.css`), 'utf8')
    .replace(/\/\*[\s\S]*?\*\//g, '')
  const re = new RegExp(`:root\\[data-dashboard-look="${look}"\\]\\[data-accent="${accent}"\\]\\s*\\{([^}]*)\\}`)
  const body = re.exec(css)?.[1]
  return body ? parseCssDeclarations(body) : {}
}

function parseUserPrefsAccent(
  accent: 'brass' | 'steel' | 'jade' | 'rose' | 'iris',
  scheme: 'dark' | 'light',
): Record<string, string> {
  const clean = userPrefsCss.replace(/\/\*[\s\S]*?\*\//g, '')
  const baseBody = new RegExp(`:root\\[data-accent="${accent}"\\][^{]*\\{([^}]*)\\}`).exec(clean)?.[1] ?? ''
  const lightBody = scheme === 'light'
    ? (new RegExp(`:root\\[data-theme="light"\\]\\[data-accent="${accent}"\\][^{]*\\{([^}]*)\\}`).exec(clean)?.[1] ?? '')
    : ''
  const commonBody = /:root\[data-accent\]\s*\{([^}]*)\}/.exec(clean)?.[1] ?? ''
  return {
    ...parseCssDeclarations(baseBody),
    ...parseCssDeclarations(lightBody),
    ...parseCssDeclarations(commonBody),
  }
}

it('keeps solid danger (rest/hover/pressed), subtle pressed, and ghost pressed buttons at >= 4.5:1 AA under real CSS cascade across all 7 themes & presets', () => {
  const solidFg = /\.btn-primary\.ap-danger-solid\s*\{[^}]*\bcolor:\s*([^;]+);/.exec(shellCss)?.[1]?.trim()
  const solidRest = /\.btn-primary\.ap-danger-solid\s*\{[^}]*\bbackground:\s*([^;]+);/.exec(shellCss)?.[1]?.trim()
  const solidHover = /\.btn-primary\.ap-danger-solid:hover[^{]*\{[^}]*\bbackground:\s*([^;]+);/.exec(shellCss)?.[1]?.trim()
  const solidActive = /\.btn-primary\.ap-danger-solid:active[^{]*\{[^}]*\bbackground:\s*([^;]+);/.exec(shellCss)?.[1]?.trim()
  const subtleActiveRule = /\.btn-subtle:active[^{]*\{([^}]*)\}/.exec(primitivesCss)?.[1] ?? ''
  const subtleActiveBg = /\bbackground:\s*([^;]+);/.exec(subtleActiveRule)?.[1]?.trim()
  const subtleActiveFg = /\bcolor:\s*([^;]+);/.exec(subtleActiveRule)?.[1]?.trim()
  const ghostBaseFg = /\.btn-ghost\s*\{[^}]*\bcolor:\s*([^;]+);/.exec(primitivesCss)?.[1]?.trim()
  const ghostActiveBg = /\.btn-ghost:active[^{]*\{[^}]*\bbackground:\s*([^;]+);/.exec(primitivesCss)?.[1]?.trim()
  if (!solidFg || !solidRest || !solidHover || !solidActive || !subtleActiveBg || !subtleActiveFg || !ghostBaseFg || !ghostActiveBg) {
    throw new Error('Missing button state declarations in shell.css or primitives.css')
  }

  const themeLookups: ReadonlyArray<readonly [string, (name: string) => string]> = [
    ['dark', makeThemeLookup('dark')],
    ['light', makeThemeLookup('light')],
    ['high-contrast-dark', makeThemeLookup('high-contrast-dark')],
    ['high-contrast-light', makeThemeLookup('high-contrast-light')],
    ['paper-sepia', makeThemeLookup('light', parseUserPrefsPreset('paper-sepia'))],
    ['ash', makeThemeLookup('dark', parseUserPrefsPreset('ash'))],
    ['midnight', makeThemeLookup('dark', parseUserPrefsPreset('midnight'))],
  ]

  for (const [label, lookup] of themeLookups) {
    const bg0 = oklchToSrgb(lookup('bg-0'))
    const fgRgb = resolveColorOverBg(solidFg, bg0, lookup)
    for (const [state, expr] of [['rest', solidRest], ['hover', solidHover], ['active', solidActive]] as const) {
      const btnBg = resolveColorOverBg(expr, bg0, lookup)
      expect(contrastRatio(fgRgb, btnBg), `${label} .ap-danger-solid ${state}`).toBeGreaterThanOrEqual(4.5)
    }
    for (const panel of ['bg-0', 'bg-1', 'bg-2'] as const) {
      const bg = oklchToSrgb(lookup(panel))
      expect(
        contrastRatio(resolveColorOverBg(subtleActiveFg, bg, lookup), resolveColorOverBg(subtleActiveBg, bg, lookup)),
        `${label} .btn-subtle:active on ${panel}`,
      ).toBeGreaterThanOrEqual(4.5)
      expect(
        contrastRatio(resolveColorOverBg(ghostBaseFg, bg, lookup), resolveColorOverBg(ghostActiveBg, bg, lookup)),
        `${label} .btn-ghost:active on ${panel}`,
      ).toBeGreaterThanOrEqual(4.5)
    }
  }
})

it('keeps the key on a filled button at >= 4.5:1 AA in every theme', () => {
  const colorOf = (selector: string) => new RegExp(`(?:^|\\n)${selector}\\s*\\{[^}]*[\\s;]color:\\s*([^;]+);`).exec(shellCss)?.[1]?.trim()
  const color = colorOf('\\.btn-primary \\.ap-kbd') ?? colorOf('\\.ap-kbd')
  if (!color) throw new Error('Missing the color of a key in shell.css')
  const lookups: ReadonlyArray<readonly [string, (name: string) => string]> = [
    ['dark', makeThemeLookup('dark')],
    ['light', makeThemeLookup('light')],
    ['high-contrast-dark', makeThemeLookup('high-contrast-dark')],
    ['high-contrast-light', makeThemeLookup('high-contrast-light')],
    ['paper-sepia', makeThemeLookup('light', parseUserPrefsPreset('paper-sepia'))],
    ['ash', makeThemeLookup('dark', parseUserPrefsPreset('ash'))],
    ['midnight', makeThemeLookup('dark', parseUserPrefsPreset('midnight'))],
    ...PICTURE_THEMES.map((look) => [look, makeThemeLookup(THEMES[look].scheme, parseLookTheme(look))] as const),
  ]
  for (const [label, lookup] of lookups) {
    const page = resolveColorOverBg(lookup('bg-1'), [0, 0, 0], lookup)
    for (const state of ['button-primary-bg', 'button-primary-bg-hover', 'button-primary-bg-pressed']) {
      const button = resolveColorOverBg(lookup(state), page, lookup)
      const key = resolveColorOverBg(color === 'inherit' ? lookup('button-primary-fg') : color, button, lookup)
      expect(contrastRatio(key, button), `${label} key on ${state}`).toBeGreaterThanOrEqual(4.5)
    }
  }
})

it('keeps the words of a status chip at >= 4.5:1 AA on every panel of every theme', () => {
  const lookups: ReadonlyArray<readonly [string, (name: string) => string]> = [
    ['dark', makeThemeLookup('dark')],
    ['light', makeThemeLookup('light')],
    ['high-contrast-dark', makeThemeLookup('high-contrast-dark')],
    ['high-contrast-light', makeThemeLookup('high-contrast-light')],
    ['paper-sepia', makeThemeLookup('light', parseUserPrefsPreset('paper-sepia'))],
    ['ash', makeThemeLookup('dark', parseUserPrefsPreset('ash'))],
    ['midnight', makeThemeLookup('dark', parseUserPrefsPreset('midnight'))],
    ...PICTURE_THEMES.map((look) => [look, makeThemeLookup(THEMES[look].scheme, parseLookTheme(look))] as const),
  ]
  for (const [label, lookup] of lookups) {
    for (const panel of ['bg-0', 'bg-1', 'bg-2', 'bg-3']) {
      const bg = resolveColorOverBg(lookup(panel), [0, 0, 0], lookup)
      for (const [words, chip] of [
        ['ok-fg', 'ok-soft'],
        ['warn-fg', 'warn-soft'],
        ['err-fg', 'err-soft'],
        ['info-fg', 'info-soft'],
        ['stalled-fg', 'stalled-soft'],
        ['idle-fg', 'idle-soft'],
        ['fg-3', 'idle-soft'],
      ] as const) {
        const ground = resolveColorOverBg(lookup(chip), bg, lookup)
        const ink = resolveColorOverBg(lookup(words), ground, lookup)
        expect(contrastRatio(ink, ground), `${label} ${words} over ${chip} on ${panel}`).toBeGreaterThanOrEqual(4.5)
      }
    }
  }
})

it('keeps all 16 dashboard looks at >= 4.5:1 AA for text, status, button states, and Keeper chips on bg-0..2', () => {
  const solidFg = /\.btn-primary\.ap-danger-solid\s*\{[^}]*\bcolor:\s*([^;]+);/.exec(shellCss)?.[1]?.trim()
  const solidRest = /\.btn-primary\.ap-danger-solid\s*\{[^}]*\bbackground:\s*([^;]+);/.exec(shellCss)?.[1]?.trim()
  const solidHover = /\.btn-primary\.ap-danger-solid:hover[^{]*\{[^}]*\bbackground:\s*([^;]+);/.exec(shellCss)?.[1]?.trim()
  const solidActive = /\.btn-primary\.ap-danger-solid:active[^{]*\{[^}]*\bbackground:\s*([^;]+);/.exec(shellCss)?.[1]?.trim()
  if (!solidFg || !solidRest || !solidHover || !solidActive) {
    throw new Error('Missing solid danger button colors in shell.css')
  }

  for (const look of PICTURE_THEMES) {
    const base = THEMES[look].scheme
    const lookup = makeThemeLookup(base, parseLookTheme(look))
    const bg0 = resolveColorOverBg(lookup('bg-0'), [0, 0, 0], lookup)
    const solidFgRgb = resolveColorOverBg(solidFg, bg0, lookup)
    for (const [state, expr] of [['rest', solidRest], ['hover', solidHover], ['active', solidActive]] as const) {
      expect(
        contrastRatio(solidFgRgb, resolveColorOverBg(expr, bg0, lookup)),
        `look:${look} .ap-danger-solid ${state}`,
      ).toBeGreaterThanOrEqual(4.5)
    }

    for (const panel of ['bg-0', 'bg-1', 'bg-2'] as const) {
      const bg = resolveColorOverBg(lookup(panel), [0, 0, 0], lookup)
      for (const fgTok of ['fg-1', 'fg-2', 'fg-3', 'ok-fg', 'warn-fg', 'err-fg', 'info-fg', 'stalled-fg', 'idle-fg'] as const) {
        expect(
          contrastRatio(resolveColorOverBg(lookup(fgTok), bg, lookup), bg),
          `look:${look} ${fgTok} on ${panel}`,
        ).toBeGreaterThanOrEqual(4.5)
      }
      const idleSoftBg = resolveColorOverBg(lookup('idle-soft'), bg, lookup)
      expect(
        contrastRatio(resolveColorOverBg(lookup('idle-fg'), bg, lookup), idleSoftBg),
        `look:${look} idle-fg over idle-soft on ${panel}`,
      ).toBeGreaterThanOrEqual(4.5)
      expect(
        contrastRatio(resolveColorOverBg(lookup('err'), bg, lookup), bg),
        `look:${look} err on ${panel}`,
      ).toBeGreaterThanOrEqual(4.5)
      for (const [fgTok, bgTok] of [
        ['button-primary-fg', 'button-primary-bg'],
        ['button-primary-fg', 'button-primary-bg-hover'],
        ['button-primary-fg', 'button-primary-bg-pressed'],
        ['button-danger-fg', 'button-danger-bg-hover'],
        ['button-danger-fg', 'button-danger-bg-pressed'],
        ['button-ok-fg', 'button-ok-bg-hover'],
        ['button-ok-fg', 'button-ok-bg-pressed'],
        ['button-warn-fg', 'button-warn-bg-hover'],
        ['button-warn-fg', 'button-warn-bg-pressed'],
        ['fg-1', 'button-subtle-bg-pressed'],
        ['button-ghost-fg', 'button-ghost-bg-pressed'],
      ] as const) {
        expect(
          contrastRatio(resolveColorOverBg(lookup(fgTok), bg, lookup), resolveColorOverBg(lookup(bgTok), bg, lookup)),
          `look:${look} ${fgTok} on ${bgTok} (${panel})`,
        ).toBeGreaterThanOrEqual(4.5)
      }
      for (let i = 1; i <= 12; i++) {
        const chipBg = resolveColorOverBg(lookup(`k-${i}-soft`), bg, lookup)
        expect(
          contrastRatio(resolveColorOverBg(lookup(`k-${i}`), bg, lookup), chipBg),
          `look:${look} k-${i} over k-${i}-soft on ${panel}`,
        ).toBeGreaterThanOrEqual(4.5)
      }
    }
  }
})

function makeThemeLookup(
  id: 'dark' | 'light' | 'high-contrast-dark' | 'high-contrast-light',
  overrides: Readonly<Record<string, string>> = {},
): (name: string) => string {
  const byId = new Map(source.themes.map((theme) => [theme.id, theme]))
  // Mirror the real CSS cascade in tokens.generated.css:
  // `[data-theme="light"][data-contrast="high"]` matches :root, [data-theme="light"],
  // :root[data-contrast="high"], and [data-theme="light"][data-contrast="high"].
  const layers = id === 'dark'
    ? [ALL]
    : id === 'light'
      ? [ALL, byId.get('light')!.tokens]
      : id === 'high-contrast-dark'
        ? [ALL, byId.get('high-contrast-dark')!.tokens]
        : [ALL, byId.get('light')!.tokens, byId.get('high-contrast-dark')!.tokens, byId.get('high-contrast-light')!.tokens]
  const resolved = new Map<string, string>()
  for (const layer of layers) {
    for (const token of layer) resolved.set(token.name, token.value)
  }
  for (const [name, value] of Object.entries(overrides)) resolved.set(name, value)
  return (name: string) => {
    const value = resolved.get(name)
    if (value === undefined) throw new Error(`Missing ${name} in ${id}`)
    return value
  }
}

function parseUserPrefsPreset(preset: 'paper-sepia' | 'ash' | 'midnight'): Record<string, string> {
  const re = new RegExp(`:root\\[data-theme-preset="${preset}"\\][^{]*\\{([^}]*)\\}`)
  const body = re.exec(userPrefsCss)?.[1]
  if (!body) throw new Error(`Missing ${preset} preset block in user-prefs.css`)
  const map: Record<string, string> = {}
  for (const match of body.matchAll(/--([a-z0-9-]+)\s*:\s*([^;]+);/g)) {
    map[match[1]!] = match[2]!.trim()
  }
  return map
}

it('keeps Keeper chips (k-1..k-12) at >= 4.5:1 AA across all 4 core themes, hcDark/hcLight brass-3 >= 4.5:1 under real CSS cascade, and warm light shadows', () => {
  const hcDarkNames = new Set(source.themes.find((theme) => theme.id === 'high-contrast-dark')!.tokens.map((t) => t.name))
  const hcLightNames = new Set(source.themes.find((theme) => theme.id === 'high-contrast-light')!.tokens.map((t) => t.name))
  expect([...hcDarkNames].filter((name) => !hcLightNames.has(name))).toEqual([])

  for (const id of ['dark', 'light', 'high-contrast-dark', 'high-contrast-light'] as const) {
    const lookup = makeThemeLookup(id)
    const panels = id === 'dark' ? (['bg-0', 'bg-1', 'bg-2'] as const) : (['bg-0', 'bg-1', 'bg-2', 'bg-3'] as const)
    for (const panel of panels) {
      const bg = oklchToSrgb(lookup(panel))
      for (let i = 1; i <= 12; i++) {
        const chipBg = resolveColorOverBg(lookup(`k-${i}-soft`), bg, lookup)
        const fg = oklchToSrgb(lookup(`k-${i}`))
        expect(contrastRatio(fg, chipBg), `${id} k-${i} over k-${i}-soft on ${panel}`).toBeGreaterThanOrEqual(4.5)
      }
    }
  }

  for (const id of ['high-contrast-dark', 'high-contrast-light'] as const) {
    const lookup = makeThemeLookup(id)
    for (const panel of ['bg-0', 'bg-1', 'bg-2', 'bg-3'] as const) {
      expect(
        contrastRatio(oklchToSrgb(lookup('brass-3')), oklchToSrgb(lookup(panel))),
        `${id} brass-3 on ${panel}`,
      ).toBeGreaterThanOrEqual(4.5)
    }
  }

  const darkLookup = makeThemeLookup('dark')
  const lightLookup = makeThemeLookup('light')
  for (const shadow of ['shadow-1', 'shadow-2', 'shadow-3'] as const) {
    expect(lightLookup(shadow), `light overrides ${shadow}`).not.toBe(darkLookup(shadow))
  }
})

it('keeps paper-sepia, ash, and midnight presets at >= 4.5:1 AA for Keeper chips and pressed buttons (including primary), and >= 3:1 for input-edge-border', () => {
  for (const [preset, base] of [['paper-sepia', 'light'], ['ash', 'dark'], ['midnight', 'dark']] as const) {
    const lookup = makeThemeLookup(base, parseUserPrefsPreset(preset))
    for (const panel of ['bg-0', 'bg-1', 'bg-2'] as const) {
      const bg = oklchToSrgb(lookup(panel))
      const edge = resolveColorOverBg(lookup('input-edge-border'), bg, lookup)
      expect(contrastRatio(edge, bg), `${preset} input-edge-border on ${panel}`).toBeGreaterThanOrEqual(3)

      const primaryRest = resolveColorOverBg(lookup('button-primary-bg'), bg, lookup)
      const primaryHover = resolveColorOverBg(lookup('button-primary-bg-hover'), bg, lookup)
      const primaryPressed = resolveColorOverBg(lookup('button-primary-bg-pressed'), bg, lookup)
      const primaryFg = resolveColorOverBg(lookup('button-primary-fg'), bg, lookup)
      expect(primaryPressed, `${preset} primary pressed != rest on ${panel}`).not.toEqual(primaryRest)
      expect(primaryPressed, `${preset} primary pressed != hover on ${panel}`).not.toEqual(primaryHover)
      expect(contrastRatio(primaryFg, primaryPressed), `${preset} button-primary-fg on button-primary-bg-pressed (${panel})`).toBeGreaterThanOrEqual(4.5)

      for (let i = 1; i <= 12; i++) {
        const chipBg = resolveColorOverBg(lookup(`k-${i}-soft`), bg, lookup)
        expect(
          contrastRatio(oklchToSrgb(lookup(`k-${i}`)), chipBg),
          `${preset} k-${i} over k-${i}-soft on ${panel}`,
        ).toBeGreaterThanOrEqual(4.5)
      }

      for (const [fgName, bgName] of [
        ['button-danger-fg', 'button-danger-bg-pressed'],
        ['button-ok-fg', 'button-ok-bg-pressed'],
        ['button-warn-fg', 'button-warn-bg-hover'],
        ['button-warn-fg', 'button-warn-bg-pressed'],
      ] as const) {
        const fgRgb = resolveColorOverBg(lookup(fgName), bg, lookup)
        const btnBg = resolveColorOverBg(lookup(bgName), bg, lookup)
        expect(contrastRatio(fgRgb, btnBg), `${preset} ${fgName} on ${bgName} (${panel})`).toBeGreaterThanOrEqual(4.5)
      }
    }
    if (preset === 'ash' || preset === 'paper-sepia') {
      const bg4 = oklchToSrgb(lookup('bg-4'))
      expect(contrastRatio(oklchToSrgb(lookup('fg-3')), bg4), `${preset} fg-3 on bg-4`).toBeGreaterThanOrEqual(4.5)
    }
  }
})

it('keeps brass-1 and brass-2 at >= 4.5:1 AA over brass-soft across the full 23 themes/looks x 5 accents matrix', () => {
  const accents = ['brass', 'steel', 'jade', 'rose', 'iris'] as const
  const surfaces: ReadonlyArray<{
    readonly label: string
    readonly base: 'dark' | 'light' | 'high-contrast-dark' | 'high-contrast-light'
    readonly scheme: 'dark' | 'light'
    readonly preset?: 'paper-sepia' | 'ash' | 'midnight'
    readonly look?: PictureTheme
  }> = [
    { label: 'dark', base: 'dark', scheme: 'dark' },
    { label: 'light', base: 'light', scheme: 'light' },
    { label: 'high-contrast-dark', base: 'high-contrast-dark', scheme: 'dark' },
    { label: 'high-contrast-light', base: 'high-contrast-light', scheme: 'light' },
    { label: 'paper-sepia', base: 'light', scheme: 'light', preset: 'paper-sepia' },
    { label: 'ash', base: 'dark', scheme: 'dark', preset: 'ash' },
    { label: 'midnight', base: 'dark', scheme: 'dark', preset: 'midnight' },
    ...PICTURE_THEMES.map((look) => ({
      label: `look:${look}`,
      base: THEMES[look].scheme,
      scheme: THEMES[look].scheme,
      look,
    })),
  ]

  for (const surface of surfaces) {
    const surfaceOverrides = surface.preset
      ? parseUserPrefsPreset(surface.preset)
      : surface.look
        ? parseLookTheme(surface.look)
        : {}
    for (const accent of accents) {
      const accentOverrides = parseUserPrefsAccent(accent, surface.scheme)
      const lookAccentOverrides = surface.look ? parseLookAccentOverrides(surface.look, accent) : {}
      const lookup = makeThemeLookup(surface.base, {
        ...surfaceOverrides,
        ...accentOverrides,
        ...lookAccentOverrides,
      })
      for (const panel of ['bg-0', 'bg-1', 'bg-2', 'bg-3'] as const) {
        const bg = resolveColorOverBg(lookup(panel), [0, 0, 0], lookup)
        const softBg = resolveColorOverBg(lookup('brass-soft'), bg, lookup)
        for (const token of ['brass-1', 'brass-2'] as const) {
          expect(
            contrastRatio(resolveColorOverBg(lookup(token), bg, lookup), softBg),
            `${surface.label}+${accent} ${token} over brass-soft on ${panel}`,
          ).toBeGreaterThanOrEqual(4.5)
        }
      }
    }
  }
})
