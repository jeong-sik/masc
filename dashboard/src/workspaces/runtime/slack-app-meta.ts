// The workspace and bot of one Slack app row, as Settings → Connectors and
// Runtime → Tools both show them. A name Slack gave (auth.test `team`,
// bots.info `bot.name`) is shown with its id on hover for debugging; without
// a name, or with one that is only white space, the id itself is shown.

import type { ReactElement, ReactNode } from 'react'
import type { SlackAppRow } from '../../api/schemas/gate-connectors'
import { html } from '../../lib/html'

function slackAppMetaPart(label: string, name: string | null, id: string | null): ReactElement | null {
  const shown = name?.trim() ?? ''
  if (shown !== '') return html`<span key=${label} title=${id ?? undefined}>${label} ${shown}</span>`
  if (id !== null) return html`<span key=${label} className="mono">${label} ${id}</span>`
  return null
}

/** The parts with their separators, or an empty list when the row names neither. */
export function slackAppMeta(app: SlackAppRow): readonly ReactNode[] {
  const parts = [
    slackAppMetaPart('팀', app.workspace_name, app.workspace_id),
    slackAppMetaPart('봇', app.bot_name, app.bot_user_id),
  ].filter((part): part is ReactElement => part !== null)
  return parts.flatMap((part, index) => (index === 0 ? [part] : [' · ', part]))
}
