import { THEMES, THEME_PRESETS, type ThemePreset } from './appearance-names'
import { type BilingualCopy } from './copy'
import { PALETTE_COLORS, type LocalPalette } from './palette-format'

export type PaletteKey = `palette:${string}`
export type ThemeChoice = ThemePreset | PaletteKey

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

export function paletteVariables(palette: LocalPalette) {
  return Object.fromEntries(PALETTE_COLORS.map(key => [`--palette-${key}`, palette[key]]))
}

export function applyLocalPalette(root: HTMLElement, palette: LocalPalette | undefined): void {
  if (palette) {
    root.dataset.localPalette = palette.id
    for (const [property, value] of Object.entries(paletteVariables(palette))) root.style.setProperty(property, value)
  } else {
    delete root.dataset.localPalette
    for (const key of PALETTE_COLORS) root.style.removeProperty(`--palette-${key}`)
  }
}
