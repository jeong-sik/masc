import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { describe, it, expect } from 'vitest'
import { source } from './source'
import { contrastRatio, type Rgb } from '../../src/lib/srgb-contrast'

const ALL = [...source.raw, ...source.semantic]
const shellCss = readFileSync(resolve(__dirname, '../../src/styles/shell.css'), 'utf8')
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
  const match = value.match(/^oklch\(\s*([\d.]+)\s+([\d.]+)\s+([\d.]+)\s*\)$/)
  if (!match) throw new Error(`Expected oklch() token value, got: ${value}`)
  return [Number(match[1]), Number(match[2]), Number(match[3])]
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

function resolveColorOverBg(value: string, background: Rgb, lookup: (name: string) => string): Rgb {
  const alias = /^var\(--([a-z0-9-]+)\)$/.exec(value)?.[1]
  if (alias) return resolveColorOverBg(lookup(alias), background, lookup)
  const tint = /^color-mix\(in oklch,\s*var\(--([a-z0-9-]+)\)\s+([\d.]+)%,\s*transparent\)$/.exec(value)
  if (!tint?.[1]) return oklchToSrgb(value)
  const fg = resolveColorOverBg(lookup(tint[1]), background, lookup)
  const alpha = Number(tint[2]) / 100
  const blend = (i: 0 | 1 | 2) => fg[i] * alpha + background[i] * (1 - alpha)
  return [blend(0), blend(1), blend(2)]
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

it('keeps danger, ok, and warn pressed button states distinct from hover and >= 4.5:1 AA on bg-0..2 across all themes', () => {
  const minContrast = 4.5 // WCAG 1.4.3 AA
  const buttons = [
    { tone: 'danger', fg: 'button-danger-fg', hover: 'button-danger-bg-hover', pressed: 'button-danger-bg-pressed' },
    { tone: 'ok', fg: 'button-ok-fg', hover: 'button-ok-bg-hover', pressed: 'button-ok-bg-pressed' },
    { tone: 'warn', fg: 'button-warn-fg', hover: 'button-warn-bg-hover', pressed: 'button-warn-bg-pressed' },
  ] as const
  for (const id of ['dark', 'light', 'high-contrast-dark', 'high-contrast-light'] as const) {
    const theme = source.themes.find((candidate) => candidate.id === id)
    if (id !== 'dark' && !theme) throw new Error(`Missing theme ${id}`)
    const lookup = (name: string) => {
      const token = theme?.tokens.find((t) => t.name === name) ?? ALL.find((t) => t.name === name)
      if (!token) throw new Error(`Missing ${name} in ${id}`)
      return token.value
    }
    for (const { tone, fg, hover, pressed } of buttons) {
      expect(lookup(pressed), `${id} button-${tone}-bg-pressed distinct from hover`).not.toBe(lookup(hover))
      for (const panel of ['bg-0', 'bg-1', 'bg-2']) {
        const bg = oklchToSrgb(lookup(panel))
        const fgRgb = resolveColorOverBg(lookup(fg), bg, lookup)
        const hoverBg = resolveColorOverBg(lookup(hover), bg, lookup)
        const pressedBg = resolveColorOverBg(lookup(pressed), bg, lookup)
        expect(pressedBg, `${id} button-${tone} pressed != hover on ${panel}`).not.toEqual(hoverBg)
        expect(contrastRatio(fgRgb, pressedBg), `${id} button-${tone} pressed on ${panel}`).toBeGreaterThanOrEqual(minContrast)
      }
    }
  }
})

it.each(['dark', 'light', 'high-contrast-dark', 'high-contrast-light'] as const)(
  'keeps the solid danger button pressed text at >= 4.5:1 AA in %s',
  (id) => {
    const foreground = /\.btn-primary\.ap-danger-solid\s*\{[^}]*\bcolor:\s*var\(--([a-z0-9-]+)\)/.exec(shellCss)?.[1]
    const activeRule = /\.btn-primary\.ap-danger-solid:active[^{]*\{([^}]*)\}/.exec(shellCss)?.[1] ?? ''
    const mix = /background:\s*color-mix\(in oklch,\s*var\(--([a-z0-9-]+)\)\s+([\d.]+)%,\s*var\(--([a-z0-9-]+)\)\)/.exec(activeRule)
    if (!foreground || !mix?.[1] || !mix[3]) throw new Error('Missing solid danger button colors in shell.css')

    const theme = source.themes.find((candidate) => candidate.id === id)
    if (id !== 'dark' && !theme) throw new Error(`Missing theme ${id}`)
    const lookup = (name: string) => {
      const token = theme?.tokens.find((t) => t.name === name) ?? ALL.find((t) => t.name === name)
      if (!token) throw new Error(`Missing ${name} in ${id}`)
      return token.value
    }

    const [l1, c1, h1] = parseOklch(lookup(mix[1]))
    const [l2, c2, h2] = parseOklch(lookup(mix[3]))
    const secondWeight = 1 - Number(mix[2]) / 100
    const blend = (first: number, second: number) => first + (second - first) * secondWeight
    // CSS uses the shorter hue arc and borrows the hue of the chromatic color for gray.
    const hueDelta = ((h2 - h1 + 540) % 360) - 180
    const hue = c1 === 0 ? h2 : h1 + (c2 === 0 ? 0 : hueDelta * secondWeight)
    const pressed = oklchChannelsToSrgb(blend(l1, l2), blend(c1, c2), hue)
    expect(contrastRatio(oklchToSrgb(lookup(foreground)), pressed)).toBeGreaterThanOrEqual(4.5)
  },
)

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

function parseUserPrefsPreset(preset: 'paper-sepia' | 'ash'): Record<string, string> {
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

it('keeps paper-sepia and ash presets at >= 4.5:1 AA for Keeper chips and pressed buttons, and >= 3:1 for input-edge-border', () => {
  for (const [preset, base] of [['paper-sepia', 'light'], ['ash', 'dark']] as const) {
    const lookup = makeThemeLookup(base, parseUserPrefsPreset(preset))
    for (const panel of ['bg-0', 'bg-1', 'bg-2'] as const) {
      const bg = oklchToSrgb(lookup(panel))
      const edge = resolveColorOverBg(lookup('input-edge-border'), bg, lookup)
      expect(contrastRatio(edge, bg), `${preset} input-edge-border on ${panel}`).toBeGreaterThanOrEqual(3)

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
  }
})
