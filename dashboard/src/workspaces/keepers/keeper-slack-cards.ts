/**
 * A Keeper's Slack in the order it is set up: its own bot, then who may talk to it through that bot.
 *
 * The bot is Admin data, so only an Admin sees its card. The people belong to whoever may change the Keeper.
 */

import { authSession, canAccessAdmin } from '../../core/auth'
import { html } from '../../lib/html'
import { everySlackAppListed } from '../settings/connector-status'
import { keeperSlackApp, useKeeperSlackConnector } from './keeper-slack-bot-read'
import { KeeperSlackBotSection } from './keeper-slack-bot-section'
import { SlackGuestsCard } from './slack-guests-card'

interface KeeperSlackCardsProps {
  readonly keeperName: string
  /** The person may change who talks to the Keeper. */
  readonly canManagePeople: boolean
  /** The `section` named by the address the Keepers screen is drawn for. */
  readonly routeSection: string | undefined
}

export function KeeperSlackCards({ keeperName, canManagePeople, routeSection }: KeeperSlackCardsProps) {
  const read = useKeeperSlackConnector()
  const app = read.kind === 'value' ? keeperSlackApp(read.data, keeperName) : null
  const noBot = read.kind === 'value' && everySlackAppListed(read.data) && app === null
  return html`
    ${canAccessAdmin(authSession.value) && html`
      <section className="kp-card" aria-label="Slack 전용 봇" data-testid="keeper-slack-bot-card">
        <${KeeperSlackBotSection} key=${keeperName} keeperName=${keeperName} routeSection=${routeSection} />
        ${app !== null && !canManagePeople && html`<p className="kp-roster-sub">주인 등록과 초대는 이 Keeper의 소유자가 합니다.</p>`}
      </section>
    `}
    ${canManagePeople && html`<${SlackGuestsCard} key=${`slack-guests-${keeperName}`} keeperName=${keeperName} noBot=${noBot} />`}
  `
}
