import { html } from '../../lib/html'
import { useMemo, type MouseEvent as ReactMouseEvent } from 'react'
import { graphql } from 'relay-runtime'
import { useFragment, usePreloadedQuery, type PreloadedQuery } from 'react-relay'
import type { WikiPageDetailQuery } from '../../__generated__/WikiPageDetailQuery.graphql'
import type { WikiPageDetail_page$data, WikiPageDetail_page$key } from '../../__generated__/WikiPageDetail_page.graphql'
import { KeeperBadge } from '../../components/keeper-badge'
import { LinkedItemAbsent } from '../../components/primitives/master-detail'
import { MarkdownContent, type LinkRewrite } from '../../components/common/markdown-renderer'
import { isMobileViewport } from '../../shell/shell-state'
import { formatRelativeTime } from '../../lib/format-time'
import { navigate, resolveRoute } from '../../routes/router'
import { ROUTE, entityPath } from '../../routes/paths'
import { wikiLintKindLabel, wikiLintKindTone } from './wiki-lint-kind'
import type { WikiPageListNode } from './wiki-page-list'
import { WikiAnswer, useWikiRead } from './wiki-read'
import { wikiSourceLabel } from './wiki-source'
import { WikiBodyWithToc } from './wiki-toc'
import { wikiEditedPage, type WikiEditedPage } from './wiki-unsaved-drafts'
import type { WorkspaceViewProps } from './types'

export const wikiPageDetailQuery = graphql`
  query WikiPageDetailQuery($slug: String!) {
    wikiPage(slug: $slug) {
      ...WikiPageDetail_page
      ...WikiUnsavedDrafts_page
    }
  }
`

const wikiPageDetailFragment = graphql`
  fragment WikiPageDetail_page on WikiPage {
    slug
    file
    title
    summary
    source
    author
    created
    updated
    revision
    tags
    sha256
    detail {
      bodyMarkdown
      outgoingLinks {
        text
        kind
        target
        raw
        line
        exists
        shape
      }
      backlinks
      lintFindings {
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
  }
`

function summarizeWikiPageLint(findings: WikiPageDetail_page$data['detail']['lintFindings']) {
  const warningCounts = new Map<(typeof findings)[number]['kind'], number>()
  let warningCount = 0
  let informationalCount = 0
  for (const { kind } of findings) {
    if (wikiLintKindTone(kind) === 'info') {
      informationalCount += 1
      continue
    }
    warningCount += 1
    warningCounts.set(kind, (warningCounts.get(kind) ?? 0) + 1)
  }
  return {
    warningCount,
    warningLabels: [...warningCounts].map(([kind, count]) =>
      `${wikiLintKindLabel(kind)}${count > 1 ? ` ${count}건` : ''}`),
    informationalCount,
  }
}

interface WikiPageViewProps {
  readonly page: WikiPageDetail_page$key
  readonly pages: readonly WikiPageListNode[]
  /** `null` for a reader who may not write. */
  readonly onEdit: (() => void) | null
  readonly onInspect: WorkspaceViewProps['onInspect']
  readonly onSelectPage: (slug: string) => void
}

function WikiPageView(props: WikiPageViewProps) {
  const page = useFragment<WikiPageDetail_page$key>(wikiPageDetailFragment, props.page)
  const { bodyMarkdown, outgoingLinks, backlinks, lintFindings } = page.detail
  const bodyPageLinks = useMemo(() => {
    const summaries = new Map(props.pages.map((listed) => [listed.slug, listed.summary]))
    const rewrites = new Map<string, LinkRewrite>()
    const slugByHref = new Map<string, string>()
    for (const link of outgoingLinks) {
      if (link.kind !== 'PAGE' || link.exists !== true) continue
      const href = `#${resolveRoute(entityPath(ROUTE.knowledgeWiki, link.target)).path}`
      rewrites.set(link.raw, { href, title: summaries.get(link.target) || undefined })
      slugByHref.set(href, link.target)
    }
    return { rewrites, slugByHref }
  }, [outgoingLinks, props.pages])

  const openBodyPageLink = (event: ReactMouseEvent) => {
    if (event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return
    const anchor = event.target instanceof Element ? event.target.closest('a[href]') : null
    const slug = anchor ? bodyPageLinks.slugByHref.get(anchor.getAttribute('href') ?? '') : undefined
    if (!slug) return
    event.preventDefault()
    navigate(entityPath(ROUTE.knowledgeWiki, page.slug), { replace: true })
    navigate(entityPath(ROUTE.knowledgeWiki, slug))
    props.onSelectPage(slug)
  }
  const pageLintSummary = summarizeWikiPageLint(lintFindings)

  return html`
    <div className="kn-detail-pad">
      <div className="kn-section-head">
        <div className="kn-min-w-0">
          <div className="kn-row-meta">
            <span className="mono">${page.slug}</span>
            <span className="kn-badge">${wikiSourceLabel(page.source)}</span>
            <span className="mono tnum">rev ${page.revision}</span>
            ${!isMobileViewport.value && html`<span className="mono">sha256:${page.sha256.slice(0, 12)}</span>`}
          </div>
          <h2 className="kn-heading">${page.title}</h2>
          ${page.summary && html`
            <${MarkdownContent} class="kn-subcopy" text=${page.summary} />
          `}
        </div>
        <div className="kn-actions">
          ${props.onEdit && html`
            <button type="button" className="btn-primary" onClick=${props.onEdit}>편집</button>
          `}
          <button
            type="button"
            className="btn-ghost"
            onClick=${() => props.onInspect({
              title: `Wiki: ${page.title}`,
              subtitle: `${page.slug} · rev ${page.revision}`,
              kind: 'wiki',
              data: page,
            })}
          >메타데이터</button>
        </div>
      </div>

      <div className="kn-row-meta">
        <${KeeperBadge} id=${page.author} />
        <span>수정: ${formatRelativeTime(page.updated)}</span>
        ${page.tags.map((tag) => html`<span key=${tag} className="kn-badge">#${tag}</span>`)}
      </div>

      ${pageLintSummary.warningCount > 0 && html`
        <div className="kn-notice kn-notice--warn">
          이 페이지에 Lint 경고 ${pageLintSummary.warningCount}건이 있습니다: ${pageLintSummary.warningLabels.join(', ')}
        </div>
      `}
      ${pageLintSummary.informationalCount > 0 && html`
        <div className="kn-notice kn-notice--info">
          정보성 Lint 진단 ${pageLintSummary.informationalCount}건은 전체 Lint에서 확인할 수 있습니다.
        </div>
      `}

      <${WikiBodyWithToc} source=${bodyMarkdown}>
        <article className="kn-md-panel" onClick=${openBodyPageLink}>
          <${MarkdownContent} text=${bodyMarkdown} document linkRewrites=${bodyPageLinks.rewrites} />
        </article>
      <//>

      <details className="ap-disclosure" data-testid="wiki-links-disclosure">
        <summary className="ap-disclosure-trigger">
          <span>연결 문서: Backlinks ${backlinks.length} · Outgoing ${outgoingLinks.length}</span>
        </summary>
        <div className="ap-disclosure-body">
          <div className="kn-grid-links">
            <section className="kn-section">
              <h3 className="kn-section-title">역링크 (${backlinks.length})</h3>
              ${backlinks.length === 0
                ? html`<span className="dtable-absent">없음</span>`
                : html`<div className="kn-chips">
                    ${backlinks.map((slug) => html`
                      <button key=${slug} type="button" className="btn-ghost btn-sm mono" onClick=${() => props.onSelectPage(slug)}>${slug}</button>
                    `)}
                  </div>`}
            </section>
            <section className="kn-section">
              <h3 className="kn-section-title">연결된 문서 (${outgoingLinks.length})</h3>
              ${outgoingLinks.length === 0
                ? html`<span className="dtable-absent">없음</span>`
                : html`<div className="kn-chips">
                    ${outgoingLinks.map((link, index) => html`
                      <button
                        key=${`${link.target}-${index}`}
                        type="button"
                        className="btn-ghost btn-sm"
                        onClick=${() => {
                          if (link.kind === 'PAGE' && link.exists) props.onSelectPage(link.target)
                        }}
                      >
                        ${link.text || link.target}
                        ${link.exists === false && html`<span className="kn-badge kn-badge--err">broken</span>`}
                      </button>
                    `)}
                  </div>`}
            </section>
          </div>
        </div>
      </details>
    </div>
  `
}

interface WikiPageDetailProps extends Pick<WikiPageViewProps, 'pages' | 'onInspect' | 'onSelectPage'> {
  readonly slug: string
  /** Whether a link brought the reader here, and not the list. */
  readonly linked: boolean
  readonly canEdit: boolean
  readonly onEdit: (page: WikiEditedPage) => void
}

function WikiPageDetailAnswer({ queryRef, slug, linked, canEdit, onEdit, ...view }: WikiPageDetailProps & {
  readonly queryRef: PreloadedQuery<WikiPageDetailQuery>
}) {
  const page = usePreloadedQuery<WikiPageDetailQuery>(wikiPageDetailQuery, queryRef).wikiPage
  if (page) {
    return html`
      <${WikiPageView} ...${view} page=${page} onEdit=${canEdit ? () => onEdit(wikiEditedPage(page)) : null} />
    `
  }
  return html`
    <div className="kn-detail-pad">
      ${linked
        ? html`<${LinkedItemAbsent} kind="Wiki 페이지" id=${slug} class="kn-notice kn-notice--warn" />`
        : html`
            <div className="kn-notice kn-notice--warn" role="status">
              이 이름의 Wiki 페이지가 없습니다: <span className="mono">${slug}</span>
            </div>
          `}
    </div>
  `
}

export function WikiPageDetail(props: WikiPageDetailProps) {
  const page = useWikiRead<WikiPageDetailQuery>(wikiPageDetailQuery, { slug: props.slug })
  return html`
    <${WikiAnswer}
      label="Wiki 페이지"
      read=${page}
      draw=${(queryRef: PreloadedQuery<WikiPageDetailQuery>) => html`
        <${WikiPageDetailAnswer} ...${props} queryRef=${queryRef} />
      `}
    />
  `
}
