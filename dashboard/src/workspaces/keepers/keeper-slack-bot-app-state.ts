/**
 * What the Keeper's own-bot section says about the bot and the connector:
 * the bot's phase, its workspace and bot names, and why the connector cannot
 * take a new bot now.
 */

import type { ReactElement } from 'react'
import type { GateConnectorRow, SlackAppRow } from '../../api/schemas/gate-connectors'
import { html } from '../../lib/html'
import { slackAppMeta, slackAppMissingScopesNote, slackAppPhaseView } from '../runtime/slack-app-meta'
import { configInvalidReason, isConnectorDisabled } from '../settings/connector-status'

/** Why the connector cannot take a new bot now, or `null` when it can. */
export function slackBotUnavailableReason(row: GateConnectorRow): string | null {
  if (isConnectorDisabled(row)) return 'Slack 커넥터가 꺼져 있어 전용 봇을 등록할 수 없습니다.'
  const invalid = configInvalidReason(row)
  return invalid === null ? null : `Slack 커넥터 설정 오류: ${invalid}`
}

/** The bot's phase and names. */
export function slackBotAppState(app: SlackAppRow): ReactElement {
  const phase = slackAppPhaseView(app)
  const meta = slackAppMeta(app)
  return html`
    <div className="kp-slack-bot-app" data-testid="keeper-slack-bot-app" data-phase=${app.phase}>
      <div className="identity-named">
        <span className="kp-pill" data-tone=${phase.tone ?? undefined}>${phase.label}</span>
        ${meta.length > 0 && html`<span className="ap-service-note" data-testid="keeper-slack-bot-meta">${meta}</span>`}
      </div>
      ${app.error && html`<p className="ap-error">${app.error}</p>`}
      ${slackAppMissingScopesNote(app)}
    </div>
  `
}
