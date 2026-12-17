import { graphql } from 'relay-runtime'
import { authSession, canAccessMemberWorkspace } from '../core/auth'
import { fetchRelayQuery } from '../core/relay-environment'
import { resourceCache, type Observed } from '../core/resource-cache'
import type { ApiError } from '../core/transport'
import { err, ok, type Result } from '../lib/result'
import type { WikiEmbedIndexQuery } from '../__generated__/WikiEmbedIndexQuery.graphql'
import {
  WIKI_SOURCES,
  type WikiDuplicateCandidate,
  type WikiIndexData,
  type WikiLintFinding,
  type WikiPageSummary,
  type WikiSource,
} from '../workspaces/knowledge/types'

const wikiTabIndexQuery = graphql`
  query WikiEmbedIndexQuery {
    wikiIndex {
      pagesTotal
      pagesReadable
      pagesUnreadable
      pages(first: 100, sort: UPDATED) {
        edges {
          node {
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
            backlinkCount
            outgoingLinkCount
            sourcesCount
            hearsayCount
            sha256
          }
        }
      }
      unreadablePages {
        file
        reason
      }
      lint {
        totalFindings
        logHoleSuppressed
        orphans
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
    }
  }
`

type RelayWikiSource = WikiEmbedIndexQuery['response']['wikiIndex']['pages']['edges'][number]['node']['source']
type RelayWikiLintKind = WikiEmbedIndexQuery['response']['wikiIndex']['lint']['findings'][number]['kind']
type RelayWikiLintFinding = WikiEmbedIndexQuery['response']['wikiIndex']['lint']['findings'][number]
type RelayWikiDuplicateCandidate = WikiEmbedIndexQuery['response']['wikiIndex']['lint']['duplicateTitleCandidates'][number]

export const WIKI_INDEX_KEY = 'kn:wiki:index'

function relayDecodeError(message: string): ApiError {
  return {
    kind: 'decode',
    status: 200,
    code: 'decode_failed',
    message,
    retryable: false,
  }
}

function compareCodeUnits(a: string, b: string): number {
  return a < b ? -1 : a > b ? 1 : 0
}

export function mapWikiSource(value: RelayWikiSource): WikiSource {
  switch (value) {
    case 'DIRECT_EXPERIENCE':
      return 'direct_experience'
    case 'RESEARCH':
      return 'research'
    case 'EXPERIMENT':
      return 'experiment'
    case 'OBSERVATION':
      return 'observation'
    default: {
      const unnamed: '%future added value' = value
      throw new Error(`알 수 없는 Wiki 출처 값입니다: ${String(unnamed)}`)
    }
  }
}

function mapWikiLintKind(kind: RelayWikiLintKind): string {
  switch (kind) {
    case 'BROKEN_LINK':
      return 'broken_link'
    case 'UNSUPPORTED_LINK':
      return 'unsupported_link'
    case 'BROKEN_MEDIA_EMBED':
      return 'broken_media_embed'
    case 'BROKEN_WIKI_EMBED':
      return 'broken_wiki_embed'
    case 'BROKEN_ARTIFACT_EMBED':
      return 'broken_artifact_embed'
    case 'INVALID_EMBED':
      return 'invalid_embed'
    case 'UNSUPPORTED_EMBED':
      return 'unsupported_embed'
    case 'ORPHAN':
      return 'orphan'
    case 'ORPHAN_UNCONFIRMED':
      return 'orphan_unconfirmed'
    case 'MISSING_SOURCES':
      return 'missing_sources'
    case 'HEARSAY_ONLY':
      return 'hearsay_only'
    case 'UNREADABLE_PAGE':
      return 'unreadable_page'
    case 'REVISION_LOG_GAP':
      return 'revision_log_gap'
    case 'REVISION_LOG_HOLE':
      return 'revision_log_hole'
    default: {
      const unnamed: '%future added value' = kind
      return String(unnamed).toLowerCase()
    }
  }
}

export function mapWikiLintFinding(f: RelayWikiLintFinding): WikiLintFinding {
  return {
    kind: mapWikiLintKind(f.kind),
    subject: f.subject,
    ...(f.page != null ? { page: f.page } : {}),
    ...(f.file != null ? { file: f.file } : {}),
    ...(f.line != null ? { line: f.line } : {}),
    ...(f.target != null ? { target: f.target } : {}),
    ...(f.form != null ? { form: f.form } : {}),
    ...(f.reason != null ? { reason: f.reason } : {}),
  }
}

function mapWikiDuplicateCandidate(c: RelayWikiDuplicateCandidate): WikiDuplicateCandidate {
  return {
    page_a: c.pageA,
    title_a: c.titleA,
    page_b: c.pageB,
    title_b: c.titleB,
    reason: c.reason,
  }
}

function mapWikiLintCounts(
  counts: readonly { readonly kind: RelayWikiLintKind; readonly count: number }[],
  duplicateTitleCandidatesCount: number,
): Readonly<Record<string, number>> {
  const out: Record<string, number> = {
    duplicate_title_candidates: duplicateTitleCandidatesCount,
  }
  for (const row of counts) {
    out[mapWikiLintKind(row.kind)] = row.count
  }
  return out
}

function deriveWikiIndexFacets(pages: readonly WikiPageSummary[]): {
  readonly tags: readonly { readonly tag: string; readonly count: number }[]
  readonly sources: Readonly<Record<string, number>>
} {
  const tagCounts = new Map<string, number>()
  const sourceCounts: Record<string, number> = {}
  for (const s of WIKI_SOURCES) {
    sourceCounts[s] = 0
  }
  for (const p of pages) {
    if (p.source !== null) {
      sourceCounts[p.source] = (sourceCounts[p.source] ?? 0) + 1
    }
    for (const t of p.tags) {
      tagCounts.set(t, (tagCounts.get(t) ?? 0) + 1)
    }
  }
  const tags = [...tagCounts.entries()]
    .map(([tag, count]) => ({ tag, count }))
    .sort((a, b) => {
      const c = b.count - a.count
      return c !== 0 ? c : compareCodeUnits(a.tag, b.tag)
    })
  return { tags, sources: sourceCounts }
}

function mapWikiIndexResponse(data: WikiEmbedIndexQuery['response']): Result<WikiIndexData, ApiError> {
  const raw = data?.wikiIndex
  if (!raw) {
    return err(relayDecodeError('Wiki 인덱스 응답 형식이 올바르지 않습니다.'))
  }
  if (!Array.isArray(raw.pages.edges)) {
    return err(relayDecodeError('Wiki 인덱스 응답의 pages.edges 필드가 배열이 아닙니다.'))
  }
  if (!Array.isArray(raw.unreadablePages)) {
    return err(relayDecodeError('Wiki 인덱스 응답의 unreadablePages 필드가 배열이 아닙니다.'))
  }
  if (!raw.lint) {
    return err(relayDecodeError('Wiki 인덱스 응답의 lint 필드가 누락되었습니다.'))
  }
  if (!Array.isArray(raw.lint.counts)) {
    return err(relayDecodeError('Wiki Lint 응답의 counts 필드가 배열이 아닙니다.'))
  }
  if (!Array.isArray(raw.lint.orphans)) {
    return err(relayDecodeError('Wiki Lint 응답의 orphans 필드가 배열이 아닙니다.'))
  }
  if (!Array.isArray(raw.lint.duplicateTitleCandidates)) {
    return err(relayDecodeError('Wiki Lint 응답의 duplicateTitleCandidates 필드가 배열이 아닙니다.'))
  }
  if (!Array.isArray(raw.lint.findings)) {
    return err(relayDecodeError('Wiki Lint 응답의 findings 필드가 배열이 아닙니다.'))
  }
  try {
    const pages: WikiPageSummary[] = raw.pages.edges.map((edge, index) => {
      const row = edge.node
      if (!row || typeof row !== 'object') {
        throw new Error(`Wiki 인덱스 응답의 pages[${index}] 항목은 JSON 객체가 필요합니다.`)
      }
      return {
        slug: row.slug,
        file: row.file,
        title: row.title,
        summary: row.summary,
        source: mapWikiSource(row.source),
        author: row.author,
        created: row.created,
        updated: row.updated,
        revision: row.revision,
        tags: row.tags,
        backlink_count: row.backlinkCount,
        outgoing_link_count: row.outgoingLinkCount,
        sources_count: row.sourcesCount,
        hearsay_count: row.hearsayCount,
        sha256: row.sha256,
      }
    })
    const { tags, sources } = deriveWikiIndexFacets(pages)
    return ok({
      pages_total: raw.pagesTotal,
      pages_readable: raw.pagesReadable,
      pages_unreadable: raw.pagesUnreadable,
      pages,
      unreadable_pages: raw.unreadablePages.map((u) => ({ file: u.file, reason: u.reason })),
      tags,
      sources,
      lint: {
        total_findings: raw.lint.totalFindings,
        log_hole_suppressed: raw.lint.logHoleSuppressed,
        orphans: raw.lint.orphans,
        counts: mapWikiLintCounts(raw.lint.counts, raw.lint.duplicateTitleCandidates.length),
        duplicate_title_candidates: raw.lint.duplicateTitleCandidates.map(mapWikiDuplicateCandidate),
        findings: raw.lint.findings.map(mapWikiLintFinding),
      },
    })
  } catch (cause) {
    return err(relayDecodeError(cause instanceof Error ? cause.message : 'Wiki 인덱스 응답 해석 실패'))
  }
}

export function readWikiIndex(reason: 'mount' | 'manual'): Promise<Observed<WikiIndexData>> {
  if (!canAccessMemberWorkspace(authSession.peek())) {
    return Promise.resolve(resourceCache.observe<WikiIndexData>(WIKI_INDEX_KEY).peek())
  }
  return resourceCache.fetch<WikiIndexData>(
    WIKI_INDEX_KEY,
    async (signal) => {
      const res = await fetchRelayQuery<WikiEmbedIndexQuery>(wikiTabIndexQuery, {}, { signal })
      return res.ok ? mapWikiIndexResponse(res.value) : res
    },
    { ttlMs: 12_000, topics: ['wiki', 'wiki_updated'], reason },
  )
}
