import { html } from '../../lib/html'
import { authSession, canAccessAdmin } from '../../core/auth'
import { resolveCopy } from '../../lib/copy'
import { settingsPagePath, settingsPageTitle, type SettingsPageId } from './settings-catalog'

/** The way from a screen to the settings page that changes it, under the name the settings menu gives that page.
 *  Nothing for a person who may not open the settings. */
export function SettingsLink(props: {
  readonly page: SettingsPageId
  readonly className?: string
  /** For a form that would lose what a person typed. */
  readonly newTab?: boolean
}) {
  if (!canAccessAdmin(authSession.value)) return null
  const title = settingsPageTitle(props.page)
  return html`
    <a
      className=${props.className}
      href=${`#${settingsPagePath(props.page)}`}
      target=${props.newTab ? '_blank' : undefined}
      rel=${props.newTab ? 'noopener' : undefined}
    >${resolveCopy({ ko: `${title.ko} 설정`, en: `${title.en} settings` })} ${props.newTab ? '↗' : '→'}</a>
  `
}
