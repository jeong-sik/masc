import { html } from '../../lib/html'
import { authSession, canAccessAdmin } from '../../core/auth'
import { resolveCopy } from '../../lib/copy'
import { settingsPagePath, settingsPageTitle, settingsSectionTitle, type SettingsPageId } from './settings-catalog'

/** The way from a screen to the settings that change it, under the name the settings give the page or the section.
 *  Nothing for a person who may not open the settings. */
export function SettingsLink(props: {
  readonly page: SettingsPageId
  /** One section of the page, which opens with it. */
  readonly section?: string
  readonly className?: string
  /** For a form that would lose what a person typed. */
  readonly newTab?: boolean
}) {
  if (!canAccessAdmin(authSession.value)) return null
  const title = props.section === undefined ? settingsPageTitle(props.page) : settingsSectionTitle(props.page, props.section)
  return html`
    <a
      className=${props.className}
      href=${`#${settingsPagePath(props.page, props.section)}`}
      target=${props.newTab ? '_blank' : undefined}
      rel=${props.newTab ? 'noopener' : undefined}
    >${resolveCopy({ ko: `${title.ko} 설정`, en: `${title.en} settings` })} ${props.newTab ? '↗' : '→'}</a>
  `
}
