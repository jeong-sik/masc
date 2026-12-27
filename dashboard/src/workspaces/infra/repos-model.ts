/**
 * Infra > Repos: the sentences the tab shows.
 *
 * Everything here is pure. A word of the server this build has no wording for
 * is shown as itself, never as a healthy state.
 */

import type { RepositoryStatus } from '../../__generated__/ReposList_repositories.graphql'

export type Tone = 'ok' | 'warn' | 'bad' | 'info' | 'neutral'

/** A short wording and how loudly it is drawn. */
export interface Fact {
  readonly text: string
  readonly tone: Tone
}

/** A wording with its place in a sorted column: what an operator has to act on
 *  comes first. */
export interface RankedFact extends Fact {
  readonly rank: number
}

/** A word this build has no wording for. It sorts right after what is broken. */
export function unnamedWord(word: '%future added value'): RankedFact {
  return { text: word, tone: 'warn', rank: 1 }
}

// ── Repository status ───────────────────────────────────────────────────

export function repoStatusFact(status: RepositoryStatus): RankedFact {
  switch (status) {
    case 'ERROR': return { text: '오류', tone: 'bad', rank: 0 }
    case 'CLONING': return { text: '가져오는 중', tone: 'info', rank: 2 }
    case 'PAUSED': return { text: '일시정지', tone: 'neutral', rank: 3 }
    case 'ACTIVE': return { text: '정상', tone: 'neutral', rank: 4 }
    default: return unnamedWord(status)
  }
}

/** What a repository row says about its sync. */
export interface RepoSyncClock {
  readonly status: RepositoryStatus
  readonly autoSync: boolean
  /** Unix seconds of the last status write: sync start while `CLONING`, sync
   *  end otherwise. Null for a row the server could not read. */
  readonly updatedAt: number | null | undefined
}

/** What the status cell of a repository row draws: the status word, and the
 *  chip that says automatic sync is off. Rows with the same key draw the same
 *  cell. */
export function repoStatusKey(clock: RepoSyncClock): string {
  const { tone, text } = repoStatusFact(clock.status)
  return JSON.stringify([tone, text, clock.autoSync])
}

/** "5분", "2시간", "7일": a bare magnitude for "N 전". */
export function formatSpan(seconds: number): string {
  const s = Math.max(0, Math.round(seconds))
  if (s < 60) return `${s}초`
  if (s < 3600) return `${Math.round(s / 60)}분`
  if (s < 86400) return `${Math.round(s / 3600)}시간`
  return `${Math.round(s / 86400)}일`
}

/** The time column of the repository table: what `updatedAt` means depends on
 *  the status it was written with. Every row reads "N 전 <what>". */
export function lastSyncFact(clock: RepoSyncClock, nowSec: number): Fact {
  if (clock.updatedAt == null) return { text: '기록 없음', tone: 'neutral' }
  const span = formatSpan(nowSec - clock.updatedAt)
  switch (clock.status) {
    case 'ACTIVE': return { text: `${span} 전`, tone: 'neutral' }
    case 'CLONING': return { text: `${span} 전 시작`, tone: 'neutral' }
    case 'ERROR': return { text: `${span} 전 실패`, tone: 'bad' }
    case 'PAUSED': return { text: `${span} 전 멈춤`, tone: 'neutral' }
    default: return { text: `${span} 전 기록`, tone: 'neutral' }
  }
}

// ── Shared by the tab's wordings ────────────────────────────────────────

const NUMBER_KO = new Intl.NumberFormat('ko-KR')

export function formatCount(value: number): string {
  return NUMBER_KO.format(value)
}

/** The parent directory with its trailing slash (null at the repository root)
 *  and the last path segment. git reports an untracked directory as `dir/`;
 *  that slash stays on the name. */
export function splitDir(path: string): { readonly dir: string | null; readonly name: string } {
  const cut = path.lastIndexOf('/', path.length - 2)
  return cut === -1 ? { dir: null, name: path } : { dir: path.slice(0, cut + 1), name: path.slice(cut + 1) }
}

// ── Keeper file writes (GET /api/v1/ide/repository-activity) ────────────

export interface FileWrites<W> {
  readonly path: string
  /** Newest first. */
  readonly writes: readonly W[]
  readonly lastAt: number
  /** Who wrote the file, most recent writer first. */
  readonly keepers: readonly string[]
  readonly failed: number
}

/** One line per file instead of one per write: a Keeper that rewrites a file
 *  thirty times in a turn is one row with a count. Files are ordered by their
 *  latest write, newest first. */
export function groupWritesByFile<W extends { readonly at: number; readonly keeper: string; readonly succeeded: boolean }>(
  writes: readonly W[],
  pathOf: (write: W) => string,
): readonly FileWrites<W>[] {
  const byPath = new Map<string, W[]>()
  for (const write of writes) {
    const path = pathOf(write)
    const group = byPath.get(path)
    if (group) group.push(write)
    else byPath.set(path, [write])
  }
  return [...byPath]
    .map(([path, group]) => {
      const ordered = [...group].sort((a, b) => b.at - a.at)
      return {
        path,
        writes: ordered,
        lastAt: ordered[0]!.at,
        keepers: [...new Set(ordered.map((write) => write.keeper))],
        failed: ordered.filter((write) => !write.succeeded).length,
      }
    })
    .sort((a, b) => b.lastAt - a.lastAt || (a.path < b.path ? -1 : a.path > b.path ? 1 : 0))
}

// ── Default selection ───────────────────────────────────────────────────

const NAME_ORDER = new Intl.Collator(undefined, { numeric: true, sensitivity: 'base' })

/** The row a name-sorted table shows first: digits compare as numbers and
 *  case is ignored, like the table's own ordering. */
export function firstByName<R extends { readonly name: string }>(rows: readonly R[]): R | null {
  let first: R | null = null
  for (const row of rows) {
    if (first === null || NAME_ORDER.compare(row.name, first.name) < 0) first = row
  }
  return first
}
