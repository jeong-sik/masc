// One Slack app row as Settings → Connectors, Runtime → Tools and a Keeper's
// config tab show it.
//
// The workspace and bot: a name Slack gave (auth.test `team`, bots.info
// `bot.name`) is shown with its id on hover for debugging; without a name, or
// with one that is only white space, the id itself is shown.

import type { ReactElement, ReactNode } from 'react'
import type { GateConnectorRow, SlackAppPhase, SlackAppRow } from '../../api/schemas/gate-connectors'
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

export interface SlackAppPhaseView {
  readonly label: string
  readonly tone: 'ok' | 'warn' | 'bad' | null
  /** The row needs the operator: it is not answering, or it stopped. */
  readonly warnRow: boolean
}

const SLACK_APP_PHASE_VIEW: Readonly<Record<SlackAppPhase, SlackAppPhaseView>> = {
  not_configured: { label: '미설정', tone: null, warnRow: false },
  verifying: { label: '확인 중', tone: 'warn', warnRow: false },
  open: { label: '재연결 중', tone: 'warn', warnRow: true },
  closed: { label: '닫힘', tone: 'bad', warnRow: true },
  rows_remain: { label: '공용 봇과 겹침', tone: 'warn', warnRow: true },
  refused: { label: '거절됨', tone: 'bad', warnRow: true },
}

export function slackAppPhaseView(app: SlackAppRow): SlackAppPhaseView {
  if (app.phase === 'open' && app.connected) {
    return { label: '연결됨', tone: 'ok', warnRow: false }
  }
  return SLACK_APP_PHASE_VIEW[app.phase]
}

export interface SlackAppOverlap {
  readonly channels: readonly string[]
  readonly directMessages: readonly string[]
}

/**
 * The shared rows a `rows_remain` app still waits on, checked against the live
 * channel and DM stores. The app's own lists were read when it stopped, so a
 * row unbound since then is neither shown nor sent again: the unbind route
 * would answer 404. A store that could not be read keeps the app's own list.
 */
export function liveRemainingOverlap(row: GateConnectorRow, app: SlackAppRow): SlackAppOverlap {
  const owner = app.keeper_name
  if (!owner) {
    return { channels: app.remaining_channels, directMessages: app.remaining_direct_messages }
  }
  const bindings = row.bindings
  const dmRows = row.directMessages?.rows
  return {
    channels: bindings.kind === 'read'
      ? app.remaining_channels.filter((channelId) =>
          bindings.rows.some((b) => b.channel_id === channelId && b.keeper_name === owner),
        )
      : app.remaining_channels,
    directMessages: dmRows?.kind === 'read'
      ? app.remaining_direct_messages.filter((teamId) =>
          dmRows.rows.some((d) => d.team_id === teamId && d.keeper_name === owner),
        )
      : app.remaining_direct_messages,
  }
}
