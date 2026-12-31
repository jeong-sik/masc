import { createContext, useContext, useId, type ComponentType, type ReactElement } from 'react'
import { COLOR_THEMES, PICTURE_THEMES, THEME_LABEL, THEMES, isPictureTheme, type ThemePreset } from '../lib/appearance-names'
import { resolveCopy } from '../lib/copy'
import { html } from '../lib/html'
import { paletteKey, paletteLabel, paletteVariables } from '../lib/local-palettes'
import { preloadLookTheme } from '../lib/look-theme-loader'
import type { LocalPalette } from '../lib/palette-format'
import { contrastHidesArtwork, resolveThemePreset, updateUserPrefs, userPrefs, type AccentId } from '../lib/user-prefs'
import { AppearanceOptions, type PickerControls } from './appearance-picker'

const ILLUSTRATED = ['dark', ...PICTURE_THEMES] as const
const OTHER_COLORS = COLOR_THEMES.filter(id => id !== 'dark')

/** A host may offer more palettes. Browsing them must not change the saved choice. */
export type PaletteOfferProps = Partial<Pick<PickerControls, 'onChoose'>>
export const PaletteContributions = createContext<ComponentType<PaletteOfferProps> | null>(null)

function preview(theme: ThemePreset, accent: AccentId, palette?: LocalPalette): ReactElement {
  if (!palette && isPictureTheme(theme)) {
    return html`<span className="dl-print dl-thumbnail" aria-hidden="true"></span>`
  }
  const preset = resolveThemePreset(theme)
  const sample = {
    'data-sample-scheme': THEMES[preset].scheme,
    'data-sample-preset': palette ? undefined : preset,
    'data-sample-accent': accent,
    'aria-hidden': true,
  }
  if (!palette && theme === 'dark') {
    return html`<span className="dl-print dl-thumbnail" ...${sample}></span>`
  }
  const colours = palette && paletteVariables(palette)
  return html`
    <span className="up-swatch-preview" ...${sample} data-palette-sample=${palette ? true : undefined} style=${colours}>
      <span className="up-swatch-bar" />
      <span className="up-swatch-bar up-swatch-bar--short" />
    </span>
  `
}

/** Moving focus visits the samples. Only activation changes the saved theme. */
export function ThemeChoices({ selectedRef, onChoose }: Partial<PickerControls>): ReactElement {
  const Contributions = useContext(PaletteContributions)
  const { theme: current, palettes, accent } = userPrefs.value
  const contrastNote = useId()
  const hidden = contrastHidesArtwork.value
  const option = (theme: ThemePreset, palette?: LocalPalette) => {
    const key = palette ? paletteKey(palette) : theme
    const selected = current === key
    const preload = isPictureTheme(theme) ? () => preloadLookTheme(theme) : undefined
    return html`
      <button
        key=${key}
        ref=${selected ? selectedRef : undefined}
        type="button"
        className="up-theme-swatch"
        data-theme-option=${key}
        aria-pressed=${selected}
        aria-describedby=${hidden && (palette || isPictureTheme(theme)) ? contrastNote : undefined}
        onPointerEnter=${preload}
        onPointerDown=${preload}
        onFocus=${preload}
        onClick=${() => {
          if (!selected) updateUserPrefs({ theme: key })
          onChoose?.()
        }}
      >
        ${preview(theme, accent, palette)}
        <span className="up-swatch-label">
          ${palette ? html`<bdi>${paletteLabel(palette)}</bdi>` : resolveCopy(THEMES[theme].name)}
          ${!palette && theme === 'dark' && html`<span className="dl-default">${resolveCopy({ ko: '기본', en: 'Default' })}</span>`}
          ${selected && html`<span className="dl-check" aria-hidden="true">✓</span>`}
        </span>
      </button>
    `
  }
  return html`
    <${AppearanceOptions} label=${resolveCopy(THEME_LABEL)}>
      ${hidden && html`
        <p id=${contrastNote} role="status" className="ap-muted">${resolveCopy({
          ko: '대비 설정을 해제하면 선택한 그림과 팔레트가 다시 보입니다.',
          en: 'Turn off high contrast to see your selected artwork and palette again.',
        })}</p>
      `}
      ${Contributions && html`<${Contributions} onChoose=${onChoose} />`}
      <div className="dl-pictures">${ILLUSTRATED.map(theme => option(theme))}</div>
      <div className="up-theme-grid">${OTHER_COLORS.map(theme => option(theme))}</div>
      ${palettes.length > 0 && html`
        <div className="up-theme-grid dl-local-grid">${palettes.map(p => option(p.base, p))}</div>
      `}
    <//>
  `
}
