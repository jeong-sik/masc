// One Slack app row as Settings → Connectors and a Keeper's config tab show it.
//
// The workspace and bot: a name Slack gave (auth.test `team`, bots.info
// `bot.name`) is shown with its id on hover for debugging; without a name, or
// with one that is only white space, the id itself is shown.

import type { ReactElement, ReactNode } from 'react'
import type { SlackAppPhase, SlackAppRow } from '../../api/schemas/gate-connectors'
import { html } from '../../lib/html'
import { SLACK_BOT_OPTIONS, SLACK_REQUIRED_BOT_SCOPES } from './slack-agent-manifest'

/** The guide in Settings → 메신저 · 웹훅 → Slack that a Keeper's own Slack card sends a person to. */
export const SLACK_SIGN_IN_SETUP = 'Slack 로그인으로도 주인을 등록하게 하기 (선택)'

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

/** No scope header means the current grant is unknown. */
export function slackAppMissingScopes(app: SlackAppRow) {
  if (app.granted_scopes === null) return null
  const granted = new Set(app.granted_scopes)
  return {
    required: SLACK_REQUIRED_BOT_SCOPES.filter(scope => !granted.has(scope)),
    optional: SLACK_BOT_OPTIONS.filter(option => !granted.has(option.scope)),
  }
}

export function slackAppMissingScopesNote(app: SlackAppRow): ReactElement | null {
  const missing = slackAppMissingScopes(app)
  if (!missing || (!missing.required.length && !missing.optional.length)) return null
  return html`
    <div className="ap-service-note kp-slack-scopes">
      ${missing.required.length > 0 && html`
        <p data-testid="slack-app-missing-scopes">
          Keeper 앱의 필수 권한이 빠졌습니다. <code>${missing.required.join(', ')}</code>
          ${' '}api.slack.com에서 해당 권한을 더하고 워크스페이스에 다시 설치한 뒤,
          앱 토큰과 봇 토큰을 다시 넣어 저장하세요.
        </p>
      `}
      ${missing.optional.length > 0 && html`
        <details data-testid="slack-app-optional-scopes">
          <summary>부여하지 않은 선택 권한 ${missing.optional.length}개</summary>
          <p>아래 기능이 필요할 때만 Slack 앱의 권한과 이벤트를 설정하세요.</p>
          <ul>
            ${missing.optional.map(option => html`
              <li key=${option.scope}>${option.label} · <code>${option.scope}</code>
                ${'event' in option && html` · <code>${option.event}</code>`}
              </li>
            `)}
          </ul>
        </details>
      `}
    </div>
  `
}
