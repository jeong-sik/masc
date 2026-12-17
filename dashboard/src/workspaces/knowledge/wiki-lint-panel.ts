import { html } from '../../lib/html'
import { useCallback, useEffect, useRef, useState, Suspense } from 'react'
import { graphql } from 'relay-runtime'
import { usePreloadedQuery, useQueryLoader, useFragment, type PreloadedQuery } from 'react-relay'
import { ErrorBoundary } from '../../components/common/error-boundary'
import { fetchRelayQuery } from '../../core/relay-environment'
import { extractObserverTopics, subscribeObserverFrames, subscribeObserverResync } from '../../core/observer'
import type { WikiTabLintQuery } from '../../__generated__/WikiTabLintQuery.graphql'
import type { WikiLintPanel_lint$data, WikiLintPanel_lint$key } from '../../__generated__/WikiLintPanel_lint.graphql'
import { wikiLintCountLabel, wikiLintCountTone, wikiLintKindLabel, wikiLintKindTone } from './wiki-lint-kind'
import type { WikiLintFinding } from './types'

export const wikiTabLintQuery = graphql`
  query WikiTabLintQuery {
    wikiIndex {
      lint {
        ...WikiLintPanel_lint
      }
    }
  }
`

const wikiLintPanelFragment = graphql`
  fragment WikiLintPanel_lint on WikiLint {
    totalFindings
    counts {
      kind
      count
    }
    duplicateTitleCandidates {
      pageA
      titleA
      pageB
      titleB
      reason
    }
    findings {
      kind
      subject
      page
      file
      line
      target
      form
      reason
    }
  }
`

type RelayLintKind = WikiLintPanel_lint$data['counts'][number]['kind']

function lintKind(kind: RelayLintKind): string {
  switch (kind) {
    case 'BROKEN_LINK': return 'broken_link'
    case 'UNSUPPORTED_LINK': return 'unsupported_link'
    case 'BROKEN_MEDIA_EMBED': return 'broken_media_embed'
    case 'BROKEN_WIKI_EMBED': return 'broken_wiki_embed'
    case 'BROKEN_ARTIFACT_EMBED': return 'broken_artifact_embed'
    case 'INVALID_EMBED': return 'invalid_embed'
    case 'UNSUPPORTED_EMBED': return 'unsupported_embed'
    case 'ORPHAN': return 'orphan'
    case 'ORPHAN_UNCONFIRMED': return 'orphan_unconfirmed'
    case 'MISSING_SOURCES': return 'missing_sources'
    case 'HEARSAY_ONLY': return 'hearsay_only'
    case 'UNREADABLE_PAGE': return 'unreadable_page'
    case 'REVISION_LOG_GAP': return 'revision_log_gap'
    case 'REVISION_LOG_HOLE': return 'revision_log_hole'
    default: {
      const unnamed: '%future added value' = kind
      return String(unnamed).toLowerCase()
    }
  }
}

function lintFinding(finding: WikiLintPanel_lint$data['findings'][number]): WikiLintFinding {
  return {
    kind: lintKind(finding.kind),
    subject: finding.subject,
    ...(finding.page != null ? { page: finding.page } : {}),
    ...(finding.file != null ? { file: finding.file } : {}),
    ...(finding.line != null ? { line: finding.line } : {}),
    ...(finding.target != null ? { target: finding.target } : {}),
    ...(finding.form != null ? { form: finding.form } : {}),
    ...(finding.reason != null ? { reason: finding.reason } : {}),
  }
}

function WikiLintAnswer(props: {
  readonly queryRef: PreloadedQuery<WikiTabLintQuery>
  readonly onSelectPage: (slug: string) => void
}) {
  const lintRef = usePreloadedQuery<WikiTabLintQuery>(wikiTabLintQuery, props.queryRef).wikiIndex.lint
  const lint = useFragment<WikiLintPanel_lint$key>(wikiLintPanelFragment, lintRef)
  const findings = lint.findings.map(lintFinding)
  const counts: Record<string, number> = {
    duplicate_title_candidates: lint.duplicateTitleCandidates.length,
  }
  for (const row of lint.counts) counts[lintKind(row.kind)] = row.count
  return html`
    <div className="kn-detail-pad kn-scroll-pad">
      <div className="kn-section-head">
        <h3 className="kn-section-title">Wiki Lint Findings</h3>
      </div>
      <div className="kn-chips">
        ${Object.entries(counts).map(([kind, count]) => html`
          <span key=${kind} className=${`kn-badge ${count > 0 ? `kn-badge--${wikiLintCountTone(kind)}` : 'kn-badge--ok'}`} title=${kind}>
            ${wikiLintCountLabel(kind)}: ${count}
          </span>
        `)}
      </div>
      ${lint.duplicateTitleCandidates.length > 0 && html`
        <div className="kn-notice kn-notice--info">
          중복 제목 후보 ${lint.duplicateTitleCandidates.length}쌍 감지됨
        </div>
      `}
      ${findings.length === 0 && lint.duplicateTitleCandidates.length === 0
        ? html`<div className="kn-notice kn-notice--ok">Lint 경고가 없습니다 (0).</div>`
        : findings.map((finding, index) => html`
            <button
              key=${`${finding.kind}-${finding.subject}-${index}`}
              type="button"
              className="kn-row-btn kn-card-row"
              data-opens-detail=${(finding.page ?? finding.subject) ? true : undefined}
              onClick=${() => {
                const target = finding.page ?? finding.subject
                if (target) props.onSelectPage(target)
              }}
            >
              <div className="kn-row-top">
                <span className=${`kn-badge kn-badge--${wikiLintKindTone(finding.kind)}`} title=${finding.kind}>
                  ${wikiLintKindLabel(finding.kind)}
                </span>
                <span className="mono kn-sub-id">${finding.page ?? finding.subject}</span>
              </div>
              <div className="kn-body-sm">
                ${finding.reason ?? finding.target ?? finding.subject} ${finding.line ? `(L${finding.line})` : ''}
              </div>
            </button>
          `)}
    </div>
  `
}

export function WikiLintPanel(props: { readonly onSelectPage: (slug: string) => void }) {
  const [queryRef, loadQuery, disposeQuery] = useQueryLoader<WikiTabLintQuery>(wikiTabLintQuery)
  const [refreshError, setRefreshError] = useState<string | null>(null)
  const [retryVersion, setRetryVersion] = useState(0)
  const refreshInFlightRef = useRef<Promise<boolean> | null>(null)
  const refresh = useCallback((): Promise<boolean> => {
    if (refreshInFlightRef.current) return refreshInFlightRef.current
    setRefreshError(null)
    const flight = (async () => {
      const result = await fetchRelayQuery<WikiTabLintQuery>(wikiTabLintQuery, {})
      if (!result.ok) {
        setRefreshError(result.error.message)
        disposeQuery()
        return false
      }
      loadQuery({}, { fetchPolicy: 'store-only' })
      return true
    })()
    refreshInFlightRef.current = flight
    void flight.finally(() => {
      if (refreshInFlightRef.current === flight) refreshInFlightRef.current = null
    })
    return flight
  }, [loadQuery, disposeQuery])
  useEffect(() => {
    loadQuery({}, { fetchPolicy: 'store-or-network' })
  }, [loadQuery])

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
        <h3 className="kn-section-title">Wiki Lint Findings</h3>
        <button type="button" className="btn-ghost" onClick=${() => { void refresh() }}>다시 검사</button>
      </div>
      ${refreshError && html`<div className="kn-notice kn-notice--err" role="alert">Lint 보고서 조회 실패: ${refreshError}</div>`}
      <${ErrorBoundary}
        key=${retryVersion}
        label="Wiki Lint"
        fallback=${(error: Error, reset: () => void) => html`
          <div className="kn-notice kn-notice--err" role="alert">
            <p>Lint 보고서 조회 실패: ${error.message}</p>
            <button
              type="button"
              className="btn-ghost"
              data-testid="wiki-lint-retry"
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
        <${Suspense} fallback=${html`<span className="dtable-absent">Lint 보고서 불러오는 중…</span>`}>
          ${queryRef
            ? html`<${WikiLintAnswer} queryRef=${queryRef} onSelectPage=${props.onSelectPage} />`
            : refreshError
              ? null
              : html`<span className="dtable-absent">Lint 보고서 불러오는 중…</span>`}
        <//>
      <//>
    </div>
  `
}
