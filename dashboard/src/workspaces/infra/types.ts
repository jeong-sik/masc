import type { ComponentChildren } from 'preact'
import type { RepoStatus } from './repos-model'

export interface WorkspaceInspectPayload {
  title: string
  subtitle?: string
  kind: string
  data?: unknown
  render?: () => ComponentChildren
}

export interface WorkspaceViewProps {
  subroute: string
  entityId?: string
  entityTab?: string
  onNavigate: (path: string) => void
  onInspect: (payload: WorkspaceInspectPayload) => void
}

export type InfraSubroute = 'sandboxes' | 'repos' | 'logs'

export const INFRA_TABS: readonly { readonly id: InfraSubroute; readonly label: string }[] = [
  { id: 'sandboxes', label: 'Sandboxes' },
  { id: 'repos', label: 'Repos & 24h Changes' },
  { id: 'logs', label: 'Activity & Logs' },
]

export function normalizeInfraSubroute(raw: string): InfraSubroute {
  const cleaned = raw.trim().toLowerCase()
  if (cleaned === 'repos' || cleaned === 'logs') return cleaned
  return 'sandboxes'
}

export interface InfraRepository {
  readonly id: string
  readonly name: string
  /** Where the clone is on the server's disk, as the server resolved it;
   *  null when the server sent no path. */
  readonly local_path: string | null
  readonly status: RepoStatus
  /** Null when the server sent no value; never assumed on or off. */
  readonly auto_sync: boolean | null
  /** Seconds between automatic syncs; null when the server sent none. */
  readonly sync_interval: number | null
  /** Unix seconds of the last status write; null when the server sent none. */
  readonly updated_at: number | null
}

export interface RepoActivityChange {
  readonly at: number
  readonly keeper: string
  readonly turn: number | null
  readonly task_id: string | null
  readonly execution_id: string | null
  readonly line_evidence: unknown | null
  readonly location: unknown
  readonly change: unknown
  readonly succeeded: boolean
}

export interface RepoActivityData {
  readonly repo_id: string
  readonly window_hours: number
  readonly incomplete: number
  readonly unattributed: number
  readonly changes: readonly RepoActivityChange[]
}

export type TimelineKind = 'LOG' | 'EVT'
export type TimelineLevel = 'DEBUG' | 'INFO' | 'WARN' | 'ERROR'

export interface TimelineEntry {
  readonly id: string
  readonly kind: TimelineKind
  readonly seq: number | null
  readonly tsUnix: number
  readonly tsDisplay: string
  readonly level: TimelineLevel
  readonly source: string
  readonly module: string
  readonly keeper: string | null
  readonly message: string
  readonly details: Readonly<Record<string, unknown>>
}

/** A unix-seconds stamp as "MM-DD HH:MM:SS" on the viewer's own clock, as the
 *  rest of the dashboard shows times. */
export function formatUnixTs(unixSec: number | null | undefined): string {
  if (typeof unixSec !== 'number' || !Number.isFinite(unixSec) || unixSec <= 0) return '없음'
  const at = new Date(unixSec * 1000)
  const two = (part: number): string => String(part).padStart(2, '0')
  return `${two(at.getMonth() + 1)}-${two(at.getDate())} ${two(at.getHours())}:${two(at.getMinutes())}:${two(at.getSeconds())}`
}

export function extractChangePath(location: unknown): string {
  if (typeof location === 'string' && location.trim()) return location
  if (location && typeof location === 'object') {
    const rec = location as Record<string, unknown>
    for (const k of ['path', 'relative_path', 'file', 'file_path']) {
      if (typeof rec[k] === 'string' && rec[k]!.trim()) return rec[k]!
    }
  }
  return '(경로 미보고)'
}

export function extractChangeBeforeAfter(change: unknown): { before: string; after: string; unified?: string } {
  if (typeof change === 'string') return { before: '', after: change }
  if (change && typeof change === 'object') {
    const rec = change as Record<string, unknown>
    if (typeof rec.unified_diff === 'string') {
      return { before: '', after: '', unified: rec.unified_diff }
    }
    if (typeof rec.diff === 'string') {
      return { before: '', after: '', unified: rec.diff }
    }
    if (rec.kind === 'edit') {
      return {
        before: typeof rec.before === 'string' ? rec.before : '',
        after: typeof rec.after === 'string' ? rec.after : '',
      }
    }
    if (rec.kind === 'write') {
      return {
        before: '',
        after: typeof rec.content === 'string' ? rec.content : '',
      }
    }
    if (rec.kind === 'insert') {
      const text = typeof rec.text === 'string' ? rec.text : ''
      const line = typeof rec.line === 'number' && Number.isFinite(rec.line) ? Math.trunc(rec.line) : null
      const insertedLines = text.length > 0 ? text.split('\n') : ['']
      const startLine = line !== null && line > 0 ? line : 1
      const hunkBody = insertedLines.map((l) => `+${l}`).join('\n')
      return {
        before: '',
        after: text,
        unified: `@@ -${startLine},0 +${startLine},${insertedLines.length} @@\n${hunkBody}`,
      }
    }
    if (rec.kind === 'from_host') {
      return { before: '', after: '[received from host]' }
    }
    if (rec.kind === 'materialize') {
      const sha = typeof rec.sha256 === 'string' && rec.sha256.trim() ? rec.sha256.trim() : 'unknown'
      return {
        before: '',
        after: `[materialized content sha256=${sha}]`,
      }
    }
    const before = typeof rec.before === 'string'
      ? rec.before
      : typeof rec.old_text === 'string'
        ? rec.old_text
        : typeof rec.old_string === 'string'
          ? rec.old_string
          : ''
    const after = typeof rec.after === 'string'
      ? rec.after
      : typeof rec.new_text === 'string'
        ? rec.new_text
        : typeof rec.new_string === 'string'
          ? rec.new_string
          : typeof rec.content === 'string'
            ? rec.content
            : JSON.stringify(change, null, 2)
    return { before, after }
  }
  return { before: '', after: '' }
}
