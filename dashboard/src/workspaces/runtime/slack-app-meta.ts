// One Slack app row as Settings → Connectors and a Keeper's config tab show it.
//
// The workspace and bot: a name Slack gave (auth.test `team`, bots.info
// `bot.name`) is shown with its id on hover for debugging; without a name, or
// with one that is only white space, the id itself is shown.

import type { ReactElement, ReactNode } from 'react'
import type { SlackAppPhase, SlackAppRow } from '../../api/schemas/gate-connectors'
import { html } from '../../lib/html'
import { SLACK_AGENT_BOT_SCOPES } from './slack-agent-manifest'

/** The guide in Settings → 외부 연결 → Slack that a Keeper's own Slack card sends a person to. */
export const SLACK_SIGN_IN_SETUP = 'Slack 로그인으로 주인(일을 시킬 사람) 등록하기 (선택)'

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
  verifying: { label: '확인 중', tone: 'warn', warnRow: false },
  open: { label: '재연결 중', tone: 'warn', warnRow: true },
  closed: { label: '닫힘', tone: 'bad', warnRow: true },
  refused: { label: '거절됨', tone: 'bad', warnRow: true },
}

export function slackAppPhaseView(app: SlackAppRow): SlackAppPhaseView {
  if (app.phase === 'open' && app.connected) {
    return { label: '연결됨', tone: 'ok', warnRow: false }
  }
  return SLACK_APP_PHASE_VIEW[app.phase]
}

/**
 * The manifest's bot scopes that Slack did not grant the app's bot token,
 * in the manifest's order. `null` when the app has not opened or its answer
 * had no scope header: what it lacks is unknown, not nothing.
 */
export function slackAppMissingScopes(app: SlackAppRow): readonly string[] | null {
  if (app.granted_scopes === null) return null
  const granted = new Set(app.granted_scopes)
  return SLACK_AGENT_BOT_SCOPES.filter((scope) => !granted.has(scope))
}

/**
 * Which scopes the app lacks and how an operator adds them, or `null` when it
 * lacks none the manifest asks for or what it lacks is unknown. Slack named
 * the granted scopes when the app last opened, so saving the tokens again
 * reads them anew.
 */
export function slackAppMissingScopesNote(app: SlackAppRow): ReactElement | null {
  const missing = slackAppMissingScopes(app)
  if (missing === null || missing.length === 0) return null
  return html`
    <p className="ap-service-note" data-testid="slack-app-missing-scopes">
      Slack 이 이 앱의 봇 토큰에 주지 않은 권한이 ${missing.length}개 있습니다:${' '}
      <code>${missing.join(', ')}</code>.
      앱이 열릴 때 Slack 이 알려 준 권한과 견준 목록입니다. api.slack.com 의 앱 설정에서 권한을
      더하고 워크스페이스에 다시 설치한 뒤, 앱 토큰과 봇 토큰을 다시 넣어 저장하세요.
    </p>
  `
}
