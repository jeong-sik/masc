// One Slack app row as Settings → Connectors, Runtime → Tools and a Keeper's
// config tab show it.
//
// The workspace and bot: a name Slack gave (auth.test `team`, bots.info
// `bot.name`) is shown with its id on hover for debugging; without a name, or
// with one that is only white space, the id itself is shown.

import type { ReactElement, ReactNode } from 'react'
import type { SlackAppPhase, SlackAppRow } from '../../api/schemas/gate-connectors'
import { html } from '../../lib/html'
import { SLACK_LINK_CALLBACK_PATH } from '../account/slack-links-wire'
import { SLACK_AGENT_BOT_SCOPES } from './slack-agent-manifest'

/** Installing the bot and authenticating the owner can involve different people. */
export function slackOwnerSetup(): ReactElement {
  return html`
    <li className="kp-wrap-text">
      <strong>서버 관리자</strong>는 계정 서버의 <code>slack_apps</code>에 앱별 OAuth 설정을 추가합니다.
      ${' '}<code>redirect_uri</code>와 Slack의 <strong>Redirect URLs</strong>에 같은 주소를 입력합니다.
      <code className="block text-xs">${`https://<host>${SLACK_LINK_CALLBACK_PATH}`}</code>
      <code>${'<host>'}</code>에 브라우저로 접속하는 호스트명을 적습니다. HTTPS 포트가 443이 아니면 포트도 붙입니다.
      ${' '}<code>transport.http_base_url</code>을 설정했다면 같은 HTTPS 호스트와 포트를 사용합니다.
      ${' '}설정을 바꾼 뒤 서버를 다시 시작합니다.
    </li>
  `
}

export function slackOwnerRegistration(): ReactElement {
  return html`
    <li>
      <strong>개인 Keeper는 소유자</strong>가, <strong>운영 Keeper는 관리 권한이 있는 Admin</strong>이
      ${' '}Keeper 설정 → 외부 연결 · 시크릿 → Slack 손님에서 주인을 인증합니다.
      ${' '}처음 등록한 주인은 앱을 바꿔도 유지됩니다.
    </li>
  `
}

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
