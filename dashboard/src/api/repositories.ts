import { del, post } from './core'
import { isCount, isRecord } from '../lib/type-guards'

function repositoryResult(raw: unknown): raw is Record<string, unknown> {
  return isRecord(raw)
    && (!('ok' in raw) || raw.ok === true)
    && (!('success' in raw) || raw.success === true)
    && !('error' in raw || 'error_code' in raw || 'error_message' in raw)
}

function nonBlank(value: unknown): value is string {
  return typeof value === 'string' && value.trim() !== ''
}

export interface RepositoryRegistration {
  readonly name: string
  readonly url: string
  readonly default_branch?: string
  readonly auto_sync: boolean
}

export interface RegisteredRepository {
  readonly id: string
  readonly name: string
}

function registered(raw: unknown): raw is RegisteredRepository & Record<string, unknown> {
  return repositoryResult(raw) && nonBlank(raw.id) && raw.id === raw.id.trim()
    && nonBlank(raw.name) && nonBlank(raw.url) && raw.status === 'active'
    && nonBlank(raw.default_branch) && nonBlank(raw.resolved_local_path)
    && typeof raw.auto_sync === 'boolean' && isCount(raw.sync_interval)
}

/** Registration returns the persisted declaration. Its id belongs to
 *  the server, and names alone cannot distinguish two declarations. */
export function decodeRepositoryRegistration(raw: unknown, sent: RepositoryRegistration): RegisteredRepository {
  if (!registered(raw) || raw.name !== sent.name || raw.url !== sent.url
    || raw.auto_sync !== sent.auto_sync
    || (sent.default_branch !== undefined && raw.default_branch !== sent.default_branch)) {
    throw new Error('Malformed repository registration response')
  }
  return { id: raw.id, name: raw.name }
}

export type RepositoryAdvanceOutcome =
  | { state: 'advanced'; behind: number }
  | { state: 'already_current' }
  | { state: 'skipped_dirty'; staged: number; unstaged: number; conflicted: number }
  | { state: 'skipped_not_on_default_branch'; current_branch: string }
  | { state: 'fast_forward_refused'; behind: number; reason: string }
  | { state: 'advance_inspect_failed'; reason: string }

/** Reads a sync response. Fetch success and worktree advancement are
 *  independent server outcomes; a response this build cannot read throws. */
export function decodeRepositoryAdvance(raw: unknown, id: string): RepositoryAdvanceOutcome {
  if (!repositoryResult(raw) || raw.id !== id || raw.status !== 'active' || !isRecord(raw.advance)) {
    throw new Error('Malformed repository sync response')
  }
  const advance = raw.advance
  switch (advance.state) {
    case 'advanced':
      if (isCount(advance.behind)) return { state: advance.state, behind: advance.behind }
      break
    case 'already_current': return { state: advance.state }
    case 'skipped_dirty':
      if (isCount(advance.staged) && isCount(advance.unstaged) && isCount(advance.conflicted)) {
        return { state: advance.state, staged: advance.staged, unstaged: advance.unstaged, conflicted: advance.conflicted }
      }
      break
    case 'skipped_not_on_default_branch':
      if (typeof advance.current_branch === 'string') return { state: advance.state, current_branch: advance.current_branch }
      break
    case 'fast_forward_refused':
      if (isCount(advance.behind) && typeof advance.reason === 'string') {
        return { state: advance.state, behind: advance.behind, reason: advance.reason }
      }
      break
    case 'advance_inspect_failed':
      if (typeof advance.reason === 'string') return { state: advance.state, reason: advance.reason }
      break
  }
  throw new Error('Malformed repository advance outcome')
}

export function repositoryAdvanceSummary(outcome: RepositoryAdvanceOutcome): { message: string; tone: 'success' | 'warning' } {
  switch (outcome.state) {
    case 'advanced': return { message: `원격의 새 커밋 ${outcome.behind}개를 작업 트리에 반영했습니다.`, tone: 'success' }
    case 'already_current': return { message: '작업 트리가 이미 원격과 같습니다.', tone: 'success' }
    case 'skipped_dirty': {
      const parts: string[] = []
      if (outcome.conflicted > 0) parts.push(`충돌 ${outcome.conflicted}`)
      if (outcome.unstaged > 0) parts.push(`수정 ${outcome.unstaged}`)
      if (outcome.staged > 0) parts.push(`staged ${outcome.staged}`)
      const what = parts.length > 0 ? `커밋 안 된 변경(${parts.join(' · ')})` : '커밋 안 된 변경'
      return { message: `원격은 가져왔습니다. ${what}이 있어 작업 트리는 그대로 두었습니다.`, tone: 'warning' }
    }
    case 'skipped_not_on_default_branch':
      return { message: `원격은 가져왔습니다. 작업 트리가 기본 브랜치가 아닌 ${outcome.current_branch}에 있어 그대로 두었습니다.`, tone: 'warning' }
    case 'fast_forward_refused':
      return { message: `원격은 가져왔습니다. 새 커밋 ${outcome.behind}개를 작업 트리에 반영하지 못했습니다: ${outcome.reason}`, tone: 'warning' }
    case 'advance_inspect_failed':
      return { message: `원격은 가져왔습니다. 작업 트리 상태를 확인하지 못했습니다: ${outcome.reason}`, tone: 'warning' }
  }
}

/** Has the server look through the workspace and register the repositories it
 *  does not know yet. Answers how many it registered. */
export async function discoverRepositories(): Promise<number> {
  const raw = await post<unknown>('/api/v1/repositories/discover', {})
  if (!repositoryResult(raw) || raw.discovered !== true || raw.registered !== true
    || !isCount(raw.total) || !Array.isArray(raw.repositories) || raw.total !== raw.repositories.length
    || !raw.repositories.every(registered)
    || new Set(raw.repositories.map(repo => repo.id)).size !== raw.total) {
    throw new Error('Malformed repository scan response')
  }
  return raw.total
}

export async function removeRepository(id: string): Promise<void> {
  const raw = await del<unknown>(`/api/v1/repositories/${encodeURIComponent(id)}`)
  if (!repositoryResult(raw) || raw.id !== id || raw.removed !== true) {
    throw new Error('Malformed repository removal response')
  }
}
