import { afterEach, describe, expect, it, vi } from 'vitest'
import { resetRelayEnvironmentForTest } from '../core/relay-environment'
import {
  decodeRepositoryAdvance,
  discoverRepositories,
  normalizeRepositoryGitStatus,
  removeRepository,
  repositoryAdvanceSummary,
  type RepositoryAdvanceOutcome,
} from './repositories'

const mockFetch = vi.fn()

afterEach(() => {
  mockFetch.mockClear()
  resetRelayEnvironmentForTest()
  vi.unstubAllGlobals()
})

function stubFetch(response: unknown): void {
  mockFetch.mockResolvedValue({
    ok: true,
    status: 200,
    statusText: 'OK',
    headers: new Headers(),
    json: () => Promise.resolve(response),
    text: () => Promise.resolve(JSON.stringify(response)),
    clone() { return this },
  } as Response)
  vi.stubGlobal('fetch', mockFetch)
}

describe('repositories API', () => {
  const advances: RepositoryAdvanceOutcome[] = [
    { state: 'advanced', behind: 3 }, { state: 'already_current' },
    { state: 'skipped_dirty', staged: 1, unstaged: 2, conflicted: 0 },
    { state: 'skipped_not_on_default_branch', current_branch: 'feature/work' },
    { state: 'fast_forward_refused', behind: 4, reason: 'diverged' },
    { state: 'advance_inspect_failed', reason: 'git unavailable' },
  ]

  it.each(advances)('retains and summarizes the actual advance outcome: $state', advance => {
    expect(decodeRepositoryAdvance({ id: 'a/b', status: 'active', advance, branches: [] }, 'a/b')).toEqual(advance)
    expect(repositoryAdvanceSummary(advance).tone).toBe(
      advance.state === 'advanced' || advance.state === 'already_current' ? 'success' : 'warning',
    )
  })

  it.each([
    {}, { state: 'unknown' }, { state: 'advanced', behind: -1 },
    { state: 'skipped_dirty', staged: 0, unstaged: 0 },
    { state: 'fast_forward_refused', behind: 3 },
  ])('rejects a malformed outcome: %j', advance => {
    expect(() => decodeRepositoryAdvance({ id: 'repo', status: 'active', advance }, 'repo'))
      .toThrow('Malformed repository advance outcome')
  })

  it('does not accept another repository as this sync result', () => {
    expect(() => decodeRepositoryAdvance({ id: 'other', status: 'active', advance: { state: 'already_current' } }, 'repo'))
      .toThrow('Malformed repository sync response')
  })

  it('does not silently coerce malformed git_status to a clean tree', () => {
    expect(normalizeRepositoryGitStatus({
      state: 'available',
      dirty: true,
      changed_files: '3',
    })).toEqual({
      state: 'unavailable',
      source: '',
      error: 'malformed repository git_status payload',
    })
  })

  it('discoverRepositories registers discovered repositories through the backend', async () => {
    stubFetch({
      repositories: [{ id: 'ws', name: 'ws', local_path: '/Users/worker/ws', status: 'active' }],
      discovered: true,
      registered: true,
    })

    const repos = await discoverRepositories()
    const call = mockFetch.mock.calls[0]!
    expect(call[0]).toBe('/api/v1/repositories/discover')
    expect((call[1] as RequestInit).method).toBe('POST')
    expect(repos).toHaveLength(1)
  })

  it('removeRepository deletes by URL-encoded id', async () => {
    stubFetch({ ok: true })
    await removeRepository('repo id/with slash')
    const call = mockFetch.mock.calls[0]!
    expect(call[0]).toBe('/api/v1/repositories/repo%20id%2Fwith%20slash')
    expect((call[1] as RequestInit).method).toBe('DELETE')
  })
})
