import type { ReactNode } from 'react'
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
  /** Drawn in place of the words, which stay the link's name. */
  readonly icon?: ReactNode
  /** For a form that would lose what a person typed. */
  readonly newTab?: boolean
  /** The page keeps things of its own rather than settings, so its name stands alone. */
  readonly nameOnly?: boolean
}) {
  if (!canAccessAdmin(authSession.value)) return null
  const title = props.section === undefined ? settingsPageTitle(props.page) : settingsSectionTitle(props.page, props.section)
  const words = resolveCopy(props.nameOnly ? title : { ko: `${title.ko} 설정`, en: `${title.en} settings` })
  return html`
    <a
      className=${props.className}
      aria-label=${props.icon ? words : undefined}
      title=${props.icon ? words : undefined}
      href=${`#${settingsPagePath(props.page, props.section)}`}
      target=${props.newTab ? '_blank' : undefined}
      rel=${props.newTab ? 'noopener' : undefined}
    >${props.icon ?? `${words} ${props.newTab ? '↗' : '→'}`}</a>
  `
}
