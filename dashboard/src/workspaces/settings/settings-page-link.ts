import type { ReactNode } from 'react'
import { html } from '../../lib/html'
import { authSession, canAccessAdmin } from '../../core/auth'
import { resolveCopy } from '../../lib/copy'
import { settingsPagePath, settingsPageTitle, type SettingsPageId } from './settings-page-titles'

/** Lightweight page-level Settings link for boot shell surfaces (avoids pulling `settings-catalog.ts`). */
export function SettingsPageLink(props: {
  readonly page: SettingsPageId
  readonly className?: string
  readonly icon?: ReactNode
  readonly newTab?: boolean
  readonly nameOnly?: boolean
}) {
  if (!canAccessAdmin(authSession.value)) return null
  const title = settingsPageTitle(props.page)
  const words = resolveCopy(props.nameOnly ? title : { ko: `${title.ko} 설정`, en: `${title.en} settings` })
  return html`
    <a
      className=${props.className}
      aria-label=${props.icon ? words : undefined}
      title=${props.icon ? words : undefined}
      href=${`#${settingsPagePath(props.page)}`}
      target=${props.newTab ? '_blank' : undefined}
      rel=${props.newTab ? 'noopener' : undefined}
    >${props.icon ?? `${words} ${props.newTab ? '↗' : '→'}`}</a>
  `
}
