import { html } from '../../lib/html'
import { Suspense, useCallback, useEffect, useRef, useState } from 'react'
import { graphql } from 'relay-runtime'
import { useFragment, usePreloadedQuery, useQueryLoader, type PreloadedQuery } from 'react-relay'
import type { WikiLogPanelQuery } from '../../__generated__/WikiLogPanelQuery.graphql'
import type { WikiLogPanel_log$key } from '../../__generated__/WikiLogPanel_log.graphql'
import { ErrorBoundary } from '../../components/common/error-boundary'
import { KeeperBadge } from '../../components/keeper-badge'
import { RefreshButton } from '../../components/primitives/refresh-button'
import { fetchRelayQuery } from '../../core/relay-environment'
import { extractObserverTopics, subscribeObserverFrames, subscribeObserverResync } from '../../core/observer'
import { formatRelativeTime } from '../../lib/format-time'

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
            ${entry.author && html`<${KeeperBadge} id=${entry.author} size="sm" />`}
            <span>${formatRelativeTime(entry.writtenAt)}</span>
            ${entry.note && html`<span>${entry.note}</span>`}
          </div>
        </button>
      `)}
  `
}

export function WikiLogPanel(props: { readonly onSelectPage: (slug: string) => void }) {
  const [queryRef, loadQuery, disposeQuery] = useQueryLoader<WikiLogPanelQuery>(wikiLogPanelQuery)
  const [refreshError, setRefreshError] = useState<string | null>(null)
  const [retryVersion, setRetryVersion] = useState(0)
  const refreshInFlightRef = useRef<Promise<boolean> | null>(null)
  const refresh = useCallback((): Promise<boolean> => {
    if (refreshInFlightRef.current) return refreshInFlightRef.current
    setRefreshError(null)
    const flight = (async () => {
      const result = await fetchRelayQuery<WikiLogPanelQuery>(wikiLogPanelQuery, { limit: 100 })
      if (!result.ok) {
        setRefreshError(result.error.message)
        return false
      }
      loadQuery({ limit: 100 }, { fetchPolicy: 'store-only' })
      return true
    })()
    refreshInFlightRef.current = flight
    void flight.finally(() => {
      if (refreshInFlightRef.current === flight) refreshInFlightRef.current = null
    })
    return flight
  }, [loadQuery])

  useEffect(() => {
    loadQuery({ limit: 100 }, { fetchPolicy: 'store-or-network' })
    return () => disposeQuery()
  }, [loadQuery, disposeQuery])

  useEffect(() => {
    const unsubscribeFrames = subscribeObserverFrames((frame) => {
      const topics = extractObserverTopics(frame)
      if (topics.includes('wiki') || topics.includes('wiki_updated')) void refresh()
    })
    const unsubscribeResync = subscribeObserverResync(() => {
      void refresh()
    })
    return () => {
      unsubscribeFrames()
      unsubscribeResync()
    }
  }, [refresh])

  return html`
    <div className="kn-detail-pad kn-scroll-pad">
      <div className="kn-section-head">
        <h3 className="kn-section-title">Wiki Revision Log</h3>
        <${RefreshButton} targetLabel="Wiki 로그" onRefresh=${refresh} />
      </div>
      ${refreshError && html`<div className="kn-notice kn-notice--err" role="alert">Wiki 로그 조회 실패: ${refreshError}</div>`}
      <${ErrorBoundary}
        key=${retryVersion}
        label="Wiki 로그"
        fallback=${(error: Error, reset: () => void) => html`
          <div className="kn-notice kn-notice--err" role="alert">
            <span>Wiki 로그 조회 실패: ${error.message}</span>
            <button
              type="button"
              className="btn-ghost"
              onClick=${() => {
                void refresh().then((succeeded) => {
                  if (succeeded) {
                    setRetryVersion((value) => value + 1)
                    reset()
                  }
                })
              }}
            >다시 시도</button>
          </div>
        `}
      >
        <${Suspense} fallback=${html`<span className="dtable-absent">로그 불러오는 중…</span>`}>
          ${queryRef
            ? html`<${WikiLogAnswer} queryRef=${queryRef} onSelectPage=${props.onSelectPage} />`
            : refreshError
              ? null
              : html`<span className="dtable-absent">로그 불러오는 중…</span>`}
        <//>
      <//>
    </div>
  `
}
