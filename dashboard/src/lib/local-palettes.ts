import { PICTURE_THEMES, THEMES, THEME_PRESETS, type ThemePreset } from './appearance-names'
import { type BilingualCopy } from './copy'
import { err, ok, type Result } from './result'
import { isRecord } from './type-guards'

const BASES = ['dark', 'light', ...PICTURE_THEMES] as const
type Base = typeof BASES[number]
export type PaletteKey = `palette:${string}`
export type ThemeChoice = ThemePreset | PaletteKey

/** A palette is data. Its base provides any artwork, typography and motion. */
export interface LocalPalette {
  readonly id: string
  readonly name: string
  readonly base: Base
  readonly background: string
  readonly panel: string
  readonly text: string
  readonly accent: string
  readonly action: string
}

export function paletteKey(palette: LocalPalette): PaletteKey {
  return `palette:${palette.id}`
}

/** Names are chosen by the file author. Only the ID distinguishes two saved
 * palettes with the same name, including in a command or a screen reader. */
export function paletteLabel(palette: LocalPalette): string {
  return `${palette.name} · ${palette.id}`
}

export function parseChoice(raw: unknown, palettes: readonly LocalPalette[], fallback: ThemeChoice): ThemeChoice {
  const preset = THEME_PRESETS.find(key => key === raw)
  if (preset) return preset
  const local = palettes.find(p => paletteKey(p) === raw)
  return local ? paletteKey(local) : fallback
}

interface MenuChoice {
  readonly key: ThemeChoice
  readonly base: ThemePreset
  readonly name: BilingualCopy
  readonly keywords: readonly string[]
}

const BUILT_INS = THEME_PRESETS.map(key => ({ key, base: key, ...THEMES[key] }))

function paletteChoice(p: LocalPalette): MenuChoice {
  const label = paletteLabel(p)
  return { key: paletteKey(p), base: p.base, name: { ko: label, en: label }, keywords: [p.name, p.id] }
}

export function themeMenu(palettes: readonly LocalPalette[]): readonly MenuChoice[] {
  return [...BUILT_INS, ...palettes.map(paletteChoice)]
}

export function selectedChoice(prefs: { theme: ThemeChoice; palettes: readonly LocalPalette[] }): MenuChoice {
  const preset = BUILT_INS.find(c => c.key === prefs.theme)
  if (preset) return preset
  const local = prefs.palettes.find(p => paletteKey(p) === prefs.theme)
  return local ? paletteChoice(local) : { key: 'dark', base: 'dark', ...THEMES.dark }
}

const HEX = /^#[0-9a-f]{6}$/i
const SLUG = /^[a-z0-9][a-z0-9-]{0,39}$/
const LOCAL_COLORS = ['background', 'panel', 'text', 'accent', 'action'] as const
const PALETTE_KEYS = ['id', 'name', 'base', ...LOCAL_COLORS] as const satisfies readonly (keyof LocalPalette)[]
const BODY_CONTRAST = 7
const ACTION_CONTRAST = 4.5

export function samePalette(a: LocalPalette, b: LocalPalette): boolean {
  return PALETTE_KEYS.every(key => a[key] === b[key])
}

function luminance(hex: string): number {
  const channel = (offset: number) => {
    const srgb = Number.parseInt(hex.slice(offset, offset + 2), 16) / 255
    return srgb <= 0.04045 ? srgb / 12.92 : ((srgb + 0.055) / 1.055) ** 2.4
  }
  return 0.2126 * channel(1) + 0.7152 * channel(3) + 0.0722 * channel(5)
}

function color(x: unknown): x is string {
  return typeof x === 'string' && HEX.test(x)
}

export type PaletteError = 'format' | 'contrast' | 'duplicate' | 'read' | 'size' | 'storage' | 'changed'

export function parsePalette(raw: unknown): Result<LocalPalette, PaletteError> {
  if (!isRecord(raw) || Object.keys(raw).length !== PALETTE_KEYS.length
      || !PALETTE_KEYS.every(key => Object.hasOwn(raw, key))) return err('format')
  const { id, name, background, panel, text, accent, action } = raw
  const base = BASES.find(candidate => candidate === raw.base)
  if (!base || typeof id !== 'string' || !SLUG.test(id)
      || typeof name !== 'string' || !name.trim() || name.length > 60 || /[\p{Cc}\p{Cf}]/u.test(name)
      || !color(background) || !color(panel) || !color(text) || !color(accent) || !color(action)) {
    return err('format')
  }
  const light = THEMES[base].scheme === 'light'
  for (const surface of [background, panel]) {
    const paper = luminance(surface) + 0.05
    const ratio = (ink: string) => {
      const glyph = luminance(ink) + 0.05
      return light ? paper / glyph : glyph / paper
    }
    if (ratio(text) < BODY_CONTRAST || ratio(accent) < ACTION_CONTRAST || ratio(action) < ACTION_CONTRAST) {
      return err('contrast')
    }
  }
  return ok({ id, name: name.trim(), base, background, panel, text, accent, action })
}

export function applyLocalPalette(root: HTMLElement, palette: LocalPalette | undefined): void {
  if (palette) root.dataset.localPalette = palette.id
  else delete root.dataset.localPalette
  for (const key of LOCAL_COLORS) {
    const property = `--palette-${key}`
    if (palette) root.style.setProperty(property, palette[key])
    else root.style.removeProperty(property)
  }
}
