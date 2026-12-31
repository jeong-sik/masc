/**
 * One post of the connector feed: a finished turn, in the Keeper's own last
 * words, with the services it used (RFC
 * connector-activity-is-read-as-posts-and-threads §3.1, §3.6).
 */

import { memo, type ReactNode } from 'react'
import { useFragment } from 'react-relay'
import { graphql } from 'relay-runtime'
import type {
  ConnectorFeedPost_turn$data,
  ConnectorFeedPost_turn$key,
} from '../../__generated__/ConnectorFeedPost_turn.graphql'
import { KeeperBadge } from '../../components/keeper-badge'
import { html } from '../../lib/html'
import { connectorTimelinePath } from '../../routes/paths'
import { turnOutcomeLabel } from './turn-outcome'
import { Clamped } from './connector-clamp'
import { dayGone, isoTime, postTime } from './connector-feed-model'
import { ConnectorProse } from './connector-prose'
import { ServiceMark } from './connector-timeline-event'

const postFragment = graphql`
  fragment ConnectorFeedPost_turn on KeeperTurn {
    keeperName
    turnRef
    openedAt
    closedAt
    callsUntil
    outcome
    services {
      providerId
      label
      calls
      failed
      held
    }
    closing {
      __typename
      ... on KeeperTurnClosingText {
        text
      }
      ... on KeeperTurnClosingAbsent {
        reason
      }
      ... on KeeperTurnClosingUnavailable {
        detail
      }
    }
  }
`

type Turn = ConnectorFeedPost_turn$data

function absenceWords(reason: Extract<Turn['closing'], { readonly __typename: 'KeeperTurnClosingAbsent' }>['reason']) {
  switch (reason) {
    case 'NOTHING_WRITTEN': return '글을 남기지 않고 끝났습니다.'
    case 'NO_JOURNAL': return '이 턴의 기록이 없습니다.'
    default: return '글이 없습니다.'
  }
}

/** Drawn once for each post: a page that joins the list would measure every folded text in it again. */
const Closing = memo(function Closing({ closing, expanded, cardKey, onToggleExpanded }: Pick<Turn, 'closing'> & {
  readonly expanded?: boolean
  readonly cardKey?: string
  readonly onToggleExpanded?: (cardKey: string, open: boolean) => void
}) {
  switch (closing.__typename) {
    case 'KeeperTurnClosingText':
      return html`
        <${Clamped}
          className="cf-text"
          open=${expanded}
          onOpenChange=${cardKey && onToggleExpanded ? (open: boolean) => onToggleExpanded(cardKey, open) : undefined}
        >
          <${ConnectorProse} source=${closing.text} outline=${false} />
        <//>
      `
    case 'KeeperTurnClosingAbsent':
      return html`<p className="cf-quiet">${absenceWords(closing.reason)}</p>`
    case 'KeeperTurnClosingUnavailable':
      return html`<p className="cf-quiet" role="alert">기록을 읽지 못했습니다. ${closing.detail}</p>`
    default: {
      const unnamed: '%other' = closing.__typename
      return html`<p className="cf-quiet">알 수 없는 글입니다 (${unnamed}). 페이지를 새로고침하세요.</p>`
    }
  }
})

export function FeedPost({ turn, now, personal, nameOf, onKeeper, isNew, lead, fresh, expanded, cardKey, onToggleExpanded, children }: {
  readonly turn: ConnectorFeedPost_turn$key
  readonly now: Date
  readonly personal: boolean
  readonly nameOf: (keeper: string) => string
  readonly onKeeper: (keeper: string) => void
  /** It has something the reader has not seen. */
  readonly isNew: boolean
  /** What the post belongs to, above its words. */
  readonly lead?: ReactNode
  /** What is new to the reader, beside the time. */
  readonly fresh?: ReactNode
  /** Hoisted `Clamped` expansion state so virtualized row remounts keep text expanded. */
  readonly expanded?: boolean
  readonly cardKey?: string
  readonly onToggleExpanded?: (cardKey: string, open: boolean) => void
  /** What the post leads to, below its words. */
  readonly children?: ReactNode
}) {
  const { keeperName, turnRef, openedAt, closedAt, callsUntil, outcome, services, closing } = useFragment(postFragment, turn)
  const name = nameOf(keeperName)
  const ending = outcome === 'COMPLETED' ? null : turnOutcomeLabel(outcome)
  return html`
    <article className="cf-post" data-news=${isNew} style=${{ '--cf-day-gone': dayGone(closedAt, now).toFixed(2) }}>
      <${KeeperBadge} id=${keeperName} name=${name} variant="sigil" portrait=${true} />
      <div className="cf-body">
        <div className="cf-who">
          <button type="button" className="cf-name" onClick=${() => onKeeper(keeperName)}>${name}</button>
          <time dateTime=${isoTime(closedAt)}>${postTime(closedAt, now)}</time>
          ${ending && html`<span className="cf-ending">${ending}</span>`}
          ${fresh}
        </div>
        ${lead}
        <${Closing} closing=${closing} expanded=${expanded} cardKey=${cardKey} onToggleExpanded=${onToggleExpanded} />
        ${children}
        <div className="cf-foot">
          ${services.map(({ providerId, label, calls, failed, held }) => html`
            <span key=${providerId} className="cf-service">
              <${ServiceMark} id=${providerId} label=${label} />${label} ${calls}번
              ${failed > 0 && html`<span className="cf-failed">실패 ${failed}번</span>`}
              ${held > 0 && html`<span>승인 요청 ${held}번</span>`}
            </span>`)}
          <a href=${'#' + connectorTimelinePath({ kind: 'turn', keeper: keeperName, turnRef, from: openedAt, until: callsUntil }, personal)}>기록</a>
        </div>
      </div>
    </article>
  `
}
