import { html } from '../../lib/html'
import { Fragment } from 'react'
import { graphql } from 'relay-runtime'
import { usePreloadedQuery, useFragment, type PreloadedQuery } from 'react-relay'
import type { WikiTabLintQuery } from '../../__generated__/WikiTabLintQuery.graphql'
import type { WikiLintPanel_lint$key } from '../../__generated__/WikiLintPanel_lint.graphql'
import { wikiLintKindLabel, wikiLintKindTone } from './wiki-lint-kind'
import { WikiAnswer, useWikiRead } from './wiki-read'

const wikiTabLintQuery = graphql`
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
      line
      target
      reason
    }
  }
`

function WikiLintCount(props: {
  readonly label: string
  readonly title?: string
  readonly tone: 'info' | 'warn'
  readonly count: number
}) {
  return html`
    <span className=${`kn-badge ${props.count > 0 ? `kn-badge--${props.tone}` : 'kn-badge--ok'}`} title=${props.title}>
      ${props.label}: ${props.count}
    </span>
  `
}

function WikiLintAnswer(props: {
  readonly queryRef: PreloadedQuery<WikiTabLintQuery>
  readonly onSelectPage: (slug: string) => void
}) {
  const lintRef = usePreloadedQuery<WikiTabLintQuery>(wikiTabLintQuery, props.queryRef).wikiIndex.lint
  const lint = useFragment<WikiLintPanel_lint$key>(wikiLintPanelFragment, lintRef)
  return html`<${Fragment}>
    <div className="kn-chips">
      <${WikiLintCount} label="중복 제목 후보" tone="info" count=${lint.duplicateTitleCandidates.length} />
      ${lint.counts.map(({ kind, count }) => html`
        <${WikiLintCount} key=${kind} label=${wikiLintKindLabel(kind)} title=${kind} tone=${wikiLintKindTone(kind)} count=${count} />
      `)}
    </div>
    ${lint.duplicateTitleCandidates.length > 0 && html`
      <div className="kn-notice kn-notice--info">
        중복 제목 후보 ${lint.duplicateTitleCandidates.length}쌍 감지됨
      </div>
    `}
    ${lint.findings.length === 0 && lint.duplicateTitleCandidates.length === 0
      ? html`<div className="kn-notice kn-notice--ok">Lint 경고가 없습니다 (0).</div>`
      : lint.findings.map((finding, index) => html`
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
  <//>`
}

const NO_VARIABLES = {}

export function WikiLintPanel(props: { readonly onSelectPage: (slug: string) => void }) {
  const lint = useWikiRead<WikiTabLintQuery>(wikiTabLintQuery, NO_VARIABLES)
  return html`
    <div className="kn-detail-pad kn-scroll-pad">
      <h3 className="kn-section-title">Wiki 린트 결과</h3>
      <${WikiAnswer}
        label="Lint 보고서"
        read=${lint}
        draw=${(queryRef: PreloadedQuery<WikiTabLintQuery>) => html`<${WikiLintAnswer} queryRef=${queryRef} onSelectPage=${props.onSelectPage} />`}
      />
    </div>
  `
}
