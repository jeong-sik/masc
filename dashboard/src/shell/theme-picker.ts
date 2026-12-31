import type { ReactElement } from 'react'
import { AppearancePicker, type PickerControls } from '../components/appearance-picker'
import { ThemeChoices } from '../components/theme-choices'
import { THEME_LABEL } from '../lib/appearance-names'
import { selectedChoice } from '../lib/local-palettes'
import { resolveCopy } from '../lib/copy'
import { html } from '../lib/html'
import { createPreloadableLazy } from '../lib/lazy-component'
import { userPrefs } from '../lib/user-prefs'
import { ShellIcon } from './icons'
import { ShellPart } from './shell-part'

const paletteFiles = createPreloadableLazy(async () => (await import('../components/palette-files')).PaletteFiles)

export function preloadThemePaletteFiles(): Promise<void> {
  return paletteFiles.preload()
}

function options(controls: PickerControls) {
  return html`
    <${ThemeChoices} ...${controls} />
    <${ShellPart} name="내 팔레트">
      <${paletteFiles.Component} />
    <//>
  `
}

export function ThemePicker(): ReactElement {
  const name = resolveCopy(selectedChoice(userPrefs.value).name)
  const label = resolveCopy(THEME_LABEL)
  return html`
    <${AppearancePicker} className="ap-top-btn dl-trigger" label=${`${label} · ${name}`} options=${options}
      onPreload=${() => { void paletteFiles.preload().catch(() => {}) }}
      title=${resolveCopy({ ko: '대시보드 테마', en: 'Dashboard theme' })}>
      <${ShellIcon} name="palette" size=${16} />
      <span className="ap-top-label">${label}</span>
    <//>
  `
}
