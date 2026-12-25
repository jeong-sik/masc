import { html } from '../../lib/html'
import { graphql } from 'relay-runtime'
import { useFragment, usePreloadedQuery, type PreloadedQuery } from 'react-relay'
import type { WikiLogPanelQuery } from '../../__generated__/WikiLogPanelQuery.graphql'
import type { WikiLogPanel_log$key } from '../../__generated__/WikiLogPanel_log.graphql'
import { KeeperBadge } from '../../components/keeper-badge'
import { formatRelativeTime } from '../../lib/format-time'
import { WikiAnswer, useWikiRead } from './wiki-read'

const wikiLogPanelQuery = graphql`
  query WikiLogPanelQuery($limit: Int = 100) {
    wikiLog(limit: $limit) {
      ...WikiLogPanel_log
    }
  }
`

const wikiLogPanelFragment = graphql`
  fragment WikiLogPanel_log on WikiLog {
    totalLines
    unknownAction
    unreadableLine
    limit
    entries {
      idx
      writtenAt
      action
      revision
      page
      author
      note
    }
  }
`

function WikiLogAnswer(props: {
  readonly queryRef: PreloadedQuery<WikiLogPanelQuery>
  readonly onSelectPage: (slug: string) => void
}) {
  const logRef = usePreloadedQuery<WikiLogPanelQuery>(wikiLogPanelQuery, props.queryRef).wikiLog
  const log = useFragment<WikiLogPanel_log$key>(wikiLogPanelFragment, logRef)
  if (log.entries.length === 0) return html`<span className="dtable-absent">기록된 Wiki 로그가 없습니다.</span>`
  return html`
    ${log.entries.map((entry) => html`
        <button
          key=${entry.idx}
          type="button"
          className="kn-row-btn kn-card-row"
          data-opens-detail
          onClick=${() => props.onSelectPage(entry.page)}
        >
          <div className="kn-row-top">
            <span className="mono">${entry.page}</span>
            <span className="kn-badge kn-badge--info">${entry.action} · r${entry.revision}</span>
          </div>
          <div className="kn-row-meta">
            ${entry.author && html`<${KeeperBadge} id=${entry.author} />`}
            <span>${formatRelativeTime(entry.writtenAt)}</span>
            ${entry.note && html`<span>${entry.note}</span>`}
          </div>
        </button>
      `)}
  `
}

const LATEST_ENTRIES = { limit: 100 }

export function WikiLogPanel(props: { readonly onSelectPage: (slug: string) => void }) {
  const log = useWikiRead<WikiLogPanelQuery>(wikiLogPanelQuery, LATEST_ENTRIES)
  return html`
    <div className="kn-detail-pad kn-scroll-pad">
      <h3 className="kn-section-title">Wiki Revision Log</h3>
      <${WikiAnswer}
        label="Wiki 로그"
        read=${log}
        draw=${(queryRef: PreloadedQuery<WikiLogPanelQuery>) => html`<${WikiLogAnswer} queryRef=${queryRef} onSelectPage=${props.onSelectPage} />`}
      />
    </div>
  `
}
