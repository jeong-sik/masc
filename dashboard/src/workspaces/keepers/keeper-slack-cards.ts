/**
 * A Keeper's Slack in the order it is set up: its own bot, then who may talk to it through that bot.
 *
 * The bot is Admin data, so only an Admin sees it. The people belong to whoever may change the Keeper.
 */

import { authSession, canAccessAdmin } from '../../core/auth'
import { html } from '../../lib/html'
import type { ResolvedRoute } from '../../routes/router'
import { everySlackAppListed } from '../settings/connector-status'
import { keeperSlackApp, useKeeperSlackConnector } from './keeper-slack-bot-read'
import { KeeperSlackBotSection } from './keeper-slack-bot-section'
import { SlackGuestsCard } from './slack-guests-card'

function useKeeperSlackBot(keeperName: string): 'has-bot' | 'no-bot' | 'unknown' {
  const read = useKeeperSlackConnector()
  if (read.kind !== 'value') return 'unknown'
  if (keeperSlackApp(read.data, keeperName) !== null) return 'has-bot'
  return everySlackAppListed(read.data) ? 'no-bot' : 'unknown'
}

interface KeeperSlackBotProps {
  readonly keeperName: string
  /** The existing service-login route, only for an operator Keeper offering Slack. */
  readonly servicePath?: string
  /** The person may change who talks to the Keeper. */
  readonly canManagePeople: boolean
  /** The `section` named by the address the Keepers screen is drawn for. */
  readonly routeSection: string | undefined
}

/** The Keeper's own bot, for an Admin. It draws no card of its own. */
export function KeeperSlackBot({ keeperName, canManagePeople, routeSection, servicePath }: KeeperSlackBotProps) {
  const bot = useKeeperSlackBot(keeperName)
  return html`
    <div data-testid="keeper-slack-bot-card">
      <${KeeperSlackBotSection} key=${keeperName} keeperName=${keeperName} routeSection=${routeSection} />
      ${bot === 'has-bot' && servicePath && html`
        <p className="kp-roster-sub kp-wrap-text">
          메시지와 파일 검색에 쓰는 사용자 계정은 서비스 로그인에서 관리합니다.${' '}
          <a href=${'#' + servicePath}>Slack MCP 설정 열기</a>
        </p>
      `}
      ${bot === 'has-bot' && !canManagePeople && html`<p className="kp-roster-sub">주인 등록과 초대는 이 Keeper의 소유자가 합니다.</p>`}
    </div>
  `
}

/** Who may talk to the Keeper in Slack, for the person who may change it. */
export function KeeperSlackPeople({ keeperName, route }: { readonly keeperName: string; readonly route: ResolvedRoute }) {
  const bot = useKeeperSlackBot(keeperName)
  return html`<${SlackGuestsCard} key=${`slack-guests-${keeperName}`} keeperName=${keeperName} noBot=${bot === 'no-bot'} route=${route} />`
}

/** Both, for a Keeper whose page has no messenger card to hold the bot. */
export function KeeperSlackCards(props: KeeperSlackBotProps & { readonly route: ResolvedRoute }) {
  return html`
    ${canAccessAdmin(authSession.value) && html`
      <section className="kp-card" aria-label="Slack 전용 봇"><${KeeperSlackBot} ...${props} /></section>
    `}
    ${props.canManagePeople && html`<${KeeperSlackPeople} keeperName=${props.keeperName} route=${props.route} />`}
  `
}
