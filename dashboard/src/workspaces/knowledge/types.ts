/**
 * Knowledge Workspace (`3 Knowledge`) — Shared Props, Wire Types, Decoders & Helpers.
 *
 * Covers:
 * - Librarian Wiki: V2Envelope types + sanitized Markdown (`marked` + `dompurify`) + CAS 409 diff helper (`diff`).
 * - Artifacts: Sandboxed HTML (`sandbox=""`), Markdown, and supported document previews.
 * - World Memory & Librarian: Reads `world_memory.db` answers (`#36`) and all 5 Librarian Recovery Acts.
 */

export type { WorkspaceInspectPayload, WorkspaceViewProps } from '../types'

export type KnowledgeSubroute = 'board' | 'wiki' | 'artifacts' | 'memory' | 'skills'

export function normalizeKnowledgeSubroute(raw: string): KnowledgeSubroute {
  const s = raw.trim().toLowerCase()
  if (s === 'wiki' || s === 'artifacts' || s === 'memory' || s === 'skills' || s === 'board') return s
  return 'board'
}

// ── Safe Guards & Formatters ──────────────────────────────────────────────

export function formatBytes(bytes: number | null | undefined): string {
  if (bytes === null || bytes === undefined || !Number.isFinite(bytes)) return '없음'
  if (bytes < 1024) return `${Math.trunc(bytes)} B`
  if (bytes < 1024 * 1024) return `${(bytes / 1024).toFixed(1)} KB`
  return `${(bytes / (1024 * 1024)).toFixed(2)} MB`
}

// ── 1. Librarian Wiki Types (`#36`, V2Envelope) & CAS Conflict Diff ───────

export type WikiSource = 'direct_experience' | 'research' | 'experiment' | 'observation'

export const WIKI_SOURCES: readonly WikiSource[] = [
  'direct_experience',
  'research',
  'experiment',
  'observation',
] as const

/** Every link kind the server writes in `outgoing_links[].kind`
 * (`link_to_json` in lib/server/server_dashboard_http_wiki.ml). */
export const WIKI_LINK_KINDS = [
  'page',
  'own_file',
  'external',
  'invalid_name',
  'unsupported:anchor',
  'unsupported:scheme',
  'unsupported:path',
  'unsupported:not_markdown',
  'unsupported:wikilink',
] as const

export type WikiLinkKind = (typeof WIKI_LINK_KINDS)[number]

export interface WikiOutgoingLink {
  readonly text: string
  readonly kind: WikiLinkKind
  readonly target: string
  readonly raw: string
  readonly line: number
  readonly exists: boolean | null
}

export interface WikiLintFinding {
  readonly kind: string
  readonly subject: string
  readonly page?: string
  readonly line?: number
  readonly target?: string
  readonly form?: string
  readonly file?: string
  readonly reason?: string
}

/** One page. A shared source sends only `slug`, `sha256`, `body_markdown` and the
 * frontmatter `title`, `revision` and `tags`; the other fields are `null` there,
 * and the page is not editable. */
export interface WikiPageData {
  readonly page: string | null
  readonly slug: string
  readonly file: string | null
  readonly frontmatter: {
    readonly title: string
    readonly summary: string | null
    readonly source: WikiSource | null
    readonly author: string | null
    readonly created: string | null
    readonly updated: string | null
    readonly revision: number
    readonly tags: readonly string[]
  }
  readonly sha256: string
  readonly body_markdown: string
  readonly outgoing_links: readonly WikiOutgoingLink[] | null
  readonly backlinks: readonly string[] | null
  readonly lint_findings: readonly WikiLintFinding[] | null
}

export interface WikiPutRespData {
  readonly action: 'created' | 'updated'
  readonly slug: string
  readonly revision: number
  readonly sha256: string
  readonly warnings: readonly string[]
}

export interface LineDiffChunk {
  readonly kind: 'equal' | 'added' | 'removed'
  readonly text: string
}

// ── 2. Lean Artifacts Types (HTML & Markdown ONLY — Zero Office/HWP/PDF) ──

export interface PublishedArtifactItem {
  readonly id: string
  readonly revision: number
  readonly title: string
  readonly summary: string
  readonly format: 'markdown' | 'html'
  readonly author: string
  readonly createdAt: string
  readonly sha256: string
  readonly bytes: number | null
  readonly taskId: string | null
  readonly goalId: string | null
}

/** Only an absent public address permits a link through the current workspace. */
export type ArtifactReaderLink = 'workspace' | 'invalid' | { readonly href: string }

/** Sharing applies to the publication. A private revision cannot supply a link. */
export type ArtifactShareSnapshot =
  | { readonly shared: false; readonly version: number }
  | { readonly shared: true; readonly version: number; readonly reader: ArtifactReaderLink }

/** `'unknown'` when the server's answer did not carry a share state that could be read. */
export type ArtifactShareState = ArtifactShareSnapshot | 'unknown'

export interface ArtifactRevisionRef {
  readonly revision: number
  readonly sha256: string
}

export interface ArtifactDocumentData {
  readonly artifact: PublishedArtifactItem
  readonly content: string
  readonly revisions: readonly {
    readonly revision: number
    readonly title: string
    readonly createdAt: string
    readonly sha256: string
  }[]
  readonly share: ArtifactShareState
}

// ── 3. World Memory & Librarian Recovery Types (`#36`) ────────────────────

export interface WorldClaimRow {
  readonly claimId: string
  readonly claim: string
  readonly stage: string
  readonly supportingKeepers: readonly string[]
  readonly supportCount: number
  readonly category: string | null
  readonly scope: string | null
  readonly facets: readonly string[]
  readonly revision: number | null
}

export interface LibrarianWriterRow {
  readonly keeper: string
  readonly state: string
  readonly stopReason: string | null
  readonly availableActs: readonly string[]
  readonly snapshotSha: string | null
  readonly snapshotBytes: number | null
  readonly snapshotFault: string | null
}

export { buildMemoryRecoveryPayload } from '../../lib/memory-recovery'
