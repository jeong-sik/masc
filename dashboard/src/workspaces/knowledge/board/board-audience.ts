/** Whom a post or a comment calls. */

import { graphql, useFragment } from 'react-relay'
import type { BoardAudience_audience$key } from '../../../__generated__/BoardAudience_audience.graphql'
import { html } from '../../../lib/html'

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
}) {
  const audience = useFragment(audienceFragment, props.audience)
  switch (audience?.__typename) {
    case 'BoardAudienceTargets': {
      const names = audience.targets.map((name) => `@${name}`)
      if (props.compact && names.length > 1) {
        return html`<span className="kn-badge kn-badge--info" title=${names.join(', ')}>${names[0]} +${names.length - 1}</span>`
      }
      return html`${names.map((name) => html`<span key=${name} className="kn-badge kn-badge--info">${name}</span>`)}`
    }
    case 'BoardAudienceBroadcast':
      return html`<span className="kn-badge kn-badge--info">@broadcast</span>`
    // Readers of the thread and passers-by are not called by name.
    default:
      return null
  }
}
