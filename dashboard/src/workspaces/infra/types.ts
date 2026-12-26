import type { RepoStatus } from './repos-model'

export type { WorkspaceInspectPayload, WorkspaceViewProps } from '../types'

export type InfraSubroute = 'sandboxes' | 'disk' | 'logs'

export function normalizeInfraSubroute(raw: string): InfraSubroute {
  const cleaned = raw.trim().toLowerCase()
  if (cleaned === 'disk' || cleaned === 'logs') return cleaned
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

/** What a write did to the file, as `Keeper_tool_call_file_change` writes it. */
export type FileChange =
  | { readonly kind: 'edit'; readonly before: string; readonly after: string }
  | { readonly kind: 'write'; readonly content: string }
  | { readonly kind: 'insert'; readonly line: number; readonly text: string }
  | { readonly kind: 'from_host' }
  | { readonly kind: 'materialize'; readonly sha256: string }

export interface RepoActivityChange {
  readonly at: number
  readonly keeper: string
  readonly turn: number | null
  readonly task_id: string | null
  readonly path: string
  readonly change: FileChange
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
  readonly level: TimelineLevel
  readonly source: string
  readonly module: string
  readonly keeper: string | null
  /** The Keeper turn the line was written in; null outside a turn. */
  readonly turnId: number | null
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
