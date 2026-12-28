/** Whom a post or a comment calls. */

import { graphql, useFragment } from 'react-relay'
import type { BoardAudience_audience$key } from '../../../__generated__/BoardAudience_audience.graphql'
import { html } from '../../../lib/html'
import { BoardReaderLookup, readerLabel, useReaderNames } from './board-personal-readers'

const audienceFragment = graphql`
  fragment BoardAudience_audience on BoardAudience {
    __typename
    ... on BoardAudienceTargets {
      targets
    }
    ... on BoardAudienceBroadcast {
      broadcast
    }
  }
`

export function BoardAudience(props: {
  readonly audience: BoardAudience_audience$key | null | undefined
  /** One badge for all of them, for a row with one line. */
  readonly compact?: boolean
  /** The Direct post heading can ask for the current account's names. */
  readonly lookup?: boolean
}) {
  const audience = useFragment(audienceFragment, props.audience)
  const readers = useReaderNames()
  switch (audience?.__typename) {
    case 'BoardAudienceTargets': {
      const names = audience.targets.map(address => {
        const keeper = readers?.get(address)
        return { address, label: readerLabel(address, keeper), short: keeper?.keeper_id ?? `@${address}` }
      })
      if (props.compact) {
        const [first] = names
        if (first === undefined) return null
        const summary = names.length > 1 ? `${first.short} +${names.length - 1}` : first.short
        return html`<span className="kn-badge kn-badge--info kn-board-reader-compact"
          title=${names.map(n => n.label).join(', ')}>${summary}</span>`
      }
      return html`
        ${names.map(({ address, label }) => html`<span key=${address}
          className="kn-badge kn-badge--info kn-board-reader">${label}</span>`)}
        ${props.lookup && html`<${BoardReaderLookup} matched=${names.some(n => readers?.has(n.address))} />`}
      `
    }
    case 'BoardAudienceBroadcast':
      return html`<span className="kn-badge kn-badge--info">@broadcast</span>`
    // Readers of the thread and passers-by are not called by name.
    default:
      return null
  }
}
