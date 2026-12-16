/**
 * `3 Knowledge > Librarian Wiki` Tab (`wiki-tab.ts` — BRAND NEW!)
 *
 * - `MasterDetail`:
 *   - Clustered page index (`Query.wikiIndex`) with client-side tag/source facets & sort.
 *   - Live search (`Query.wikiSearch`).
 *   - Lint findings panel (`Query.wikiLint`).
 *   - Wiki Log timeline (`Query.wikiLog`).
 *   - Safe sanitized Markdown preview (`marked` + `dompurify`).
 *   - CAS Markdown Editor (`PUT /api/v1/wiki/:slug` sending `expected_sha256` & `expected_revision`)
 *     with explicit **`409 conflict_cas` reload-and-diff recovery** (`Query.wikiPage`)!
 */

import { html } from '../../lib/html'
import { useManualTabs } from '../../components/primitives/use-manual-tabs'
import {
  useCallback,
  useEffect,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
  type SyntheticEvent,
  type DragEvent as ReactDragEvent,
  type KeyboardEvent as ReactKeyboardEvent,
  type MouseEvent as ReactMouseEvent,
} from 'react'
import './wiki-editor.css'
import { MarkdownContent, type LinkRewrite } from '../../components/common/markdown-renderer'
import {
  authSession,
  canAccessMemberWorkspace,
  canManageWorkspaceContent,
  isSharedWorkspaceReadOnly,
  currentSessionEpoch,
  isEpochCurrent,
  sessionEpoch,
} from '../../core/auth'
import { markViewSynced } from '../../core/observer'
import { graphql } from 'relay-runtime'
import { fetchRelayQuery } from '../../core/relay-environment'
import { resourceCache, type Observed } from '../../core/resource-cache'
import { apiMutateV2, type ApiError } from '../../core/transport'
import { err, ok, type Result } from '../../lib/result'
import type { WikiTabIndexQuery } from '../../__generated__/WikiTabIndexQuery.graphql'
import type { WikiTabLintQuery } from '../../__generated__/WikiTabLintQuery.graphql'
import type { WikiTabLogQuery } from '../../__generated__/WikiTabLogQuery.graphql'
import type { WikiTabPageQuery } from '../../__generated__/WikiTabPageQuery.graphql'
import type { WikiTabSearchQuery } from '../../__generated__/WikiTabSearchQuery.graphql'
import { KeeperBadge } from '../../components/keeper-badge'
import { LinkedItemAbsent, MasterDetail } from '../../components/primitives/master-detail'
import { RefreshButton } from '../../components/primitives/refresh-button'
import { VirtualList } from '../../components/primitives/virtual-list'
import { computeMarkdownLineDiff } from './wiki-diff'
import { formatRelativeTime } from '../../lib/format-time'
import { dataTransferHasFiles, WORKSPACE_MEDIA_ACCEPT, useWorkspaceMediaComposer } from '../../lib/use-workspace-media-composer'
import { navigate, resolveRoute } from '../../routes/router'
import { pushShellToast } from '../../shell/shell-state'
import { WikiEmbedPicker, type WikiEmbedPages } from './wiki-embed-picker'
import { DocumentTabs, reorderDocumentTabs, type DocumentTabItem } from './document-tabs'
import {
  EditorFormatBar,
  SlashCommandMenu,
  UploadQueuePanel,
  filterSlashCommands,
  type SlashCommandOption,
} from './unified-doc-editor'
import { wikiLintCountLabel, wikiLintCountTone, wikiLintKindLabel, wikiLintKindTone } from './wiki-lint-kind'
import {
  WIKI_LINK_KINDS,
  WIKI_SOURCES,
  type WikiDuplicateCandidate,
  type WikiIndexData,
  type WikiLintData,
  type WikiLintFinding,
  type WikiLogData,
  type WikiLinkKind,
  type WikiLogEntry,
  type WikiOutgoingLink,
  type WikiPageData,
  type WikiPageSummary,
  type WikiPutRespData,
  type WikiSearchData,
  type WikiSearchResultItem,
  type WikiSource,
  type WorkspaceViewProps,
} from './types'
import { WikiBodyWithToc } from './wiki-toc'
import { ROUTE, entityPath } from '../../routes/paths'
import { isImeComposing } from '../../lib/keyboard'

const wikiTabIndexQuery = graphql`
  query WikiTabIndexQuery {
    wikiIndex {
      pagesTotal
      pagesReadable
      pagesUnreadable
      pages {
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
      unreadablePages {
        file
        reason
      }
      lint {
        totalFindings
      }
    }
  }
`

const wikiTabPageQuery = graphql`
  query WikiTabPageQuery($slug: String!) {
    wikiPage(slug: $slug) {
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

const wikiTabLintQuery = graphql`
  query WikiTabLintQuery {
    wikiLint {
      pagesTotal
      pagesUnreadable
      logHoleSuppressed
      logUnknownAction
      logUnreadableLine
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
`

const wikiTabLogQuery = graphql`
  query WikiTabLogQuery($limit: Int) {
    wikiLog(limit: $limit) {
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
  }
`

const wikiTabSearchQuery = graphql`
  query WikiTabSearchQuery($query: String!, $limit: Int) {
    wikiSearch(query: $query, limit: $limit) {
      query
      limit
      results {
        slug
        title
        summary
        source
        updated
        revision
        tags
        score
        matchTier
        snippets {
          line
          text
        }
      }
    }
  }
`

type RelayWikiSource = WikiTabPageQuery['response']['wikiPage']['source']
type RelayWikiLintKind = WikiTabLintQuery['response']['wikiLint']['findings'][number]['kind']
type RelayWikiLinkKind = WikiTabPageQuery['response']['wikiPage']['outgoingLinks'][number]['kind']
type RelayWikiSearchTier = WikiTabSearchQuery['response']['wikiSearch']['results'][number]['matchTier']
type RelayWikiLintFinding = WikiTabLintQuery['response']['wikiLint']['findings'][number]
type RelayWikiDuplicateCandidate = WikiTabLintQuery['response']['wikiLint']['duplicateTitleCandidates'][number]

function isRuntimeArray(v: unknown): boolean {
  return Array.isArray(v)
}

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

function mapWikiSource(value: RelayWikiSource): WikiSource {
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

function isWikiLinkKind(value: string): value is WikiLinkKind {
  return (WIKI_LINK_KINDS as readonly string[]).includes(value)
}

function mapWikiLinkKind(kind: RelayWikiLinkKind, shape: string | null | undefined): WikiLinkKind {
  switch (kind) {
    case 'PAGE':
      return 'page'
    case 'OWN_FILE':
      return 'own_file'
    case 'EXTERNAL':
      return 'external'
    case 'INVALID_NAME':
      return 'invalid_name'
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

function mapWikiSearchTier(tier: RelayWikiSearchTier): 'whole_query' | 'every_term' {
  switch (tier) {
    case 'WHOLE_QUERY':
      return 'whole_query'
    case 'EVERY_TERM':
      return 'every_term'
    default: {
      const unnamed: '%future added value' = tier
      throw new Error(`알 수 없는 Wiki 검색 일치 등급입니다: ${String(unnamed)}`)
    }
  }
}

function mapWikiLintFinding(f: RelayWikiLintFinding): WikiLintFinding {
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

function summarizeWikiPageLint(findings: readonly WikiLintFinding[]) {
  const warningCounts = new Map<string, number>()
  let warningCount = 0
  let unfollowedLinkCount = 0
  for (const finding of findings) {
    if (finding.kind === 'unsupported_link') {
      unfollowedLinkCount += 1
      continue
    }
    warningCount += 1
    warningCounts.set(finding.kind, (warningCounts.get(finding.kind) ?? 0) + 1)
  }
  return {
    warningCount,
    warningLabels: [...warningCounts].map(([kind, count]) =>
      `${wikiLintKindLabel(kind)}${count > 1 ? ` ${count}건` : ''}`),
    unfollowedLinkCount,
  }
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

function filterAndSortWikiPages(
  pages: readonly WikiPageSummary[],
  sort: 'updated' | 'title' | 'rank',
  tagFilter: string,
  sourceFilter: string,
): readonly WikiPageSummary[] {
  const wantedTag = tagFilter.trim().toLowerCase()
  const wantedSource = sourceFilter.trim()
  const filtered = pages.filter((p) => {
    const tagOk = wantedTag === '' || p.tags.some((t) => t.toLowerCase() === wantedTag)
    const sourceOk = wantedSource === '' || p.source === wantedSource
    return tagOk && sourceOk
  })
  const sorted = [...filtered]
  switch (sort) {
    case 'title':
      sorted.sort((a, b) => compareCodeUnits(a.title.toLowerCase(), b.title.toLowerCase()))
      break
    case 'updated':
      sorted.sort((a, b) => {
        const c = compareCodeUnits(b.updated ?? '', a.updated ?? '')
        return c !== 0 ? c : compareCodeUnits(a.slug, b.slug)
      })
      break
    case 'rank':
      sorted.sort((a, b) => {
        const c = (b.backlink_count ?? 0) - (a.backlink_count ?? 0)
        return c !== 0 ? c : compareCodeUnits(a.slug, b.slug)
      })
      break
  }
  return sorted
}

function mapWikiIndexResponse(data: WikiTabIndexQuery['response']): Result<WikiIndexData, ApiError> {
  const raw = data?.wikiIndex
  if (!raw) {
    return err(relayDecodeError('Wiki 인덱스 응답 형식이 올바르지 않습니다.'))
  }
  if (!isRuntimeArray(raw.pages)) {
    return err(relayDecodeError('Wiki 인덱스 응답의 pages 필드가 배열이 아닙니다.'))
  }
  if (!isRuntimeArray(raw.unreadablePages)) {
    return err(relayDecodeError('Wiki 인덱스 응답의 unreadablePages 필드가 배열이 아닙니다.'))
  }
  if (!raw.lint) {
    return err(relayDecodeError('Wiki 인덱스 응답의 lint 필드가 누락되었습니다.'))
  }
  try {
    const pages: WikiPageSummary[] = raw.pages.map((row, index) => {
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
        counts: {},
        log_hole_suppressed: false,
        orphans: [],
        duplicate_title_candidates: [],
        findings: [],
      },
    })
  } catch (cause) {
    return err(relayDecodeError(cause instanceof Error ? cause.message : 'Wiki 인덱스 응답 해석 실패'))
  }
}

function mapWikiPageResponse(data: WikiTabPageQuery['response']): Result<WikiPageData, ApiError> {
  const p = data?.wikiPage
  if (!p) {
    return err(relayDecodeError('Wiki 페이지 응답 형식이 올바르지 않습니다.'))
  }
  if (typeof p.slug !== 'string' || typeof p.title !== 'string' || typeof p.bodyMarkdown !== 'string') {
    return err(relayDecodeError(`Wiki 페이지 응답의 필수 필드(slug/title/bodyMarkdown)가 누락되었습니다 (title=${String(p.title)}).`))
  }
  if (!isRuntimeArray(p.tags)) {
    return err(relayDecodeError('Wiki 페이지 응답의 tags 필드가 배열이 아닙니다.'))
  }
  if (!isRuntimeArray(p.outgoingLinks)) {
    return err(relayDecodeError('Wiki 페이지 응답의 outgoingLinks 필드가 배열이 아닙니다.'))
  }
  if (!isRuntimeArray(p.backlinks)) {
    return err(relayDecodeError('Wiki 페이지 응답의 backlinks 필드가 배열이 아닙니다.'))
  }
  if (!isRuntimeArray(p.lintFindings)) {
    return err(relayDecodeError('Wiki 페이지 응답의 lintFindings 필드가 배열이 아닙니다.'))
  }
  try {
    return ok({
      page: p.slug,
      slug: p.slug,
      file: p.file,
      frontmatter: {
        title: p.title,
        summary: p.summary,
        source: mapWikiSource(p.source),
        author: p.author,
        created: p.created,
        updated: p.updated,
        revision: p.revision,
        tags: p.tags,
      },
      sha256: p.sha256,
      body_markdown: p.bodyMarkdown,
      outgoing_links: p.outgoingLinks.map((link): WikiOutgoingLink => ({
        text: link.text,
        kind: mapWikiLinkKind(link.kind, link.shape),
        target: link.target,
        raw: link.raw,
        line: link.line,
        exists: link.exists ?? null,
      })),
      backlinks: p.backlinks,
      lint_findings: p.lintFindings.map(mapWikiLintFinding),
    })
  } catch (cause) {
    return err(relayDecodeError(cause instanceof Error ? cause.message : 'Wiki 페이지 응답 해석 실패'))
  }
}

function mapWikiLintResponse(data: WikiTabLintQuery['response']): Result<WikiLintData, ApiError> {
  const l = data?.wikiLint
  if (!l) {
    return err(relayDecodeError('Wiki Lint 응답 형식이 올바르지 않습니다.'))
  }
  if (!isRuntimeArray(l.counts)) {
    return err(relayDecodeError('Wiki Lint 응답의 counts 필드가 배열이 아닙니다.'))
  }
  if (!isRuntimeArray(l.duplicateTitleCandidates)) {
    return err(relayDecodeError('Wiki Lint 응답의 duplicateTitleCandidates 필드가 배열이 아닙니다.'))
  }
  if (!isRuntimeArray(l.findings)) {
    return err(relayDecodeError('Wiki Lint 응답의 findings 필드가 배열이 아닙니다.'))
  }
  return ok({
    pages_total: l.pagesTotal,
    pages_unreadable: l.pagesUnreadable,
    log_hole_suppressed: l.logHoleSuppressed,
    log_unknown_action: l.logUnknownAction,
    log_unreadable_line: l.logUnreadableLine,
    counts: mapWikiLintCounts(l.counts, l.duplicateTitleCandidates.length),
    duplicate_title_candidates: l.duplicateTitleCandidates.map(mapWikiDuplicateCandidate),
    findings: l.findings.map(mapWikiLintFinding),
  })
}

function mapWikiLogResponse(data: WikiTabLogQuery['response']): Result<WikiLogData, ApiError> {
  const l = data?.wikiLog
  if (!l) {
    return err(relayDecodeError('Wiki 로그 응답 형식이 올바르지 않습니다.'))
  }
  if (!isRuntimeArray(l.entries)) {
    return err(relayDecodeError('Wiki 로그 응답의 entries 필드가 배열이 아닙니다.'))
  }
  return ok({
    total_lines: l.totalLines,
    unknown_action: l.unknownAction,
    unreadable_line: l.unreadableLine,
    limit: l.limit,
    entries: l.entries.map((entry): WikiLogEntry => ({
      idx: entry.idx,
      written_at_unix: entry.writtenAt,
      action: entry.action,
      revision: entry.revision,
      page: entry.page,
      author: entry.author ?? null,
      note: entry.note ?? null,
    })),
  })
}

function mapWikiSearchResponse(data: WikiTabSearchQuery['response']): Result<WikiSearchData, ApiError> {
  const s = data?.wikiSearch
  if (!s) {
    return err(relayDecodeError('Wiki 검색 응답 형식이 올바르지 않습니다.'))
  }
  if (!isRuntimeArray(s.results)) {
    return err(relayDecodeError('Wiki 검색 응답의 results 필드가 배열이 아닙니다.'))
  }
  try {
    const results: WikiSearchResultItem[] = s.results.map((r, index) => {
      if (!r || typeof r !== 'object') {
        throw new Error(`Wiki 검색 응답의 results[${index}] 항목은 JSON 객체가 필요합니다.`)
      }
      return {
        slug: r.slug,
        title: r.title,
        summary: r.summary,
        source: mapWikiSource(r.source),
        updated: r.updated,
        revision: r.revision,
        tags: r.tags,
        score: r.score,
        match_tier: mapWikiSearchTier(r.matchTier),
        snippets: r.snippets.map((sn) => ({ line: sn.line, text: sn.text })),
      }
    })
    return ok({
      query: s.query,
      count: results.length,
      limit: s.limit,
      results,
    })
  } catch (cause) {
    return err(relayDecodeError(cause instanceof Error ? cause.message : 'Wiki 검색 응답 해석 실패'))
  }
}

type WikiLeftView = 'pages' | 'lint' | 'log'
type WikiEditorViewMode = 'write' | 'split' | 'preview'

const SPLIT_PREVIEW_DEBOUNCE_MS = 150
const WIKI_INDEX_KEY = 'kn:wiki:index'
const NO_ALL_PAGES_MESSAGE = '전체 위키 목록을 받지 못했습니다.'

function readWikiIndex(reason: 'mount' | 'manual'): Promise<Observed<WikiIndexData>> {
  if (!canAccessMemberWorkspace(authSession.peek())) {
    return Promise.resolve(resourceCache.observe<WikiIndexData>(WIKI_INDEX_KEY).peek())
  }
  return resourceCache.fetch<WikiIndexData>(
    WIKI_INDEX_KEY,
    async (signal) => {
      const res = await fetchRelayQuery<WikiTabIndexQuery>(wikiTabIndexQuery, {}, { signal })
      return res.ok ? mapWikiIndexResponse(res.value) : res
    },
    { ttlMs: 12_000, topics: ['wiki', 'wiki_updated'], reason },
  )
}

async function readWikiPage(slug: string, signal?: AbortSignal): Promise<Result<WikiPageData, ApiError>> {
  const res = await fetchRelayQuery<WikiTabPageQuery>(wikiTabPageQuery, { slug }, { signal })
  return res.ok ? mapWikiPageResponse(res.value) : res
}

function embedPagesOf(obs: Observed<WikiIndexData>): WikiEmbedPages {
  switch (obs.kind) {
    case 'loading':
      return { kind: 'loading' }
    case 'value':
      return { kind: 'ready', pages: obs.data.pages }
    case 'failed':
      return { kind: 'failed', message: obs.error.message }
    case 'absent':
    case 'unreported':
      return { kind: 'failed', message: obs.reason ?? NO_ALL_PAGES_MESSAGE }
  }
}

interface CasConflictState {
  readonly serverPage: WikiPageData
  readonly localBody: string
  readonly localTitle: string
  readonly localSummary: string
  readonly message: string
}

const NEW_WIKI_TAB_ID = '__new__'

interface WikiDraftState {
  readonly slug: string
  readonly title: string
  readonly summary: string
  readonly source: WikiSource
  readonly tags: string
  readonly body: string
  readonly note: string
  readonly expectedSha: string | null
  readonly expectedRev: number | null
  readonly casConflict: CasConflictState | null
}

function createDraftFromPage(page: WikiPageData, summary: string, source: WikiSource): WikiDraftState {
  return {
    slug: page.slug,
    title: page.frontmatter.title,
    summary,
    source,
    tags: page.frontmatter.tags.join(', '),
    body: page.body_markdown,
    note: '',
    expectedSha: page.sha256,
    expectedRev: page.frontmatter.revision,
    casConflict: null,
  }
}

function createEmptyNewPageDraft(): WikiDraftState {
  return {
    slug: '',
    title: '',
    summary: '',
    source: 'observation',
    tags: '',
    body: '',
    note: 'create page',
    expectedSha: null,
    expectedRev: null,
    casConflict: null,
  }
}

export function WikiTab(props: WorkspaceViewProps) {
  const session = authSession.value
  const epoch = sessionEpoch.value
  const canReadMember = canAccessMemberWorkspace(session)
  const canReadDiagnostics = canReadMember && !isSharedWorkspaceReadOnly(session)
  const editLocked = !canManageWorkspaceContent(session)
  const canUploadAttachments = !editLocked
  const [requestedLeftView, setLeftView] = useState<WikiLeftView>('pages')
  const leftView = canReadDiagnostics ? requestedLeftView : 'pages'
  const [wikiIndex, setWikiIndex] = useState<WikiIndexData | null>(null)
  const lintObs = resourceCache.observe<WikiLintData>('kn:wiki:lint').value
  const logObs = resourceCache.observe<WikiLogData>('kn:wiki:log').value
  const lintData = lintObs.kind === 'value' ? lintObs.data : null
  const logData = logObs.kind === 'value' ? logObs.data : null
  const [loading, setLoading] = useState(true)
  const [loadError, setLoadError] = useState<string | null>(null)

  // Filters & Live Search
  const [tagFilter, setTagFilter] = useState('')
  const [sourceFilter, setSourceFilter] = useState('')
  const [sort, setSort] = useState<'updated' | 'title' | 'rank'>('updated')
  const [searchQuery, setSearchQuery] = useState('')
  const [searchResult, setSearchResult] = useState<WikiSearchData | null>(null)
  const [searching, setSearching] = useState(false)

  // Active Page & Per-Tab Editor Drafts / CAS Recovery
  const [selectedSlug, setSelectedSlug] = useState<string | null>(props.entityId ?? null)
  const [openSlugs, setOpenSlugs] = useState<readonly string[]>(() => (props.entityId ? [props.entityId] : []))
  const [pageDetail, setPageDetail] = useState<WikiPageData | null>(null)
  const [pageError, setPageError] = useState<string | null>(null)
  const pageAbortRef = useRef<AbortController | null>(null)

  const [creatingNew, setCreatingNew] = useState(false)
  const [draftsBySlug, setDraftsBySlug] = useState<ReadonlyMap<string, WikiDraftState>>(() => new Map())
  const [newPageDraft, setNewPageDraft] = useState<WikiDraftState | null>(null)
  const [slashMenuOpen, setSlashMenuOpen] = useState(false)
  const [slashQuery, setSlashQuery] = useState('')
  const [slashActiveIdx, setSlashActiveIdx] = useState(0)
  const [saving, setSaving] = useState(false)
  const [saveFeedback, setSaveFeedback] = useState<{ kind: 'err'; message: string } | null>(null)
  const [blockedDropNotice, setBlockedDropNotice] = useState<string | null>(null)
  const [editorViewMode, setEditorViewMode] = useState<WikiEditorViewMode>('split')
  const editorTabs = useManualTabs(editorViewMode)
  const [previewBody, setPreviewBody] = useState('')
  const submitSaveRef = useRef<() => Promise<void>>(async () => {})
  const savingRef = useRef(false)
  const saveAbortRef = useRef<AbortController | null>(null)
  const mountedRef = useRef(true)
  const indexSeqRef = useRef(0)
  const searchAbortRef = useRef<AbortController | null>(null)
  const preserveFeedbackSlugRef = useRef<string | null>(null)

  const selectedSlugRef = useRef(selectedSlug)
  selectedSlugRef.current = selectedSlug
  const creatingNewRef = useRef(creatingNew)
  creatingNewRef.current = creatingNew
  const draftsBySlugRef = useRef(draftsBySlug)
  draftsBySlugRef.current = draftsBySlug
  const newPageDraftRef = useRef(newPageDraft)
  newPageDraftRef.current = newPageDraft

  const activeDraft: WikiDraftState | null = creatingNew
    ? newPageDraft
    : (selectedSlug ? draftsBySlug.get(selectedSlug) ?? null : null)
  const editing = activeDraft !== null
  const editSlug = activeDraft?.slug ?? ''
  const editTitle = activeDraft?.title ?? ''
  const editSummary = activeDraft?.summary ?? ''
  const editSource: WikiSource = activeDraft?.source ?? 'observation'
  const editTags = activeDraft?.tags ?? ''
  const editBody = activeDraft?.body ?? ''
  const editNote = activeDraft?.note ?? ''
  const expectedSha = activeDraft?.expectedSha ?? null
  const expectedRev = activeDraft?.expectedRev ?? null
  const casConflict = activeDraft?.casConflict ?? null

  const updateActiveDraft = useCallback((patch: Partial<WikiDraftState>) => {
    if (creatingNewRef.current) {
      setNewPageDraft((prev) => (prev ? { ...prev, ...patch } : prev))
      return
    }
    const slug = selectedSlugRef.current
    if (!slug) return
    setDraftsBySlug((prev) => {
      const cur = prev.get(slug)
      if (!cur) return prev
      const next = new Map(prev)
      next.set(slug, { ...cur, ...patch })
      return next
    })
  }, [])

  const handleEditBodyChange = useCallback((nextBody: string) => {
    updateActiveDraft({ body: nextBody })
  }, [updateActiveDraft])

  const editorDraftKey = editing
    ? (creatingNew ? 'wiki:new' : `wiki:edit:${editSlug}`)
    : 'wiki:idle'

  const mediaComposer = useWorkspaceMediaComposer({
    value: editBody,
    onChange: handleEditBodyChange,
    draftKey: editorDraftKey,
    disabled: editLocked || saving || !canUploadAttachments,
  })
  const resetUploadUi = mediaComposer.reset

  const dropUploadAvailable = canUploadAttachments && editorViewMode !== 'preview' && !saving

  const handleBlockedDragOver = useCallback((e: ReactDragEvent) => {
    if (!dataTransferHasFiles(e.dataTransfer)) return
    e.preventDefault()
    if (e.dataTransfer) e.dataTransfer.dropEffect = 'none'
  }, [])

  const handleBlockedDrop = useCallback((e: ReactDragEvent) => {
    if (!dataTransferHasFiles(e.dataTransfer)) return
    e.preventDefault()
    e.stopPropagation()
    const msg = canUploadAttachments
      ? '현재 보기에서는 첨부 업로드 드롭을 사용할 수 없습니다. 편집 또는 분할 모드에서 올려 주세요.'
      : '첨부 업로드는 관리자 세션에서만 사용할 수 있습니다.'
    setBlockedDropNotice(msg)
    pushShellToast(msg, 'info')
  }, [canUploadAttachments])

  useLayoutEffect(() => {
    setBlockedDropNotice(null)
  }, [dropUploadAvailable, editorDraftKey])

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      searchAbortRef.current?.abort()
      saveAbortRef.current?.abort()
    }
  }, [])

  useEffect(() => {
    if (editLocked && (editing || draftsBySlug.size > 0 || newPageDraft !== null)) {
      resetUploadUi()
      setDraftsBySlug(new Map())
      setNewPageDraft(null)
      setCreatingNew(false)
    }
  }, [editLocked, editing, draftsBySlug, newPageDraft, resetUploadUi])

  const slashTriggerRef = useRef<{ readonly start: number; readonly end: number } | null>(null)

  useEffect(() => {
    slashTriggerRef.current = null
    setSlashMenuOpen(false)
    setSlashQuery('')
    setSlashActiveIdx(0)
    setPreviewBody(editBody)
  }, [editorDraftKey])

  useEffect(() => {
    if (!editing || editorViewMode === 'write') return
    if (editorViewMode === 'preview') {
      setPreviewBody(editBody)
      return
    }
    const timer = setTimeout(() => {
      setPreviewBody(editBody)
    }, SPLIT_PREVIEW_DEBOUNCE_MS)
    return () => clearTimeout(timer)
  }, [editing, editorViewMode, editBody])

  const sortRef = useRef(sort)
  sortRef.current = sort
  const tagFilterRef = useRef(tagFilter)
  tagFilterRef.current = tagFilter
  const sourceFilterRef = useRef(sourceFilter)
  sourceFilterRef.current = sourceFilter

  const loadIndex = useCallback(async (reason: 'mount' | 'manual' = 'mount') => {
    if (!canAccessMemberWorkspace(authSession.peek())) {
      setLoading(false)
      return
    }
    const seq = ++indexSeqRef.current
    const startEpoch = currentSessionEpoch()
    setLoading(true)
    setLoadError(null)
    const obs = await readWikiIndex(reason)
    if (!mountedRef.current || indexSeqRef.current !== seq || !isEpochCurrent(startEpoch)) return
    setLoading(false)
    if (obs.kind === 'value') {
      setWikiIndex(obs.data)
      markViewSynced()
      const ordered = filterAndSortWikiPages(
        obs.data.pages,
        sortRef.current,
        tagFilterRef.current,
        sourceFilterRef.current,
      )
      setSelectedSlug((prev) => {
        // A read keeps what is selected: the page the reader picked, or the
        // page a link names, in the index or not. The page is read by its
        // slug, so one the index does not list is shown or says why not.
        if (prev && (prev === props.entityId || obs.data.pages.some((p) => p.slug === prev))) return prev
        return ordered[0]?.slug ?? null
      })
    } else if (obs.kind === 'failed') {
      if (obs.error.kind === 'decode') setWikiIndex(null)
      setLoadError(obs.error.message)
    }
  }, [props.entityId])

  useEffect(() => {
    if (!canReadMember) {
      setLoading(false)
      return
    }
    void loadIndex('mount')
  }, [loadIndex, canReadMember, epoch])

  // `WIKI_INDEX_KEY` holds every page regardless of client-side filters, so the
  // embed picker shares the same cache entry without a duplicate fetch.
  const loadPickerPages = useCallback((reason: 'mount' | 'manual') => {
    if (!canAccessMemberWorkspace(authSession.peek())) return
    if (reason === 'manual') {
      void loadIndex('manual')
      return
    }
    const cur = resourceCache.peek<WikiIndexData>(WIKI_INDEX_KEY)
    if (!cur || (cur.kind === 'value' && cur.stale)) {
      void loadIndex('mount')
    }
  }, [loadIndex])

  const loadLint = useCallback((reason: 'mount' | 'manual') => {
    const currentSession = authSession.peek()
    if (!canAccessMemberWorkspace(currentSession) || isSharedWorkspaceReadOnly(currentSession)) return
    void resourceCache.fetch<WikiLintData>(
      'kn:wiki:lint',
      async (signal) => {
        const res = await fetchRelayQuery<WikiTabLintQuery>(wikiTabLintQuery, {}, { signal })
        return res.ok ? mapWikiLintResponse(res.value) : res
      },
      { reason, topics: ['wiki', 'wiki_updated'] },
    )
  }, [])
  const loadLog = useCallback((reason: 'mount' | 'manual') => {
    const currentSession = authSession.peek()
    if (!canAccessMemberWorkspace(currentSession) || isSharedWorkspaceReadOnly(currentSession)) return Promise.resolve(undefined)
    return resourceCache.fetch<WikiLogData>(
      'kn:wiki:log',
      async (signal) => {
        const res = await fetchRelayQuery<WikiTabLogQuery>(wikiTabLogQuery, { limit: 100 }, { signal })
        return res.ok ? mapWikiLogResponse(res.value) : res
      },
      { reason, topics: ['wiki', 'wiki_updated'] },
    )
  }, [])

  useEffect(() => {
    if (!canReadMember) return
    if (leftView === 'lint') loadLint('mount')
    if (leftView === 'log') void loadLog('mount')
  }, [leftView, loadLint, loadLog, canReadMember, epoch])

  // Live search via Query.wikiSearch
  const runSearch = useCallback(async (qRaw: string) => {
    searchAbortRef.current?.abort()
    if (!canAccessMemberWorkspace(authSession.peek())) {
      setSearching(false)
      return
    }
    const q = qRaw.trim()
    if (!q) {
      setSearchResult(null)
      setSearching(false)
      return
    }
    const ctrl = new AbortController()
    searchAbortRef.current = ctrl
    const startEpoch = currentSessionEpoch()
    setSearching(true)
    const rawRes = await fetchRelayQuery<WikiTabSearchQuery>(
      wikiTabSearchQuery,
      { query: q, limit: 30 },
      { signal: ctrl.signal },
    )
    const res = rawRes.ok ? mapWikiSearchResponse(rawRes.value) : rawRes
    if (!mountedRef.current || ctrl.signal.aborted || !isEpochCurrent(startEpoch)) return
    setSearching(false)
    if (res.ok) {
      setLoadError(null)
      setSearchResult(res.value)
    } else if (res.error.kind !== 'aborted' && res.error.kind !== 'epoch_stale') {
      if (res.error.kind === 'decode') setSearchResult(null)
      setLoadError(`위키 검색 실패: ${res.error.message}`)
    }
  }, [])

  // The address names a page: that page is selected, once for each address.
  useLayoutEffect(() => {
    if (props.entityId) {
      setCreatingNew(false)
      setSelectedSlug(props.entityId)
    }
  }, [props.entityId])

  useEffect(() => {
    if (!selectedSlug) return
    setOpenSlugs((prev) => (prev.includes(selectedSlug) ? prev : [...prev, selectedSlug]))
  }, [selectedSlug])

  const wikiTabItems = useMemo<readonly DocumentTabItem[]>(() => {
    const bySlug = new Map((wikiIndex?.pages ?? []).map((p) => [p.slug, p]))
    const items: DocumentTabItem[] = openSlugs.map((slug) => {
      const found = bySlug.get(slug)
      const title =
        (pageDetail?.slug === slug ? pageDetail.frontmatter.title : null)
        ?? found?.title
        ?? slug
      const isDirty = draftsBySlug.has(slug)
      return {
        id: slug,
        kind: 'wiki' as const,
        title,
        dirty: isDirty,
        badge: found ? `r${found.revision}` : undefined,
      }
    })
    if (newPageDraft !== null) {
      items.push({
        id: NEW_WIKI_TAB_ID,
        kind: 'wiki',
        title: newPageDraft.title.trim() || newPageDraft.slug.trim() || '새 페이지',
        dirty: true,
        badge: 'NEW',
      })
    }
    return items
  }, [openSlugs, wikiIndex, pageDetail, draftsBySlug, newPageDraft])

  const selectWikiTab = useCallback((id: string) => {
    if (id === NEW_WIKI_TAB_ID) {
      if (newPageDraftRef.current !== null) {
        setCreatingNew(true)
      }
      return
    }
    setCreatingNew(false)
    setSelectedSlug(id)
  }, [])

  const closeWikiTab = useCallback((slug: string) => {
    if (slug === NEW_WIKI_TAB_ID) {
      if (creatingNewRef.current) resetUploadUi()
      setNewPageDraft(null)
      setCreatingNew(false)
      setSaveFeedback(null)
      return
    }
    if (draftsBySlugRef.current.has(slug)) {
      if (!creatingNewRef.current && selectedSlugRef.current === slug) {
        resetUploadUi()
        setSaveFeedback(null)
      }
      setDraftsBySlug((prev) => {
        if (!prev.has(slug)) return prev
        const next = new Map(prev)
        next.delete(slug)
        return next
      })
    }
    setOpenSlugs((prev) => {
      const next = prev.filter((s) => s !== slug)
      if (selectedSlugRef.current === slug) {
        setSelectedSlug(next[next.length - 1] ?? null)
      }
      return next
    })
  }, [resetUploadUi])

  const applySlashCommand = useCallback((cmd: SlashCommandOption) => {
    const trigger = slashTriggerRef.current
    slashTriggerRef.current = null
    setSlashMenuOpen(false)
    setSlashQuery('')
    setSlashActiveIdx(0)
    if (trigger) {
      mediaComposer.replaceRange(trigger.start, trigger.end, cmd.snippet)
    } else {
      mediaComposer.insertSnippet(cmd.snippet)
    }
  }, [mediaComposer])

  const loadPage = useCallback(async (slug: string, signal?: AbortSignal) => {
    if (!canAccessMemberWorkspace(authSession.peek())) return null
    const startEpoch = currentSessionEpoch()
    setPageError(null)
    const res = await readWikiPage(slug, signal)
    if (!mountedRef.current || signal?.aborted || !isEpochCurrent(startEpoch)) return null
    if (!res.ok) {
      if (res.error.kind === 'decode') setPageDetail(null)
      setPageError(res.error.message)
      return null
    }
    setPageDetail(res.value)
    return res.value
  }, [])

  useEffect(() => {
    pageAbortRef.current?.abort()
    if (!selectedSlug || creatingNew || !canReadMember) return
    resetUploadUi()
    setPageDetail(null)
    if (preserveFeedbackSlugRef.current === selectedSlug) {
      preserveFeedbackSlugRef.current = null
    } else {
      setSaveFeedback(null)
    }
    const ctrl = new AbortController()
    pageAbortRef.current = ctrl
    void loadPage(selectedSlug, ctrl.signal)
    return () => {
      ctrl.abort()
    }
  }, [selectedSlug, creatingNew, canReadMember, epoch, loadPage, resetUploadUi])

  const refreshByHand = () => loadIndex('manual')

  const startEdit = (page: WikiPageData) => {
    if (!canManageWorkspaceContent(authSession.peek())) return
    const { summary, source } = page.frontmatter
    if (summary === null || source === null) {
      setSaveFeedback({ kind: 'err', message: '이 응답에는 summary 와 source 가 없어 편집할 수 없습니다.' })
      return
    }
    const draft = createDraftFromPage(page, summary, source)
    resetUploadUi()
    setSaveFeedback(null)
    setDraftsBySlug((prev) => {
      const next = new Map(prev)
      next.set(page.slug, draft)
      return next
    })
    setCreatingNew(false)
    setSelectedSlug(page.slug)
    setPreviewBody(draft.body)
  }

  const startNewPage = () => {
    if (!canManageWorkspaceContent(authSession.peek())) return
    resetUploadUi()
    setSaveFeedback(null)
    if (newPageDraftRef.current === null) {
      const fresh = createEmptyNewPageDraft()
      setNewPageDraft(fresh)
      setPreviewBody('')
    } else {
      setPreviewBody(newPageDraftRef.current.body)
    }
    setCreatingNew(true)
  }

  const cancelActiveEdit = () => {
    resetUploadUi()
    setSaveFeedback(null)
    if (creatingNewRef.current) {
      setNewPageDraft(null)
      setCreatingNew(false)
      return
    }
    const slug = selectedSlugRef.current
    if (!slug) return
    setDraftsBySlug((prev) => {
      if (!prev.has(slug)) return prev
      const next = new Map(prev)
      next.delete(slug)
      return next
    })
  }

  const submitSave = async (overrideCas?: { sha256: string; revision: number }) => {
    if (!canManageWorkspaceContent(authSession.peek()) || savingRef.current) return
    const wasCreatingNew = creatingNewRef.current
    const draftSlugKey = wasCreatingNew ? null : selectedSlugRef.current
    const draft = wasCreatingNew
      ? newPageDraftRef.current
      : (draftSlugKey ? draftsBySlugRef.current.get(draftSlugKey) ?? null : null)
    if (!draft) return
    if (mediaComposer.uploading) {
      setSaveFeedback({ kind: 'err', message: '이미지 업로드가 끝난 뒤 저장할 수 있습니다.' })
      return
    }
    const targetSlug = draft.slug.trim()
    if (!targetSlug || !draft.title.trim()) {
      setSaveFeedback({ kind: 'err', message: 'Slug와 페이지 제목을 모두 입력하세요.' })
      return
    }
    const startEpoch = currentSessionEpoch()
    saveAbortRef.current?.abort()
    const saveCtrl = new AbortController()
    saveAbortRef.current = saveCtrl
    savingRef.current = true
    setSaving(true)
    setSaveFeedback(null)
    const tags = draft.tags
      .split(',')
      .map((t) => t.trim())
      .filter(Boolean)
    const body: Record<string, unknown> = {
      title: draft.title.trim(),
      summary: draft.summary.trim(),
      source: draft.source,
      tags,
      body: draft.body,
      note: draft.note.trim() || 'dashboard edit',
    }
    const useSha = overrideCas?.sha256 ?? draft.expectedSha
    const useRev = overrideCas?.revision ?? draft.expectedRev
    if (!wasCreatingNew) {
      if (useSha) body.expected_sha256 = useSha
      if (useRev !== null) body.expected_revision = useRev
    }

    try {
      const res = await apiMutateV2<WikiPutRespData>(
        'PUT',
        `/api/v1/wiki/${encodeURIComponent(targetSlug)}`,
        body,
        { signal: saveCtrl.signal },
      )
      if (!mountedRef.current || !isEpochCurrent(startEpoch) || saveCtrl.signal.aborted) return

      if (!res.ok) {
        if (res.error.kind === 'conflict_cas' || res.error.status === 409 || res.error.code === 'conflict_cas') {
          // Explicit 409 conflict_cas reload-and-diff recovery
          const latestRes = await readWikiPage(targetSlug, saveCtrl.signal)
          if (!mountedRef.current || !isEpochCurrent(startEpoch) || saveCtrl.signal.aborted) return
          if (latestRes.ok) {
            const conflict: CasConflictState = {
              serverPage: latestRes.value,
              localBody: draft.body,
              localTitle: draft.title,
              localSummary: draft.summary,
              message: res.error.message || '409 conflict_cas: 다른 작성자가 페이지를 먼저 수정했습니다.',
            }
            if (wasCreatingNew) {
              setNewPageDraft((prev) => (prev ? { ...prev, casConflict: conflict } : prev))
            } else if (draftSlugKey) {
              setDraftsBySlug((prev) => {
                const cur = prev.get(draftSlugKey)
                if (!cur) return prev
                const next = new Map(prev)
                next.set(draftSlugKey, { ...cur, casConflict: conflict })
                return next
              })
            }
          } else {
            setSaveFeedback({
              kind: 'err',
              message: `409 CAS 충돌이 발생했으나 최신 페이지를 다시 읽지 못했습니다: ${latestRes.error.message}`,
            })
          }
          return
        }
        setSaveFeedback({ kind: 'err', message: `저장 실패: ${res.error.message}` })
        return
      }

      const stillOnThisDraft = wasCreatingNew
        ? creatingNewRef.current
        : (!creatingNewRef.current && selectedSlugRef.current === draftSlugKey)
      if (stillOnThisDraft) {
        preserveFeedbackSlugRef.current = res.value.slug
        resetUploadUi()
        setSaveFeedback(null)
      }
      if (wasCreatingNew) {
        setNewPageDraft(null)
        if (creatingNewRef.current) {
          setCreatingNew(false)
          setSelectedSlug(res.value.slug)
        } else {
          setOpenSlugs((prev) => (prev.includes(res.value.slug) ? prev : [...prev, res.value.slug]))
        }
      } else if (draftSlugKey) {
        setDraftsBySlug((prev) => {
          if (!prev.has(draftSlugKey)) return prev
          const next = new Map(prev)
          next.delete(draftSlugKey)
          return next
        })
        if (stillOnThisDraft) {
          setSelectedSlug(res.value.slug)
        }
      }
      pushShellToast(
        `${res.value.slug} (rev ${res.value.revision}) ${res.value.action === 'created' ? '생성' : '저장'} 완료`,
        'success',
      )
      resourceCache.invalidateTopic('wiki')
      await loadIndex('manual')
      if (!mountedRef.current || !isEpochCurrent(startEpoch) || saveCtrl.signal.aborted) return
      if (stillOnThisDraft || (wasCreatingNew && selectedSlugRef.current === res.value.slug)) {
        pageAbortRef.current?.abort()
        const ctrl = new AbortController()
        pageAbortRef.current = ctrl
        await loadPage(res.value.slug, ctrl.signal)
      }
    } finally {
      if (saveAbortRef.current === saveCtrl) {
        savingRef.current = false
        if (mountedRef.current) setSaving(false)
      }
    }
  }

  submitSaveRef.current = () => submitSave()

  useEffect(() => {
    if (!editing) return
    const onKeyDown = (e: KeyboardEvent) => {
      if (e.isComposing || e.keyCode === 229) return
      if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === 's') {
        e.preventDefault()
        if (!saving) void submitSaveRef.current()
      }
    }
    window.addEventListener('keydown', onKeyDown)
    return () => window.removeEventListener('keydown', onKeyDown)
  }, [editing, saving])

  const conflictDiff = useMemo(() => {
    if (!casConflict) return []
    return computeMarkdownLineDiff(casConflict.serverPage.body_markdown, casConflict.localBody)
  }, [casConflict])

  const displayedPages = useMemo(
    () => (wikiIndex ? filterAndSortWikiPages(wikiIndex.pages, sort, tagFilter, sourceFilter) : []),
    [wikiIndex, sort, tagFilter, sourceFilter],
  )

  const tags = wikiIndex?.tags ?? []
  const activeFilters = Number(Boolean(tagFilter)) + Number(Boolean(sourceFilter)) + Number(sort !== 'updated')
  const pageCount = wikiIndex?.pages_total ?? (loading ? '…' : '—')

  const masterPane = html`
    <div className="kn-pane-col">
      <div className="kn-pane-head kn-wiki-head">
        <select className="ap-select" aria-label="Wiki 보기" value=${leftView}
          onChange=${(event: SyntheticEvent) => setLeftView((event.currentTarget as HTMLSelectElement).value as WikiLeftView)}>
          <option value="pages">Pages (${pageCount})</option>
          ${canReadDiagnostics && html`<option value="lint">Lint (${wikiIndex?.lint.total_findings ?? (loading ? '…' : '—')})</option>`}
          ${canReadDiagnostics && html`<option value="log">Log</option>`}
        </select>
        <div className="kn-actions">
          ${!editLocked && html`<button type="button" className="btn-primary" data-opens-detail onClick=${startNewPage}>+ 새 페이지</button>`}
          <${RefreshButton} targetLabel="Wiki 목록" onRefresh=${refreshByHand} />
        </div>
      </div>

      ${leftView === 'pages' && html`
        <div className="kn-filter-bar kn-wiki-filter-bar">
          <form
            className="kn-search-row"
            onSubmit=${(e: SyntheticEvent) => {
              e.preventDefault()
              void runSearch(searchQuery)
            }}
          >
            <input
              type="search"
              className="kn-input kn-search-input"
              placeholder="Wiki 전문 검색…"
              value=${searchQuery}
              onInput=${(e: SyntheticEvent) => {
                const val = (e.target as HTMLInputElement).value
                setSearchQuery(val)
                if (!val.trim()) setSearchResult(null)
              }}
              aria-label="Wiki 검색"
            />
            <button type="submit" className="btn-ghost" disabled=${searching}>
              ${searching ? '검색 중…' : '검색'}
            </button>
          </form>

          <details className="kn-wiki-filters">
            <summary className="btn-ghost">필터${activeFilters > 0 ? ` (${activeFilters})` : ''}</summary>
            <div className="kn-toolbar">
              <select
                className="ap-select"
                value=${sourceFilter}
                onChange=${(e: SyntheticEvent) => setSourceFilter((e.target as HTMLSelectElement).value)}
                aria-label="출처 필터"
              >
                <option value="">전체 출처</option>
                ${WIKI_SOURCES.map((s) => html`<option key=${s} value=${s}>${s}</option>`)}
              </select>
              <select
                className="ap-select"
                value=${sort}
                onChange=${(e: SyntheticEvent) => setSort((e.target as HTMLSelectElement).value as 'updated' | 'title' | 'rank')}
                aria-label="페이지 정렬"
              >
                <option value="updated">최근 수정순</option>
                <option value="title">제목순</option>
                <option value="rank">연결 순위순</option>
              </select>
              ${(tags.length > 0 || tagFilter) && html`
                <select className="ap-select" aria-label="태그 필터" data-testid="wiki-tag-filter" value=${tagFilter}
                  onChange=${(event: SyntheticEvent) => setTagFilter((event.currentTarget as HTMLSelectElement).value)}>
                  <option value="">전체 태그 (${tags.length})</option>
                  ${tagFilter && !tags.some(t => t.tag === tagFilter) && html`<option value=${tagFilter}>#${tagFilter}</option>`}
                  ${tags.map(t => html`<option key=${t.tag} value=${t.tag}>#${t.tag} (${t.count})</option>`)}
                </select>
              `}
            </div>
          </details>
        </div>

        ${loadError && html`<div className="kn-notice kn-notice--err kn-inset" role="alert">${loadError}</div>`}

        ${searchResult
          ? html`
              <div className="kn-search-results">
                <div className="kn-row-meta">
                  <span>검색 결과: <strong>${searchResult.count}</strong>건 ("${searchResult.query}")</span>
                  <button type="button" className="btn-ghost kn-btn-compact" onClick=${() => { setSearchQuery(''); setSearchResult(null) }}>
                    검색 닫기
                  </button>
                </div>
                ${(searchResult.results ?? []).map((r) => html`
                  <button
                    key=${r.slug}
                    type="button"
                    className="kn-row-btn"
                    data-selected=${selectedSlug === r.slug ? 'true' : 'false'}
                    data-opens-detail
                    onClick=${() => selectWikiTab(r.slug)}
                  >
                    <div className="kn-row-top">
                      <span className="kn-row-title">${r.title}</span>
                      <span className="kn-badge kn-badge--info">${r.match_tier}</span>
                    </div>
                    <div className="kn-row-meta">
                      <span className="mono">${r.slug}</span>
                      <span>rev ${r.revision}</span>
                    </div>
                    ${r.snippets?.[0] && html`
                      <div className="kn-sub-line">
                        L${r.snippets[0].line}: ${r.snippets[0].text}
                      </div>
                    `}
                  </button>
                `)}
              </div>
            `
          : loading && !wikiIndex
            ? html`<div className="kn-detail-pad"><span className="dtable-absent">Wiki 인덱스 불러오는 중…</span></div>`
            : loadError && !wikiIndex
              ? null
              : html`
                  <${VirtualList}
                    items=${displayedPages}
                  estimateSize=${76}
                  height="100%"
                  ariaLabel="Wiki 페이지 목록"
                  keyboardNavigation=${true}
                  getItemKey=${(p: WikiPageSummary) => p.slug}
                  empty=${html`<div className="kn-detail-pad"><span className="dtable-absent">등록된 Wiki 페이지가 없습니다.</span></div>`}
                  renderItem=${(p: WikiPageSummary) => html`
                    <button
                      type="button"
                      className="kn-row-btn"
                      data-selected=${!creatingNew && selectedSlug === p.slug ? 'true' : 'false'}
                      onClick=${() => selectWikiTab(p.slug)}
                    >
                      <div className="kn-row-top">
                        <span className="kn-row-title">${p.title}</span>
                        ${p.source !== null && html`<span className="kn-badge">${p.source}</span>`}
                      </div>
                      <div className="kn-row-meta">
                        <span className="mono">${p.slug}</span>
                        <span className="tnum">rev ${p.revision}</span>
                        ${p.backlink_count !== null && html`<span className="tnum">← ${p.backlink_count}</span>`}
                        ${p.updated !== null && html`<span>${formatRelativeTime(p.updated)}</span>`}
                      </div>
                    </button>
                  `}
                />
              `}
      `}

      ${leftView === 'lint' && html`
        <div className="kn-detail-pad kn-scroll-pad">
          <div className="kn-section-head">
            <h3 className="kn-section-title">Wiki Lint Findings</h3>
            <button type="button" className="btn-ghost" onClick=${() => loadLint('manual')}>다시 검사</button>
          </div>
          ${(lintObs.kind === 'failed' || lintObs.kind === 'absent' || lintObs.kind === 'unreported')
            ? html`<div className="kn-notice kn-notice--err" role="alert">Lint 보고서 조회 실패: ${lintObs.kind === 'failed' ? lintObs.error.message : lintObs.reason ?? '응답을 확인할 수 없습니다.'}</div>`
            : !lintData
            ? html`<span className="dtable-absent">Lint 보고서 불러오는 중…</span>`
            : html`
                <div className="kn-chips">
                  ${Object.entries(lintData.counts ?? {}).map(([k, v]) => html`
                    <span key=${k} className=${`kn-badge ${v > 0 ? `kn-badge--${wikiLintCountTone(k)}` : 'kn-badge--ok'}`} title=${k}>
                      ${wikiLintCountLabel(k)}: ${v}
                    </span>
                  `)}
                </div>
                ${(lintData.duplicate_title_candidates ?? []).length > 0 && html`
                  <div className="kn-notice kn-notice--info">
                    중복 제목 후보 ${(lintData.duplicate_title_candidates ?? []).length}쌍 감지됨
                  </div>
                `}
                ${(lintData.findings ?? []).length === 0 && (lintData.duplicate_title_candidates ?? []).length === 0
                  ? html`<div className="kn-notice kn-notice--ok">Lint 경고가 없습니다 (0).</div>`
                  : (lintData.findings ?? []).map((f, idx) => html`
                      <button
                        key=${`${f.kind}-${f.subject}-${idx}`}
                        type="button"
                        className="kn-row-btn kn-card-row"
                        data-opens-detail=${(f.page ?? f.subject) ? true : undefined}
                        onClick=${() => {
                          const target = f.page ?? f.subject
                          if (target) selectWikiTab(target)
                        }}
                      >
                        <div className="kn-row-top">
                          <span className=${`kn-badge kn-badge--${wikiLintKindTone(f.kind)}`} title=${f.kind}>${wikiLintKindLabel(f.kind)}</span>
                          <span className="mono kn-sub-id">${f.page ?? f.subject}</span>
                        </div>
                        <div className="kn-body-sm">
                          ${f.reason ?? f.target ?? f.subject} ${f.line ? `(L${f.line})` : ''}
                        </div>
                      </button>
                    `)}
              `}
        </div>
      `}

      ${leftView === 'log' && html`
        <div className="kn-detail-pad kn-scroll-pad">
          <div className="kn-section-head">
            <h3 className="kn-section-title">Wiki Revision Log</h3>
            <${RefreshButton} targetLabel="Wiki 로그" onRefresh=${() => loadLog('manual')} />
          </div>
          ${(logObs.kind === 'failed' || logObs.kind === 'absent' || logObs.kind === 'unreported')
            ? html`<div className="kn-notice kn-notice--err" role="alert">Wiki 로그 조회 실패: ${logObs.kind === 'failed' ? logObs.error.message : logObs.reason ?? '응답을 확인할 수 없습니다.'}</div>`
            : !logData
            ? html`<span className="dtable-absent">로그 불러오는 중…</span>`
            : (logData.entries ?? []).length === 0
              ? html`<span className="dtable-absent">기록된 Wiki 로그가 없습니다.</span>`
              : (logData.entries ?? []).map((entry) => html`
                  <button
                    key=${entry.idx}
                    type="button"
                    className="kn-row-btn kn-card-row"
                    data-opens-detail
                    onClick=${() => selectWikiTab(entry.page)}
                  >
                    <div className="kn-row-top">
                      <span className="mono">${entry.page}</span>
                      <span className="kn-badge kn-badge--info">${entry.action} · r${entry.revision}</span>
                    </div>
                    <div className="kn-row-meta">
                      ${entry.author && html`<${KeeperBadge} id=${entry.author} size="sm" />`}
                      <span>${formatRelativeTime(entry.written_at_unix)}</span>
                      ${entry.note && html`<span>${entry.note}</span>`}
                    </div>
                  </button>
                `)}
        </div>
      `}
    </div>
  `

  const pageLintSummary = summarizeWikiPageLint(pageDetail?.lint_findings ?? [])
  // Body links the server resolved to an existing page point at that page's
  // route: the server's `raw` is the target as written, which is also the
  // rendered href because page names are [a-z0-9-] plus `.md`. The title shows
  // the target page's summary on hover.
  const bodyPageLinks = useMemo(() => {
    const listed = wikiIndex?.pages ?? []
    const summaries = new Map(listed.map((page) => [page.slug, page.summary]))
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
  }, [pageDetail, wikiIndex])
  // Picking a page from the list does not change the route, so the history
  // entry being left may name no page or another page. A plain click first
  // makes that entry name the page on screen, then pushes the linked page, so
  // Back returns to the page the link was followed from.
  const openBodyPageLink = (event: ReactMouseEvent) => {
    if (event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return
    const anchor = event.target instanceof Element ? event.target.closest('a[href]') : null
    const slug = anchor ? bodyPageLinks.slugByHref.get(anchor.getAttribute('href') ?? '') : undefined
    if (!slug) return
    event.preventDefault()
    if (selectedSlug) navigate(entityPath(ROUTE.knowledgeWiki, selectedSlug), { replace: true })
    navigate(entityPath(ROUTE.knowledgeWiki, slug))
    setSelectedSlug(slug)
  }
  // A selected page with nothing read of it and no error is one being read:
  // from the first render, before the effect that reads it has run.
  const pageLoading = selectedSlug !== null && !creatingNew && pageDetail === null && pageError === null
  // The page a link names, once an index was read without it.
  const linkedPageAbsent = wikiIndex !== null && selectedSlug !== null && selectedSlug === (props.entityId ?? null)
    && !wikiIndex.pages.some((p) => p.slug === selectedSlug)

  const detailPane = editing && !editLocked
    ? html`
        <div className="kn-detail-pad">
          <div className="kn-section-head">
            <div>
              <h2 className="kn-heading-tight">
                ${creatingNew ? '새 Wiki 페이지 작성' : `편집: ${editSlug}`}
              </h2>
              ${!creatingNew && expectedSha && html`
                <div className="mono kn-sub-id">
                  CAS Lock: rev ${expectedRev ?? '없음'} · sha256 ${expectedSha.slice(0, 12)}…
                </div>
              `}
            </div>
            <div className="kn-actions">
              <button
                type="button"
                className="btn-primary"
                disabled=${saving || mediaComposer.uploading}
                onClick=${() => void submitSave()}
              >
                ${saving ? '저장 중…' : mediaComposer.uploading ? '업로드 완료 대기…' : 'CAS 저장 (PUT)'}
              </button>
              <button
                type="button"
                className="btn-ghost"
                data-opens-master=${creatingNew ? true : undefined}
                onClick=${cancelActiveEdit}
              >
                취소
              </button>
            </div>
          </div>

          ${saveFeedback && html`
            <div className="kn-notice kn-notice--err" role="alert">${saveFeedback.message}</div>
          `}

          ${casConflict && html`
            <section className="kn-section kn-conflict-box" role="alert" aria-label="409 CAS 충돌 복구">
              <div className="kn-section-head">
                <strong className="kn-conflict-title">409 conflict_cas — 동시 편집 충돌 감지</strong>
                <span className="mono kn-sub-id">
                  서버 최신 rev ${casConflict.serverPage.frontmatter.revision} · ${casConflict.serverPage.sha256.slice(0, 10)}…
                </span>
              </div>
              <div className="kn-body-sm">${casConflict.message}</div>
              <div className="kn-sub-id">
                Diff (- 서버 최신본 / + 내 로컬 초안):
              </div>
              <pre className="kn-diff-box">${conflictDiff.map((chunk, idx) => html`
                <span
                  key=${idx}
                  className=${chunk.kind === 'added' ? 'kn-diff-added' : chunk.kind === 'removed' ? 'kn-diff-removed' : 'kn-diff-equal'}
                >${chunk.kind === 'added' ? '+ ' : chunk.kind === 'removed' ? '- ' : '  '}${chunk.text}</span>
              `)}</pre>
              <div className="kn-actions">
                <button
                  type="button"
                  className="btn-ghost"
                  onClick=${() => {
                    startEdit(casConflict.serverPage)
                    pushShellToast('서버 최신 리비전으로 에디터를 다시 불러왔습니다.', 'info')
                  }}
                >
                  서버 최신본으로 다시 불러오기 (Reload)
                </button>
                <button
                  type="button"
                  className="kn-btn-warn"
                  disabled=${saving || mediaComposer.uploading}
                  onClick=${() => {
                    updateActiveDraft({
                      expectedSha: casConflict.serverPage.sha256,
                      expectedRev: casConflict.serverPage.frontmatter.revision,
                    })
                    void submitSave({
                      sha256: casConflict.serverPage.sha256,
                      revision: casConflict.serverPage.frontmatter.revision,
                    })
                  }}
                >
                  최신 리비전 기준으로 내 수정본 저장 (Rebase & Retry)
                </button>
              </div>
            </section>
          `}

          <div className="kn-grid-auto">
            <div className="kn-field">
              <label htmlFor="wiki-slug" className="kn-field-label">Slug</label>
              <input
                id="wiki-slug"
                className="kn-input mono"
                disabled=${!creatingNew}
                value=${editSlug}
                onInput=${(e: SyntheticEvent) => updateActiveDraft({ slug: (e.target as HTMLInputElement).value })}
                placeholder="예: architecture-notes"
              />
            </div>
            <div className="kn-field">
              <label htmlFor="wiki-title" className="kn-field-label">제목</label>
              <input
                id="wiki-title"
                className="kn-input"
                value=${editTitle}
                onInput=${(e: SyntheticEvent) => updateActiveDraft({ title: (e.target as HTMLInputElement).value })}
              />
            </div>
            <div className="kn-field">
              <label htmlFor="wiki-source" className="kn-field-label">출처 (source)</label>
              <select
                id="wiki-source"
                className="kn-select"
                value=${editSource}
                onChange=${(e: SyntheticEvent) => updateActiveDraft({ source: (e.target as HTMLSelectElement).value as WikiSource })}
              >
                ${WIKI_SOURCES.map((s) => html`<option key=${s} value=${s}>${s}</option>`)}
              </select>
            </div>
          </div>

          <input
            type="text"
            className="kn-input"
            placeholder="요약 (summary)"
            value=${editSummary}
            onInput=${(e: SyntheticEvent) => updateActiveDraft({ summary: (e.target as HTMLInputElement).value })}
            aria-label="페이지 요약"
          />
          <div className="kn-grid-2">
            <input
              type="text"
              className="kn-input"
              placeholder="태그 (쉼표 구분)"
              value=${editTags}
              onInput=${(e: SyntheticEvent) => updateActiveDraft({ tags: (e.target as HTMLInputElement).value })}
              aria-label="태그"
            />
            <input
              type="text"
              className="kn-input"
              placeholder="변경 메모 (commit note)"
              value=${editNote}
              onInput=${(e: SyntheticEvent) => updateActiveDraft({ note: (e.target as HTMLInputElement).value })}
              aria-label="변경 메모"
            />
          </div>

          <div className="kn-editor-toolbar" data-testid="wiki-editor-toolbar">
            <div className="kn-chips" ...${editorTabs.list} aria-label="편집기 보기 모드">
              <button
                type="button"
                ...${editorTabs.tab('write')}
                className="kn-chip"
                data-testid="wiki-editor-mode-write"
                onClick=${() => setEditorViewMode('write')}
              >
                편집
              </button>
              <button
                type="button"
                ...${editorTabs.tab('split')}
                className="kn-chip"
                data-testid="wiki-editor-mode-split"
                onClick=${() => {
                  setPreviewBody(editBody)
                  setEditorViewMode('split')
                }}
              >
                분할
              </button>
              <button
                type="button"
                ...${editorTabs.tab('preview')}
                className="kn-chip"
                data-testid="wiki-editor-mode-preview"
                onClick=${() => {
                  setPreviewBody(editBody)
                  setEditorViewMode('preview')
                }}
              >
                미리보기
              </button>
            </div>
            <div className="kn-editor-toolbar-group">
              ${canUploadAttachments && html`
                <input
                  ref=${mediaComposer.fileInputRef}
                  type="file"
                  accept=${WORKSPACE_MEDIA_ACCEPT}
                  multiple
                  className="kn-editor-file-input"
                  tabIndex=${-1}
                  aria-hidden="true"
                  data-testid="wiki-editor-file-input"
                  onChange=${mediaComposer.handleFileInputChange}
                />
                <button
                  type="button"
                  className="btn-ghost kn-btn-compact"
                  data-testid="wiki-editor-upload-btn"
                  disabled=${saving || mediaComposer.uploading}
                  onClick=${mediaComposer.openFilePicker}
                >
                  ${mediaComposer.uploading ? '업로드 중…' : '이미지 첨부'}
                </button>
              `}
              <${WikiEmbedPicker}
                wikiPages=${embedPagesOf(resourceCache.observe<WikiIndexData>(WIKI_INDEX_KEY).value)}
                onLoadWikiPages=${loadPickerPages}
                currentSlug=${creatingNew ? null : editSlug}
                disabled=${saving}
                onInsertEmbed=${mediaComposer.insertSnippet}
              />
            </div>
          </div>

          <${EditorFormatBar}
            disabled=${saving}
            onInsertSnippet=${mediaComposer.insertSnippet}
            onToggleSlashMenu=${() => {
              slashTriggerRef.current = null
              setSlashQuery('')
              setSlashActiveIdx(0)
              setSlashMenuOpen((prev) => !prev)
            }}
          />

          ${canUploadAttachments && html`
            <${UploadQueuePanel}
              items=${mediaComposer.uploadQueue}
              uploading=${mediaComposer.uploading}
              onCancel=${mediaComposer.cancelUpload}
              onRetryFailed=${() => void mediaComposer.retryFailedUploads()}
              onClear=${mediaComposer.clearUploadQueue}
            />
          `}

          ${canUploadAttachments && mediaComposer.uploadProgress && html`
            <div className="kn-notice kn-notice--info kn-section-head" role="status" aria-live="polite" data-testid="wiki-editor-upload-status">
              <span>이미지 업로드 중… (${mediaComposer.uploadProgress.current}/${mediaComposer.uploadProgress.total})</span>
              <button
                type="button"
                className="btn-ghost kn-btn-compact"
                onClick=${mediaComposer.cancelUpload}
              >
                업로드 취소
              </button>
            </div>
          `}

          ${canUploadAttachments && mediaComposer.uploadError && html`
            <div className="kn-notice kn-notice--err" role="alert" data-testid="wiki-editor-upload-error">
              ${mediaComposer.uploadError}
            </div>
          `}

          ${!dropUploadAvailable && blockedDropNotice && html`
            <div className="kn-notice kn-notice--info" role="status" aria-live="polite" data-testid="wiki-editor-upload-blocked-notice">
              ${blockedDropNotice}
            </div>
          `}

          <div
            className=${editorViewMode === 'split' ? 'kn-editor-workspace kn-editor-workspace--split' : 'kn-editor-workspace'}
            ...${editorTabs.panel}
            data-testid="wiki-editor-workspace"
            data-view-mode=${editorViewMode}
            onDragOver=${!dropUploadAvailable ? handleBlockedDragOver : undefined}
            onDrop=${!dropUploadAvailable ? handleBlockedDrop : undefined}
          >
            ${editorViewMode !== 'preview' && html`
              <div
                className="kn-editor-dropzone"
                data-testid="wiki-editor-dropzone"
                data-drag-active=${canUploadAttachments && mediaComposer.dragActive ? 'true' : 'false'}
                onDragEnter=${canUploadAttachments ? mediaComposer.handleDragEnter : undefined}
                onDragOver=${canUploadAttachments ? mediaComposer.handleDragOver : undefined}
                onDragLeave=${canUploadAttachments ? mediaComposer.handleDragLeave : undefined}
                onDrop=${canUploadAttachments ? mediaComposer.handleDrop : undefined}
              >
                <textarea
                  ref=${mediaComposer.textareaRef}
                  className="kn-textarea kn-textarea--editor"
                  value=${editBody}
                  onInput=${(e: SyntheticEvent) => {
                    const target = e.target as HTMLTextAreaElement
                    mediaComposer.syncSelection()
                    updateActiveDraft({ body: target.value })
                    const pos = target.selectionStart ?? target.value.length
                    const before = target.value.slice(0, pos)
                    const slashMatch = /(?:^|\s)(\/[a-z0-9-]*)$/i.exec(before)
                    if (slashMatch) {
                      const token = slashMatch[1]!
                      slashTriggerRef.current = { start: pos - token.length, end: pos }
                      setSlashMenuOpen(true)
                      setSlashQuery(token.slice(1))
                      setSlashActiveIdx(0)
                    } else if (slashMenuOpen) {
                      slashTriggerRef.current = null
                      setSlashMenuOpen(false)
                      setSlashQuery('')
                    }
                  }}
                  onPaste=${canUploadAttachments ? mediaComposer.handlePaste : undefined}
                  onSelect=${mediaComposer.syncSelection}
                  onKeyUp=${mediaComposer.syncSelection}
                  onClick=${mediaComposer.syncSelection}
                  onKeyDown=${(e: ReactKeyboardEvent) => {
                    if (isImeComposing(e)) return
                    if (slashMenuOpen) {
                      const matches = filterSlashCommands(slashQuery)
                      if (e.key === 'Escape') {
                        e.preventDefault()
                        slashTriggerRef.current = null
                        setSlashMenuOpen(false)
                        setSlashQuery('')
                        return
                      }
                      if (e.key === 'ArrowDown' && matches.length > 0) {
                        e.preventDefault()
                        setSlashActiveIdx((prev) => (prev + 1) % matches.length)
                        return
                      }
                      if (e.key === 'ArrowUp' && matches.length > 0) {
                        e.preventDefault()
                        setSlashActiveIdx((prev) => (prev - 1 + matches.length) % matches.length)
                        return
                      }
                      if (e.key === 'Enter' && matches[slashActiveIdx]) {
                        e.preventDefault()
                        applySlashCommand(matches[slashActiveIdx]!)
                        return
                      }
                    }
                    if ((e.metaKey || e.ctrlKey) && e.key === 'Enter' && !saving) {
                      e.preventDefault()
                      void submitSave()
                    }
                  }}
                  aria-label="Markdown 본문 편집기"
                />
                ${slashMenuOpen && html`
                  <${SlashCommandMenu}
                    query=${slashQuery}
                    activeIndex=${slashActiveIdx}
                    onSelect=${applySlashCommand}
                    onClose=${() => {
                      slashTriggerRef.current = null
                      setSlashMenuOpen(false)
                      setSlashQuery('')
                    }}
                  />
                `}
                ${mediaComposer.dragActive && html`
                  <div className="kn-editor-drop-overlay" data-testid="wiki-editor-drop-overlay">
                    이미지를 놓아 업로드 (PNG, JPEG, GIF, WebP)
                  </div>
                `}
              </div>
            `}
            ${editorViewMode !== 'write' && html`
              <article
                className="kn-md-panel kn-editor-preview-pane"
                data-testid="wiki-editor-live-preview"
                aria-label="Markdown 실시간 미리보기"
              >
                <div className="kn-editor-preview-head">
                  <span>실시간 미리보기</span>
                  <span className="mono">${editBody.length}자</span>
                </div>
                ${previewBody.trim()
                  ? html`<${MarkdownContent} text=${previewBody} document />`
                  : html`<span className="dtable-absent">미리볼 본문을 입력하세요.</span>`}
              </article>
            `}
          </div>

          <div className="kn-editor-hint">
            이미지를 붙여넣거나 드래그해 업로드할 수 있습니다 (PNG, JPEG, GIF, WebP). ⌘/Ctrl+S 또는 ⌘/Ctrl+Enter로 저장합니다.
          </div>
        </div>
      `
    : pageDetail
      ? html`
          <div className="kn-detail-pad">
            ${saveFeedback && html`<div className="kn-notice kn-notice--err" role="alert">${saveFeedback.message}</div>`}
            ${pageError && html`<div className="kn-notice kn-notice--err" role="alert">${pageError}</div>`}
            <div className="kn-section-head">
              <div className="kn-min-w-0">
                <div className="kn-row-meta">
                  <span className="mono">${pageDetail.slug}</span>
                  ${pageDetail.frontmatter.source !== null && html`<span className="kn-badge">${pageDetail.frontmatter.source}</span>`}
                  <span className="mono tnum">rev ${pageDetail.frontmatter.revision}</span>
                  <span className="mono">sha256:${pageDetail.sha256.slice(0, 12)}</span>
                </div>
                <h2 className="kn-heading">${pageDetail.frontmatter.title}</h2>
                ${pageDetail.frontmatter.summary && html`
                  <${MarkdownContent} class="kn-subcopy" text=${pageDetail.frontmatter.summary} />
                `}
              </div>
              <div className="kn-actions">
                ${!editLocked && html`
                  <button type="button" className="btn-primary" onClick=${() => startEdit(pageDetail)}>
                    CAS 편집
                  </button>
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
                >
                  메타데이터
                </button>
              </div>
            </div>

            <div className="kn-row-meta">
              ${pageDetail.frontmatter.author !== null && html`<${KeeperBadge} id=${pageDetail.frontmatter.author} size="sm" />`}
              ${pageDetail.frontmatter.updated !== null && html`<span>수정: ${formatRelativeTime(pageDetail.frontmatter.updated)}</span>`}
              ${(pageDetail.frontmatter.tags ?? []).map((tag) => html`<span key=${tag} className="kn-badge">#${tag}</span>`)}
            </div>

            ${pageLintSummary.warningCount > 0 && html`
              <div className="kn-notice kn-notice--warn">
                이 페이지에 Lint 경고 ${pageLintSummary.warningCount}건이 있습니다:${' '}
                ${pageLintSummary.warningLabels.join(', ')}
              </div>
            `}
            ${pageLintSummary.unfollowedLinkCount > 0 && html`
              <div className="kn-notice kn-notice--info">
                Lint가 따라가지 않는 링크 ${pageLintSummary.unfollowedLinkCount}건은 전체 Lint에서 확인할 수 있습니다.
              </div>
            `}

            <${WikiBodyWithToc} source=${pageDetail.body_markdown}>
              <article className="kn-md-panel" onClick=${openBodyPageLink}>
                <${MarkdownContent} text=${pageDetail.body_markdown} document linkRewrites=${bodyPageLinks.rewrites} />
              </article>
            </${WikiBodyWithToc}>

            ${pageDetail.backlinks !== null && pageDetail.outgoing_links !== null && html`
              <details className="ap-disclosure" data-testid="wiki-links-disclosure">
                <summary className="ap-disclosure-trigger">
                  <span>연결 문서: Backlinks ${(pageDetail.backlinks ?? []).length} · Outgoing ${(pageDetail.outgoing_links ?? []).length}</span>
                  <span aria-hidden="true">▸</span>
                </summary>
                <div className="ap-disclosure-body">
                  <div className="kn-grid-links">
                    <section className="kn-section">
                      <h3 className="kn-section-title">Backlinks (${(pageDetail.backlinks ?? []).length})</h3>
                      ${(pageDetail.backlinks ?? []).length === 0
                        ? html`<span className="dtable-absent">없음</span>`
                        : html`
                            <div className="kn-chips">
                              ${(pageDetail.backlinks ?? []).map((slug) => html`
                                <button key=${slug} type="button" className="kn-chip mono" onClick=${() => selectWikiTab(slug)}>
                                  ${slug}
                                </button>
                              `)}
                            </div>
                          `}
                    </section>
                    <section className="kn-section">
                      <h3 className="kn-section-title">Outgoing Links (${(pageDetail.outgoing_links ?? []).length})</h3>
                      ${(pageDetail.outgoing_links ?? []).length === 0
                        ? html`<span className="dtable-absent">없음</span>`
                        : html`
                            <div className="kn-chips">
                              ${(pageDetail.outgoing_links ?? []).map((link, idx) => html`
                                <button
                                  key=${`${link.target}-${idx}`}
                                  type="button"
                                  className="kn-chip"
                                  onClick=${() => {
                                    if (link.kind === 'page' && link.exists) selectWikiTab(link.target)
                                  }}
                                >
                                  ${link.text || link.target}
                                  ${link.exists === false && html`<span className="kn-badge kn-badge--err">broken</span>`}
                                </button>
                              `)}
                            </div>
                          `}
                    </section>
                  </div>
                </div>
              </details>
            `}
          </div>
        `
      : pageLoading
        ? html`<div className="kn-detail-pad"><span className="dtable-absent">Wiki 페이지 불러오는 중…</span></div>`
        : pageError
          ? html`
              <div className="kn-detail-pad">
                ${linkedPageAbsent && html`<${LinkedItemAbsent} kind="Wiki 페이지" id=${selectedSlug} class="kn-notice kn-notice--warn" />`}
                <div className="kn-notice kn-notice--err" role="alert">${pageError}</div>
              </div>
            `
          : null

  const detailWithTabs = detailPane
    ? html`
        <div className="kn-detail-with-tabs">
          <${DocumentTabs}
            tabs=${wikiTabItems}
            activeId=${creatingNew ? NEW_WIKI_TAB_ID : selectedSlug}
            ariaLabel="열린 Wiki 문서 탭"
            onSelect=${selectWikiTab}
            onClose=${closeWikiTab}
            onReorder=${(fromIdx: number, toIdx: number) => {
              if (fromIdx < openSlugs.length && toIdx < openSlugs.length) {
                setOpenSlugs((prev) => reorderDocumentTabs(prev, fromIdx, toIdx))
              }
            }}
          />
          ${detailPane}
        </div>
      `
    : null

  return html`
    <${MasterDetail}
      splitId="knowledge-wiki"
      master=${masterPane}
      detail=${detailWithTabs}
      hasSelection=${editing || pageDetail !== null || pageLoading || pageError !== null}
      selectionKey=${creatingNew ? NEW_WIKI_TAB_ID : selectedSlug}
      linkedKey=${props.entityId ?? null}
      masterLabel="Wiki 인덱스"
      detailLabel="Wiki 본문"
      emptyDetail=${html`<div className="kn-detail-pad"><span className="dtable-absent">${editLocked ? 'Wiki 페이지를 선택하세요.' : 'Wiki 페이지를 선택하거나 "+ 새 페이지"를 눌러 문서를 작성하세요.'}</span></div>`}
    />
  `
}
