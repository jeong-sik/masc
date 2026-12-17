import { html } from '../../lib/html'
import { Suspense, useCallback, useEffect, useMemo, useRef, useState, type MouseEvent as ReactMouseEvent } from 'react'
import { graphql, readInlineData } from 'relay-runtime'
import { useFragment, usePreloadedQuery, useQueryLoader, type PreloadedQuery } from 'react-relay'
import type { WikiPageDetailQuery } from '../../__generated__/WikiPageDetailQuery.graphql'
import type { WikiTabLinkedPageQuery } from '../../__generated__/WikiTabLinkedPageQuery.graphql'
import type { WikiPageDetail_page$data, WikiPageDetail_page$key } from '../../__generated__/WikiPageDetail_page.graphql'
import type { WikiPageDetail_inline$data, WikiPageDetail_inline$key } from '../../__generated__/WikiPageDetail_inline.graphql'
import { KeeperBadge } from '../../components/keeper-badge'
import { LinkedItemAbsent } from '../../components/primitives/master-detail'
import { MarkdownContent, type LinkRewrite } from '../../components/common/markdown-renderer'
import { ErrorBoundary } from '../../components/common/error-boundary'
import { fetchRelayQuery } from '../../core/relay-environment'
import { currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import type { ApiError } from '../../core/transport'
import { err, ok, type Result } from '../../lib/result'
import { formatRelativeTime } from '../../lib/format-time'
import { navigate, resolveRoute } from '../../routes/router'
import { ROUTE, entityPath } from '../../routes/paths'
import { mapWikiLintFinding, mapWikiSource } from '../../api/wiki'
import { wikiLintKindLabel, wikiLintKindTone } from './wiki-lint-kind'
import { WikiBodyWithToc } from './wiki-toc'
import type { WikiPageListNode } from './wiki-page-list'
import {
  WIKI_LINK_KINDS,
  type WikiLinkKind,
  type WikiLintFinding,
  type WikiOutgoingLink,
  type WikiPageData,
  type WorkspaceViewProps,
} from './types'

export const wikiPageDetailQuery = graphql`
  query WikiPageDetailQuery($slug: String!) {
    wikiPage(slug: $slug) {
      ...WikiPageDetail_page
      ...WikiPageDetail_inline
    }
  }
`

const wikiTabLinkedPageQuery = graphql`
  query WikiTabLinkedPageQuery($slug: String!) {
    wikiPages(slugs: [$slug]) {
      id
    }
  }
`

export const wikiPageDetailFragment = graphql`
  fragment WikiPageDetail_page on WikiPage {
    id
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

export const wikiPageDetailInlineFragment = graphql`
  fragment WikiPageDetail_inline on WikiPage @inline {
    id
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

type RelayWikiLinkKind = WikiPageDetail_inline$data['detail']['outgoingLinks'][number]['kind']

function relayDecodeError(message: string): ApiError {
  return {
    kind: 'decode',
    status: 200,
    code: 'decode_failed',
    message,
    retryable: false,
  }
}

function isWikiLinkKind(value: string): value is WikiLinkKind {
  return (WIKI_LINK_KINDS as readonly string[]).includes(value)
}

function mapWikiLinkKind(kind: RelayWikiLinkKind, shape: string | null | undefined): WikiLinkKind {
  switch (kind) {
    case 'PAGE': return 'page'
    case 'OWN_FILE': return 'own_file'
    case 'EXTERNAL': return 'external'
    case 'INVALID_NAME': return 'invalid_name'
    case 'UNSUPPORTED': {
      const candidate = shape ? `unsupported:${shape}` : ''
      if (isWikiLinkKind(candidate)) return candidate
      throw new Error(`알 수 없는 Wiki 링크 형식입니다: ${candidate || 'unsupported'}`)
    }
    default: {
      const unnamed: '%future added value' = kind
      throw new Error(`알 수 없는 Wiki 링크 종류입니다: ${String(unnamed)}`)
    }
  }
}

export function wikiPageDetailData(page: WikiPageDetail_page$data | WikiPageDetail_inline$data): WikiPageData {
  if (typeof page.slug !== 'string' || typeof page.title !== 'string' || typeof page.detail.bodyMarkdown !== 'string') {
    throw new Error(`Wiki 페이지 응답의 필수 필드(slug/title/bodyMarkdown)가 누락되었습니다 (title=${String(page.title)}).`)
  }
  if (!Array.isArray(page.tags)) throw new Error('Wiki 페이지 응답의 tags 필드가 배열이 아닙니다.')
  if (!Array.isArray(page.detail.outgoingLinks)) {
    throw new Error('Wiki 페이지 응답의 detail.outgoingLinks 필드가 배열이 아닙니다.')
  }
  if (!Array.isArray(page.detail.backlinks)) {
    throw new Error('Wiki 페이지 응답의 detail.backlinks 필드가 배열이 아닙니다.')
  }
  if (!Array.isArray(page.detail.lintFindings)) {
    throw new Error('Wiki 페이지 응답의 detail.lintFindings 필드가 배열이 아닙니다.')
  }
  return {
    page: page.slug,
    slug: page.slug,
    file: page.file,
    frontmatter: {
      title: page.title,
      summary: page.summary,
      source: mapWikiSource(page.source),
      author: page.author,
      created: page.created,
      updated: page.updated,
      revision: page.revision,
      tags: page.tags,
    },
    sha256: page.sha256,
    body_markdown: page.detail.bodyMarkdown,
    outgoing_links: page.detail.outgoingLinks.map((link): WikiOutgoingLink => ({
      text: link.text,
      kind: mapWikiLinkKind(link.kind, link.shape),
      target: link.target,
      raw: link.raw,
      line: link.line,
      exists: link.exists ?? null,
    })),
    backlinks: page.detail.backlinks,
    lint_findings: page.detail.lintFindings.map(mapWikiLintFinding),
  }
}

export async function readWikiPage(slug: string, signal?: AbortSignal): Promise<Result<WikiPageData, ApiError>> {
  const result = await fetchRelayQuery<WikiPageDetailQuery>(wikiPageDetailQuery, { slug }, { signal })
  if (!result.ok) return result
  try {
    if (!result.value.wikiPage) return err(relayDecodeError('Wiki 페이지 응답 형식이 올바르지 않습니다.'))
    const page = readInlineData<WikiPageDetail_inline$key>(wikiPageDetailInlineFragment, result.value.wikiPage)
    return ok(wikiPageDetailData(page))
  } catch (cause) {
    return err(relayDecodeError(cause instanceof Error ? cause.message : 'Wiki 페이지 응답 해석 실패'))
  }
}

function summarizeWikiPageLint(findings: readonly WikiLintFinding[]) {
  const warningCounts = new Map<string, number>()
  let warningCount = 0
  let informationalCount = 0
  for (const finding of findings) {
    if (wikiLintKindTone(finding.kind) === 'info') {
      informationalCount += 1
      continue
    }
    warningCount += 1
    warningCounts.set(finding.kind, (warningCounts.get(finding.kind) ?? 0) + 1)
  }
  return {
    warningCount,
    warningLabels: [...warningCounts].map(([kind, count]) =>
      `${wikiLintKindLabel(kind)}${count > 1 ? ` ${count}건` : ''}`),
    informationalCount,
  }
}

interface WikiPageDetailAnswerProps {
  readonly queryRef: PreloadedQuery<WikiPageDetailQuery>
  readonly slug: string
  readonly linked: boolean
  readonly pages: readonly WikiPageListNode[]
  readonly canEdit: boolean
  readonly saveError: string | null
  readonly onEdit: (page: WikiPageData) => void
  readonly onInspect: WorkspaceViewProps['onInspect']
  readonly onSelectPage: (slug: string) => void
}

function WikiPageDetailAnswer(props: WikiPageDetailAnswerProps) {
  const pageRef = usePreloadedQuery<WikiPageDetailQuery>(wikiPageDetailQuery, props.queryRef).wikiPage
  const page = useFragment<WikiPageDetail_page$key>(wikiPageDetailFragment, pageRef)
  const pageDetail = useMemo(() => page ? wikiPageDetailData(page) : null, [page])
  const bodyPageLinks = useMemo(() => {
    const summaries = new Map(props.pages.map((listed) => [listed.slug, listed.summary]))
    const rewrites = new Map<string, LinkRewrite>()
    const slugByHref = new Map<string, string>()
    const point = (raw: string, target: string) => {
      const href = `#${resolveRoute(entityPath(ROUTE.knowledgeWiki, target)).path}`
      rewrites.set(raw, { href, title: summaries.get(target) || undefined })
      slugByHref.set(href, target)
    }
    for (const link of pageDetail?.outgoing_links ?? []) {
      if (link.kind === 'page' && link.exists === true) point(link.raw, link.target)
    }
    return { rewrites, slugByHref }
  }, [pageDetail, props.pages])

  if (!pageDetail) {
    return html`
      <div className="kn-detail-pad">
        ${props.linked
          ? html`<${LinkedItemAbsent} kind="Wiki 페이지" id=${props.slug} class="kn-notice kn-notice--warn" />`
          : html`<div className="kn-notice kn-notice--err" role="alert">Wiki 페이지 응답 형식이 올바르지 않습니다.</div>`}
      </div>
    `
  }

  const openBodyPageLink = (event: ReactMouseEvent) => {
    if (event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return
    const anchor = event.target instanceof Element ? event.target.closest('a[href]') : null
    const slug = anchor ? bodyPageLinks.slugByHref.get(anchor.getAttribute('href') ?? '') : undefined
    if (!slug) return
    event.preventDefault()
    navigate(entityPath(ROUTE.knowledgeWiki, pageDetail.slug), { replace: true })
    navigate(entityPath(ROUTE.knowledgeWiki, slug))
    props.onSelectPage(slug)
  }
  const pageLintSummary = summarizeWikiPageLint(pageDetail.lint_findings ?? [])

  return html`
    <div className="kn-detail-pad">
      ${props.saveError && html`<div className="kn-notice kn-notice--err" role="alert">${props.saveError}</div>`}
      <div className="kn-section-head">
        <div className="kn-min-w-0">
          <div className="kn-row-meta">
            <span className="mono">${pageDetail.slug}</span>
            <span className="kn-badge">${pageDetail.frontmatter.source}</span>
            <span className="mono tnum">rev ${pageDetail.frontmatter.revision}</span>
            <span className="mono">sha256:${pageDetail.sha256.slice(0, 12)}</span>
          </div>
          <h2 className="kn-heading">${pageDetail.frontmatter.title}</h2>
          ${pageDetail.frontmatter.summary && html`
            <${MarkdownContent} class="kn-subcopy" text=${pageDetail.frontmatter.summary} />
          `}
        </div>
        <div className="kn-actions">
          ${props.canEdit && html`
            <button type="button" className="btn-primary" onClick=${() => props.onEdit(pageDetail)}>CAS 편집</button>
          `}
          <button
            type="button"
            className="btn-ghost"
            onClick=${() => props.onInspect({
              title: `Wiki: ${pageDetail.frontmatter.title}`,
              subtitle: `${pageDetail.slug} · rev ${pageDetail.frontmatter.revision}`,
              kind: 'wiki',
              data: pageDetail,
            })}
          >메타데이터</button>
        </div>
      </div>

      <div className="kn-row-meta">
        <${KeeperBadge} id=${pageDetail.frontmatter.author} size="sm" />
        <span>수정: ${formatRelativeTime(pageDetail.frontmatter.updated)}</span>
        ${pageDetail.frontmatter.tags.map((tag) => html`<span key=${tag} className="kn-badge">#${tag}</span>`)}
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

      <${WikiBodyWithToc} source=${pageDetail.body_markdown}>
        <article className="kn-md-panel" onClick=${openBodyPageLink}>
          <${MarkdownContent} text=${pageDetail.body_markdown} document linkRewrites=${bodyPageLinks.rewrites} />
        </article>
      <//>

      ${pageDetail.backlinks !== null && pageDetail.outgoing_links !== null && html`
        <details className="ap-disclosure" data-testid="wiki-links-disclosure">
          <summary className="ap-disclosure-trigger">
            <span>연결 문서: Backlinks ${pageDetail.backlinks.length} · Outgoing ${pageDetail.outgoing_links.length}</span>
            <span aria-hidden="true">▸</span>
          </summary>
          <div className="ap-disclosure-body">
            <div className="kn-grid-links">
              <section className="kn-section">
                <h3 className="kn-section-title">Backlinks (${pageDetail.backlinks.length})</h3>
                ${pageDetail.backlinks.length === 0
                  ? html`<span className="dtable-absent">없음</span>`
                  : html`<div className="kn-chips">
                      ${pageDetail.backlinks.map((slug) => html`
                        <button key=${slug} type="button" className="kn-chip mono" onClick=${() => props.onSelectPage(slug)}>${slug}</button>
                      `)}
                    </div>`}
              </section>
              <section className="kn-section">
                <h3 className="kn-section-title">Outgoing Links (${pageDetail.outgoing_links.length})</h3>
                ${pageDetail.outgoing_links.length === 0
                  ? html`<span className="dtable-absent">없음</span>`
                  : html`<div className="kn-chips">
                      ${pageDetail.outgoing_links.map((link, index) => html`
                        <button
                          key=${`${link.target}-${index}`}
                          type="button"
                          className="kn-chip"
                          onClick=${() => {
                            if (link.kind === 'page' && link.exists) props.onSelectPage(link.target)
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
      `}
    </div>
  `
}

export interface WikiPageDetailProps extends Omit<WikiPageDetailAnswerProps, 'queryRef' | 'linked'> {
  readonly slug: string
  readonly linked?: boolean
}

export function WikiPageDetail(props: WikiPageDetailProps) {
  const [queryRef, loadQuery, disposeQuery] = useQueryLoader<WikiPageDetailQuery>(wikiPageDetailQuery)
  const activeQueryRef = useRef<PreloadedQuery<WikiPageDetailQuery> | null>(null)
  activeQueryRef.current = queryRef ?? null
  const [retryVersion, setRetryVersion] = useState(0)
  const [linkedPageAbsent, setLinkedPageAbsent] = useState(false)
  useEffect(() => {
    if (!props.linked) {
      setLinkedPageAbsent(false)
      return
    }
    const controller = new AbortController()
    const startEpoch = currentSessionEpoch()
    setLinkedPageAbsent(false)
    void fetchRelayQuery<WikiTabLinkedPageQuery>(
      wikiTabLinkedPageQuery,
      { slug: props.slug },
      { signal: controller.signal },
    ).then((result) => {
      if (controller.signal.aborted || !isEpochCurrent(startEpoch)) return
      setLinkedPageAbsent(result.ok && Array.isArray(result.value.wikiPages) && result.value.wikiPages[0] === null)
    })
    return () => controller.abort()
  }, [props.linked, props.slug])
  const refresh = useCallback(() => {
    loadQuery({ slug: props.slug }, { fetchPolicy: 'network-only' })
    setRetryVersion((value) => value + 1)
  }, [loadQuery, props.slug])
  useEffect(() => {
    loadQuery({ slug: props.slug }, { fetchPolicy: 'store-or-network' })
    return () => {
      activeQueryRef.current?.dispose()
      disposeQuery()
    }
  }, [loadQuery, disposeQuery, props.slug])

  return html`
    <${ErrorBoundary}
      key=${retryVersion}
      label="Wiki 페이지"
      fallback=${(error: Error, reset: () => void) => html`
        <div className="kn-detail-pad">
          ${linkedPageAbsent && html`<${LinkedItemAbsent} kind="Wiki 페이지" id=${props.slug} class="kn-notice kn-notice--warn" />`}
          <div className="kn-notice kn-notice--err" role="alert">${error.message}</div>
          <button type="button" className="btn-ghost" onClick=${() => { refresh(); reset() }}>다시 시도</button>
        </div>
      `}
    >
      <${Suspense} fallback=${html`<div className="kn-detail-pad"><span className="dtable-absent">Wiki 페이지 불러오는 중…</span></div>`}>
        ${queryRef
          ? html`<${WikiPageDetailAnswer} ...${props} linked=${props.linked ?? false} queryRef=${queryRef} />`
          : html`<div className="kn-detail-pad"><span className="dtable-absent">Wiki 페이지 불러오는 중…</span></div>`}
      <//>
    <//>
  `
}
