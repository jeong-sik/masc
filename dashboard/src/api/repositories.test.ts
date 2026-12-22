import { afterEach, describe, expect, it, vi } from 'vitest'
import { RelayTransportError, resetRelayEnvironmentForTest } from '../core/relay-environment'
import {
  discoverRepositories,
  fetchRepositoriesList,
  normalizeRepositoryGitStatus,
  removeRepository,
  repositoryAdvanceSummary,
  requestRepositorySync,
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

  it.each(advances)('retains and summarizes the actual advance outcome: $state', async advance => {
    stubFetch({ id: 'a/b', status: 'active', advance, branches: [] })
    expect(await requestRepositorySync('a/b')).toEqual(advance)
    expect(mockFetch).toHaveBeenCalledWith('/api/v1/repositories/a%2Fb/sync', expect.objectContaining({ method: 'POST' }))
    expect(repositoryAdvanceSummary(advance).tone).toBe(
      advance.state === 'advanced' || advance.state === 'already_current' ? 'success' : 'warning',
    )
  })

  it.each([
    {}, { state: 'unknown' }, { state: 'advanced', behind: -1 },
    { state: 'skipped_dirty', staged: 0, unstaged: 0 },
    { state: 'fast_forward_refused', behind: 3 },
  ])('rejects a malformed outcome: %j', async advance => {
    stubFetch({ id: 'repo', status: 'active', advance })
    await expect(requestRepositorySync('repo')).rejects.toThrow('Malformed repository advance outcome')
  })

  it('does not accept another repository as this sync result', async () => {
    stubFetch({ id: 'other', status: 'active', advance: { state: 'already_current' } })
    await expect(requestRepositorySync('repo')).rejects.toThrow('Malformed repository sync response')
  })

  it('fetchRepositoriesList reads configured repositories via Relay Query.repositories', async () => {
    stubFetch({
      data: {
        repositories: [
          {
            repositoryId: 'masc',
            name: 'masc',
            url: 'https://github.com/jeong-sik/masc',
            codebase: 'github.com/jeong-sik/masc',
            resolvedLocalPath: '/Users/worker/ws/workspace/yousleepwhen/masc',
            defaultBranch: 'main',
            status: 'ACTIVE',
            autoSync: true,
            syncInterval: 300,
            updatedAt: 1_700_000_000,
          },
          {
            repositoryId: 'broken',
            name: 'broken',
            url: '/srv/broken',
            codebase: null,
            resolvedLocalPath: '/srv/broken',
            defaultBranch: '',
            status: 'ERROR',
            autoSync: false,
            syncInterval: 600,
            updatedAt: 1_700_000_100,
          },
        ],
      },
    })

    const repos = await fetchRepositoriesList()
    const requestUrl = String(mockFetch.mock.calls[0]![0])
    expect(requestUrl).toContain('/graphql?query=')
    expect(requestUrl).toContain('operationName=RepositoriesListQuery')
    expect(repos).toEqual([
      {
        id: 'masc',
        name: 'masc',
        url: 'https://github.com/jeong-sik/masc',
        codebase: 'github.com/jeong-sik/masc',
        local_path: '/Users/worker/ws/workspace/yousleepwhen/masc',
        default_branch: 'main',
        status: 'active',
        auto_sync: true,
        sync_interval: 300,
        created_at: null,
        updated_at: 1_700_000_000,
        git_status: null,
      },
      {
        id: 'broken',
        name: 'broken',
        url: '/srv/broken',
        codebase: null,
        local_path: '/srv/broken',
        default_branch: 'main',
        status: 'error',
        auto_sync: false,
        sync_interval: 600,
        created_at: null,
        updated_at: 1_700_000_100,
        git_status: null,
      },
    ])
  })

  it('fetchRepositoriesList throws RelayTransportError when GraphQL returns errors', async () => {
    stubFetch({ errors: [{ message: 'repository list forbidden' }] })
    await expect(fetchRepositoriesList()).rejects.toThrow(RelayTransportError)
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
