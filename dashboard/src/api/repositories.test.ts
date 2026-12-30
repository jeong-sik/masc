import { afterEach, describe, expect, it, vi } from 'vitest'
import { resetRelayEnvironmentForTest } from '../core/relay-environment'
import {
  decodeRepositoryAdvance,
  decodeRepositoryRegistration,
  discoverRepositories,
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

const declaration = (id: string) => ({
  id, name: id, url: '/srv/' + id, status: 'active', default_branch: 'release',
  resolved_local_path: '/checkout/' + id, auto_sync: false, sync_interval: 0,
})

describe('repositories API', () => {
  it('binds registration to the submitted address, mode and optional branch', () => {
    const saved = declaration('work')
    const sent = { name: saved.name, url: saved.url, auto_sync: false }
    expect(decodeRepositoryRegistration(saved, sent)).toEqual({ id: saved.id, name: saved.name })
    expect(decodeRepositoryRegistration(saved, { ...sent, default_branch: 'release' }).id).toBe(saved.id)
    expect(() => decodeRepositoryRegistration(saved, { ...sent, default_branch: 'main' })).toThrow()
    for (const patch of [{ url: '/srv/other' }, { id: '' }, { name: 'other' }, { status: 'error' },
      { auto_sync: true }, { ok: false }, { error: 'failed' }, { resolved_local_path: null }]) {
      expect(() => decodeRepositoryRegistration({ ...saved, ...patch }, sent)).toThrow()
    }
  })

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

  it('discoverRepositories answers how many repositories the server registered', async () => {
    stubFetch({ repositories: [declaration('one'), declaration('two')], total: 2, discovered: true, registered: true })
    expect(await discoverRepositories()).toBe(2)
    const call = mockFetch.mock.calls[0]!
    expect(call[0]).toBe('/api/v1/repositories/discover')
    expect((call[1] as RequestInit).method).toBe('POST')
  })

  it('does not read an unknown scan answer as nothing found', async () => {
    stubFetch({ ok: true })
    await expect(discoverRepositories()).rejects.toThrow('Malformed repository scan response')
  })

  it('rejects partial, repeated or contradictory registrations', async () => {
    const repo = declaration('one')
    const scan = { repositories: [repo], total: 1, registered: true, discovered: true }
    for (const change of [{ registered: false }, { discovered: false }, { ok: false }, { total: 0 },
      { total: 2, repositories: [repo, repo] }, { repositories: [{ id: 'one' }] }]) {
      stubFetch({ ...scan, ...change })
      await expect(discoverRepositories()).rejects.toThrow('Malformed repository scan response')
    }
  })

  it('does not announce a removal for a missing, different or refused id', async () => {
    for (const reply of [{ ok: true }, { id: 'other', removed: true }, { id: 'x', removed: false },
      { id: 'x', removed: true, success: false }]) {
      stubFetch(reply)
      await expect(removeRepository('x')).rejects.toThrow('Malformed repository removal response')
    }
  })

  it('removeRepository deletes by URL-encoded id', async () => {
    stubFetch({ id: 'repo id/with slash', removed: true })
    await removeRepository('repo id/with slash')
    const call = mockFetch.mock.calls[0]!
    expect(call[0]).toBe('/api/v1/repositories/repo%20id%2Fwith%20slash')
    expect((call[1] as RequestInit).method).toBe('DELETE')
  })
})
