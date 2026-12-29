import { describe, it, expect } from 'vitest'
import { source } from './source'
import { contrastRatio, type Rgb } from '../../src/lib/srgb-contrast'

const ALL = [...source.raw, ...source.semantic]

describe('design-system tokens (source.ts)', () => {
  it('every token name is a valid CSS custom-property ident', () => {
    const bad = ALL.filter((t) => !/^[a-z0-9_-]+$/i.test(t.name)).map((t) => t.name)
    expect(bad).toEqual([])
  })

  it('emits zero duplicate token names', () => {
    const counts = new Map<string, number>()
    for (const t of ALL) counts.set(t.name, (counts.get(t.name) ?? 0) + 1)
    const dupes = [...counts.entries()].filter(([, c]) => c > 1).map(([name]) => name)
    expect(dupes).toEqual([])
  })
})

// Measure the border against the panel it sits on. An empty control needs
// a visible edge even when it has no text or placeholder.
function oklchToSrgb(value: string): Rgb {
  const match = value.match(/^oklch\(\s*([\d.]+)\s+([\d.]+)\s+([\d.]+)\s*\)$/)
  if (!match) throw new Error(`Expected oklch() token value, got: ${value}`)
  const L = Number(match[1])
  const C = Number(match[2])
  const H = Number(match[3]) * (Math.PI / 180)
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
