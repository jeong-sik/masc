/**
 * Knowledge Workspace (`3 Knowledge`) — Shared Props, Wire Types, Decoders & Helpers.
 *
 * Covers:
 * - Artifacts: Sandboxed HTML (`sandbox=""`), Markdown, and supported document previews.
 * - World Memory & Librarian: Reads `world_memory.db` answers (`#36`) and all 5 Librarian Recovery Acts.
 */

import type { ArtifactFormat } from '../../api/artifact-format'
import type { MemoryRecoveryAct } from '../../lib/memory-recovery'
import type { WriterAlarm, WriterBacklog, WriterLevel } from './memory-writer-alerts'

export type { WorkspaceViewProps } from '../types'

export type KnowledgeSubroute = 'board' | 'wiki' | 'artifacts' | 'memory' | 'constitution' | 'skills'

export function normalizeKnowledgeSubroute(raw: string): KnowledgeSubroute {
  const s = raw.trim().toLowerCase()
  if (s === 'wiki' || s === 'artifacts' || s === 'memory' || s === 'constitution' || s === 'skills' || s === 'board') return s
  return 'board'
}

// ── Safe Guards & Formatters ──────────────────────────────────────────────

export function formatBytes(bytes: number | null | undefined): string {
  if (bytes === null || bytes === undefined || !Number.isFinite(bytes)) return '없음'
  if (bytes < 1024) return `${Math.trunc(bytes)} B`
  if (bytes < 1024 * 1024) return `${(bytes / 1024).toFixed(1)} KB`
  return `${(bytes / (1024 * 1024)).toFixed(2)} MB`
}

// ── 1. Lean Artifacts Types (HTML & Markdown ONLY — Zero Office/HWP/PDF) ──

export interface PublishedArtifactItem {
  readonly id: string
  readonly revision: number
  readonly title: string
  readonly summary: string
  readonly format: ArtifactFormat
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

// ── 2. World Memory & Librarian Recovery Types (`#36`) ────────────────────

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
  readonly updatedSeq?: number | null
}

export type MemoryWriterState = 'booting' | 'retired' | 'idle' | 'asking' | 'resting' | 'refused_at_bottom' | 'stopped'

export interface LibrarianWriterRow {
  readonly keeper: string
  readonly state: MemoryWriterState
  readonly level: WriterLevel
  readonly alarms: readonly WriterAlarm[]
  readonly backlog: WriterBacklog
  /** A declaration says nothing about whether a slot is free now. */
  readonly hasLane: boolean | null
  readonly stopReason: string | null
  /** What the server would do now if asked. */
  readonly availableActs: readonly MemoryRecoveryAct[]
  readonly snapshotSha: string | null
  readonly snapshotBytes: number | null
  readonly snapshotFault: string | null
}

export interface LibrarianWriters {
  readonly errorCount: number
  readonly warnCount: number
  readonly keepers: readonly LibrarianWriterRow[]
}

export { buildMemoryRecoveryPayload } from '../../lib/memory-recovery'
export type { MemoryRecoveryAct }
