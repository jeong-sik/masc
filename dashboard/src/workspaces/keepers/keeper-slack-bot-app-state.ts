/**
 * What the Keeper's own-bot section says about the bot and the connector:
 * the bot's phase, its workspace and bot names, the shared rows that keep it
 * off, and why the connector cannot take a new bot now.
 */

import type { ReactElement } from 'react'
import type { GateConnectorRow, SlackAppRow } from '../../api/schemas/gate-connectors'
import { html } from '../../lib/html'
import {
  slackAppMeta,
  slackAppMissingScopesNote,
  slackAppPhaseView,
  type SlackAppOverlap,
} from '../runtime/slack-app-meta'
import { configInvalidReason, isConnectorDisabled } from '../settings/connector-status'

function overlapWords(overlap: SlackAppOverlap): string {
  const parts: string[] = []
  if (overlap.channels.length > 0) parts.push(`채널 ${overlap.channels.join(', ')}`)
  if (overlap.directMessages.length > 0) parts.push(`DM ${overlap.directMessages.join(', ')}`)
  return parts.join(' · ')
}

/** Why the connector cannot take a new bot now, or `null` when it can. */
export function slackBotUnavailableReason(row: GateConnectorRow): string | null {
  if (isConnectorDisabled(row)) return 'Slack 커넥터가 꺼져 있어 전용 봇을 등록할 수 없습니다.'
  const invalid = configInvalidReason(row)
  return invalid === null ? null : `Slack 커넥터 설정 오류: ${invalid}`
}

/**
 * The bot's phase and names. `overlap` is the shared rows that still name the
 * Keeper now, given when the bot waits for them to go; empty, it says they
 * are gone and the tokens only need applying again.
 */
export function slackBotAppState(app: SlackAppRow, overlap: SlackAppOverlap | null): ReactElement {
  const phase = slackAppPhaseView(app)
  const meta = slackAppMeta(app)
  const live = overlap !== null && (overlap.channels.length > 0 || overlap.directMessages.length > 0)
  return html`
    <div className="kp-slack-bot-app" data-testid="keeper-slack-bot-app" data-phase=${app.phase}>
      <div className="identity-named">
        <span className="kp-pill" data-tone=${phase.tone ?? undefined}>${phase.label}</span>
        ${meta.length > 0 && html`<span className="ap-service-note" data-testid="keeper-slack-bot-meta">${meta}</span>`}
      </div>
      ${overlap !== null && html`
        <p className="ap-service-note" data-testid="keeper-slack-bot-overlap">
          ${live
            ? `공용 연결(${overlapWords(overlap)})이 남아 있어 전용 봇이 꺼져 있습니다.`
            : '공용 연결은 모두 해제되었습니다. 토큰을 다시 적용하면 재시작 없이 켜집니다.'}
        </p>
      `}
      ${app.error && app.phase !== 'rows_remain' && html`
        <p className=${app.phase === 'not_configured' ? 'ap-service-note' : 'ap-error'}>${app.error}</p>
      `}
      ${slackAppMissingScopesNote(app)}
    </div>
  `
}
