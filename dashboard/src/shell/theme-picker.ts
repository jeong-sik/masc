import type { ReactElement } from 'react'
import { AppearancePicker, type PickerControls } from '../components/appearance-picker'
import { PaletteFiles } from '../components/palette-files'
import { ThemeChoices } from '../components/theme-choices'
import { THEME_LABEL } from '../lib/appearance-names'
import { selectedChoice } from '../lib/local-palettes'
import { resolveCopy } from '../lib/copy'
import { html } from '../lib/html'
import { userPrefs } from '../lib/user-prefs'
import { ShellIcon } from './icons'

function options(controls: PickerControls) {
  return html`
    <${ThemeChoices} ...${controls} />
    <${PaletteFiles} />
  `
}

export function ThemePicker(): ReactElement {
  const name = resolveCopy(selectedChoice(userPrefs.value).name)
  const label = resolveCopy(THEME_LABEL)
  return html`
    <${AppearancePicker} className="ap-top-btn dl-trigger" label=${`${label} · ${name}`} options=${options}
      title=${resolveCopy({ ko: '대시보드 테마', en: 'Dashboard theme' })}>
      <${ShellIcon} name="palette" size=${16} />
      <span className="ap-top-label">${label}</span>
    <//>
  `
}
