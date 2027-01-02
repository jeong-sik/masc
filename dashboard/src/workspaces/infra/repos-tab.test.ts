import { useState } from 'react'
import { html } from '../../lib/html'
import { render, act } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import {
  authSession,
  keeperRosterSources,
  resetAuthStateForTests,
  resetObserverStateForTests,
  resourceCache,
} from '../../core'
import { ok } from '../../lib/result'
import type { WorkspaceInspectPayload } from '../types'
import type { KeeperListing } from '../keepers/keeper-roster-read'
import { makeRosterKeeper } from '../keepers/keeper-screens.test-fixture'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { observerHeaders } from '../../../fixtures/observer/headers'
import { observerConnected, startObserverStream, stopObserverStream } from '../../core/observer'
import { resetShellStateForTests, shellToasts } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import { renderInShell } from '../../test-support/relay-shell'
import { gqlRepositories, gqlRepository, isRepositoriesRead } from '../../test-support/repositories-graphql'
import { ReposTab, type LinkedRepoLocation } from './repos-tab'
import { reposRead } from './repos-reads'

const NOW_SEC = Math.floor(Date.now() / 1000)
const DAY_SEC = 86_400

const repoRow = (id: string, over: Record<string, unknown> = {}) =>
  gqlRepository(id, { updatedAt: NOW_SEC - 120, ...over })

const pull = (number: number, over: Record<string, unknown> = {}) => ({
  number,
  draft: false,
  checks: 'PASSING',
  review: 'WAITING',
  mergeable: 'MERGEABLE',
  author: 'someone',
  keeper: null,
  title: `pull ${number}`,
  headReview: 'NOT_REVIEWED_ON_HEAD',
  headApproved: false,
  ...over,
})

const pullsRead = (over: Record<string, unknown> = {}) => ({
  __typename: 'PullsRead',
  observedAt: NOW_SEC - 60,
  undecodable: 0,
  pulls: [
    pull(11),
    pull(12, { mergeable: 'CONFLICTING', title: 'conflicting change' }),
    pull(13, { checks: 'FAILING' }),
  ],
  ...over,
})

/** `alpha` was left in `cloning` a week ago: far past its five-minute interval. */
const alphaRow = (over: Record<string, unknown> = {}) => repoRow('alpha', {
  status: 'CLONING',
  updatedAt: NOW_SEC - 7 * DAY_SEC,
  slug: 'acme/alpha',
  pulls: pullsRead(),
  ...over,
})

const REPOS_ROWS = [repoRow('beta'), alphaRow()]

const change = (path: string, flags: Record<string, boolean>) => ({
  path, staged: false, unstaged: false, untracked: false, conflicted: false, ...flags,
})

const GIT: Record<string, unknown> = {
  alpha: {
    branch: { head: 'main', upstream: { name: 'origin/main', ahead: 0, behind: 2246 } },
    changes: [change('lib/a.ml', { unstaged: true }), change('notes.txt', { untracked: true })],
    total: 2,
  },
  beta: { branch: { head: 'topic', upstream: null }, changes: [], total: 0 },
}

const NO_ACTIVITY = (repoId: string) => ({
  ok: true,
  data: { repo_id: repoId, window_hours: 24, incomplete: 0, unattributed: 0, changes: [] },
})

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } })
}

type Route = (url: URL, method: string) => Response | Promise<Response> | undefined

/** Overrides the repository list only. */
const listAnswers = (answer: () => Response | Promise<Response> | undefined): Route =>
  (url) => (isRepositoriesRead(url) ? answer() : undefined)

const listOf = (...answer: Parameters<typeof gqlRepositories>) => jsonResponse(gqlRepositories(...answer))

/** What the server answers when it cannot read `repositories.toml`. */
const listUnreadable = () => jsonResponse({ data: null, errors: [{ message: 'repositories.toml: permission denied' }] })

/** Answers the three reads of the tab; `first` may override or hold any of them. */
function stubServer(first: Route = () => undefined): string[] {
  const seen: string[] = []
  globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = new URL(String(input), 'http://dashboard.test')
    const method = init?.method ?? 'GET'
    seen.push(`${method} ${url.pathname}${url.search}`)
    const override = await first(url, method)
    if (override) return override
    const repoId = url.searchParams.get('repo_id') ?? ''
    if (isRepositoriesRead(url)) return listOf(REPOS_ROWS)
    if (url.pathname === '/api/v1/git/status') return jsonResponse(GIT[repoId])
    if (url.pathname === '/api/v1/ide/repository-activity') return jsonResponse(NO_ACTIVITY(repoId))
    return jsonResponse({ error: `unexpected ${method} ${url.pathname}` }, 500)
  }) as typeof fetch
  return seen
}

describe('settings: Git repositories', () => {
  let container: HTMLDivElement
  let originalFetch: typeof globalThis.fetch

  const mount = (onInspect = vi.fn()) => renderInShell(
    html`<${ReposTab} title="Git 저장소" onInspect=${onInspect} />`,
    { container },
  )
  const buttonNamed = (name: string) => Array.from(container.querySelectorAll('button'))
    .find((button) => button.textContent?.trim() === name) as HTMLButtonElement | undefined
  const pullNumbers = () => Array.from(container.querySelectorAll('.rp-pulls tbody tr td:first-child'))
    .map((cell) => cell.textContent?.trim())
  const repoLine = (name: string) => Array.from(container.querySelectorAll('.rp-repos tbody tr'))
    .find((tr) => tr.textContent?.includes(name))
  const repoNames = () => Array.from(container.querySelectorAll('.rp-repos tbody tr .rp-repo-btn'))
    .map((button) => button.textContent?.trim())
  const sharedStatus = () => container.querySelector('[data-testid="infra-repos-same-status"]')
  const shownRepo = () => container.querySelector('.rp-detail h2')?.textContent
  const detailNotices = () => Array.from(container.querySelectorAll('.rp-detail .rp-notice'))
    .map((notice) => notice.textContent?.replace(/\s+/g, ' ').trim())
  const toasts = () => shellToasts.value.map((toast) => `${toast.tone}: ${toast.message}`)
  const conflictChip = () => Array.from(container.querySelectorAll<HTMLButtonElement>('.rp-chip-btn'))
    .find((button) => button.textContent?.includes('충돌'))!
  /** Every read of the selected repository has answered, well or badly. */
  const settled = () => vi.waitFor(() => {
    expect(container.querySelector('.rp-facts')?.getAttribute('aria-busy')).toBe('false')
    expect(container.textContent).not.toContain('불러오는 중…')
  })

  beforeEach(() => {
    originalFetch = globalThis.fetch
    resetAuthStateForTests()
    // Repository reads require workspace member access; sync, register, and
    // Keeper write activity require Admin.
    authSession.value = makeSignedInSession({ role: 'admin' })
    resetObserverStateForTests()
    resetShellStateForTests()
    resetRelayEnvironmentForTest()
    resourceCache.clearAll()
    container = document.createElement('div')
    document.body.appendChild(container)
  })

  afterEach(() => {
    render(null, { container })
    container.remove()
    resetRelayEnvironmentForTest()
    resourceCache.clearAll()
    globalThis.fetch = originalFetch
    vi.useRealTimers()
    vi.restoreAllMocks()
  })

  it('shows the clone, its distance from the remote, and the open pull requests of the first repository', async () => {
    const seen = stubServer()
    mount()
    await settled()

    const detail = container.querySelector('.rp-detail')?.textContent ?? ''
    expect(detail).toContain('2,246커밋 뒤')
    expect(detail).toContain('origin/main')
    expect(detail).toContain('2파일')
    expect(detail).toContain('수정 1 · 새 파일 1')
    expect(detail).toContain('열린 PR 3')
    expect(detail).toContain('conflicting change')
    // Only the selected repository pays for a git subprocess.
    expect(seen.filter((line) => line.includes('/api/v1/git/status'))).toEqual(['GET /api/v1/git/status?repo_id=alpha'])
  })

  it('keeps the clone path off the main screen and opens it in the drawer', async () => {
    stubServer()
    const inspect = vi.fn()
    mount(inspect)
    await settled()
    const parts = () => Array.from(container.querySelector('.rp-head-sub')?.children ?? [])
      .map((part) => part.textContent?.trim())
    await vi.waitFor(() => { expect(parts()).toEqual(['acme/alpha', '로컬 클론 경로']) })
    expect(container.textContent).not.toContain('/workspace/alpha')

    buttonNamed('로컬 클론 경로')!.click()
    expect(inspect).toHaveBeenCalledWith(expect.objectContaining({
      title: '로컬 클론 경로',
      subtitle: 'alpha',
      data: { local_path: '/workspace/alpha' },
    }))
  })

  it('draws no clone path button when the server names no path', async () => {
    stubServer(listAnswers(() => listOf([alphaRow({ resolvedLocalPath: '' })])))
    mount()
    await settled()
    expect(container.querySelector('.rp-detail h2')?.textContent).toBe('alpha')
    expect(buttonNamed('로컬 클론 경로')).toBeUndefined()
  })

  it('says a status every repository shares once above the table instead of in a column', async () => {
    stubServer(listAnswers(() => listOf([repoRow('alpha'), repoRow('beta')])))
    mount()
    await settled()
    const headers = Array.from(container.querySelectorAll('.rp-repos th .dtable-sort-label'))
      .map((label) => label.textContent?.trim())
    expect(headers).toEqual(['저장소', '마지막 동기화', '열린 PR'])
    expect(sharedStatus()?.textContent?.replace(/\s+/g, ' ').trim()).toBe('상태 정상 2/2')
  })

  it('keeps the status column while the repositories differ', async () => {
    stubServer()
    mount()
    await settled()
    const headers = Array.from(container.querySelectorAll('.rp-repos th .dtable-sort-label'))
      .map((label) => label.textContent?.trim())
    expect(headers).toEqual(['저장소', '상태', '마지막 동기화', '열린 PR'])
    expect(sharedStatus()).toBeNull()
  })

  describe('when a read gives every repository the same status', () => {
    const NAMES = ['beta', 'alpha', 'gamma'] as const
    const same = () => NAMES.map((name) => repoRow(name))
    const mixed = () => NAMES.map((name) => repoRow(name, name === 'beta' ? {} : { status: 'PAUSED' }))
    let rows = mixed()
    const serverChanges = (next: typeof rows) => {
      rows = next
      resourceCache.invalidateTopic('repositories')
    }

    beforeEach(async () => {
      rows = mixed()
      stubServer(listAnswers(() => listOf(rows)))
      mount()
      await settled()
    })

    it('keeps the table and the focus in it while the status column folds and comes back', async () => {
      const table = () => container.querySelector('.rp-repos table')
      const drawn = table()
      const alpha = buttonNamed('alpha')!
      alpha.focus()

      serverChanges(same())
      await vi.waitFor(() => { expect(sharedStatus()).not.toBeNull() })
      expect(table()).toBe(drawn)
      expect(document.activeElement).toBe(alpha)

      serverChanges(mixed())
      await vi.waitFor(() => { expect(sharedStatus()).toBeNull() })
      expect(table()).toBe(drawn)
      expect(document.activeElement).toBe(alpha)
    })

    it('drops a status order when the column folds and does not bring it back', async () => {
      const byName = ['alpha', 'beta', 'gamma']
      const statusSort = Array.from(container.querySelectorAll<HTMLButtonElement>('.rp-repos .dtable-sort-btn'))
        .find((button) => button.textContent?.includes('상태'))!
      statusSort.click()
      await vi.waitFor(() => { expect(repoNames()).not.toEqual(byName) })

      serverChanges(same())
      await vi.waitFor(() => { expect(sharedStatus()).not.toBeNull() })
      expect(repoNames()).toEqual(byName)

      serverChanges(mixed())
      await vi.waitFor(() => { expect(sharedStatus()).toBeNull() })
      expect(repoNames()).toEqual(byName)
    })
  })

  it('opens both tables with their order written in the header', async () => {
    stubServer()
    mount()
    await settled()

    const sorted = (scope: string) => {
      const header = container.querySelector(`${scope} th[aria-sort]`)
      return `${header?.textContent?.replace(/\s+/g, ' ').trim()} ${header?.getAttribute('aria-sort')}`
    }
    expect(sorted('.rp-repos')).toBe('저장소▲ ascending')
    expect(sorted('.rp-pulls')).toBe('번호▼ descending')
    expect(pullNumbers()).toEqual(['#13', '#12', '#11'])
  })

  it('keeps a sync that left the working tree alone beside the repository, and shows the clone it left behind', async () => {
    let release: (response: Response) => void = () => undefined
    let synced = false
    const seen = stubServer((url, method) => {
      if (method === 'POST' && url.pathname === '/api/v1/repositories/alpha/sync') {
        return new Promise<Response>((resolve) => { release = resolve })
      }
      if (!synced) return undefined
      if (isRepositoriesRead(url)) return listOf([repoRow('beta'), alphaRow({ status: 'ACTIVE', updatedAt: NOW_SEC })])
      if (url.pathname === '/api/v1/git/status' && url.searchParams.get('repo_id') === 'alpha') {
        return jsonResponse({
          branch: { head: 'main', upstream: { name: 'origin/main', ahead: 0, behind: 0 } },
          changes: [change('lib/a.ml', { unstaged: true })],
          total: 1,
        })
      }
      return undefined
    })
    mount()
    await settled()

    const beforeSync = detailNotices()
    // The button reserves the width of its longer label (`infra.css`).
    expect(buttonNamed('동기화')!.getAttribute('data-wide-label')).toBe('가져오는 중…')
    buttonNamed('동기화')!.click()
    await vi.waitFor(() => {
      expect(buttonNamed('가져오는 중…')?.disabled).toBe(true)
    })
    // The button says the sync is in flight. Nothing below it moves.
    expect(detailNotices()).toEqual(beforeSync)

    synced = true
    release(jsonResponse({
      id: 'alpha', status: 'active', branches: [],
      advance: { state: 'skipped_dirty', staged: 0, unstaged: 1, conflicted: 0 },
    }))
    await vi.waitFor(() => {
      expect(buttonNamed('동기화')?.disabled).toBe(false)
    })

    const result = container.querySelector('.rp-detail .rp-notice[data-tone="warn"]')
    expect(result?.querySelector('[role="status"]')?.textContent)
      .toBe('원격은 가져왔습니다. 커밋 안 된 변경(수정 1)이 있어 작업 트리는 그대로 두었습니다.')
    expect(result?.textContent).toContain('방금 동기화')
    expect(toasts()).toEqual([])
    // The clone is read again and the screen shows that answer.
    await vi.waitFor(() => {
      expect(container.querySelector('.rp-facts')?.textContent).toContain('같음')
    })
    await settled()
    // Two things ask for that read: the row the sync rewrote, and the sync's own
    // invalidation of what was read before it. When the first read is already
    // under way as the invalidation arrives, its answer counts as out of date
    // and the clone is read once more. Then reading stops.
    const statusReads = () => seen.filter((line) => line === 'GET /api/v1/git/status?repo_id=alpha').length
    const afterSync = statusReads()
    expect(afterSync).toBeGreaterThanOrEqual(2)
    expect(afterSync).toBeLessThanOrEqual(3)
    await settled()
    expect(statusReads()).toBe(afterSync)
  })

  it('says a sync that did what was asked in a toast, and takes away what the one before left', async () => {
    const answers = [
      { state: 'skipped_dirty', staged: 0, unstaged: 1, conflicted: 0 },
      { state: 'advanced', behind: 3 },
    ]
    stubServer((url, method) => (
      method === 'POST' && url.pathname === '/api/v1/repositories/beta/sync'
        ? jsonResponse({ id: 'beta', status: 'active', branches: [], advance: answers.shift() })
        : undefined
    ))
    mount()
    await settled()
    buttonNamed('beta')!.click()
    await settled()
    expect(detailNotices()).toEqual([])

    buttonNamed('동기화')!.click()
    await vi.waitFor(() => {
      expect(detailNotices()).toHaveLength(1)
    })
    expect(toasts()).toEqual([])

    buttonNamed('동기화')!.click()
    await vi.waitFor(() => {
      expect(toasts()).toEqual(['success: beta 동기화 완료. 원격의 새 커밋 3개를 작업 트리에 반영했습니다.'])
    })
    expect(detailNotices()).toEqual([])
  })

  it('keeps a sync that failed beside the repository as an alert', async () => {
    stubServer((url, method) => (
      method === 'POST' && url.pathname === '/api/v1/repositories/beta/sync'
        ? jsonResponse({ error: 'fetch refused' }, 502)
        : undefined
    ))
    mount()
    await settled()
    buttonNamed('beta')!.click()
    await settled()

    buttonNamed('동기화')!.click()
    await vi.waitFor(() => {
      expect(container.querySelector('.rp-detail .rp-notice[data-tone="bad"] [role="alert"]')?.textContent)
        .toBe('동기화 실패: fetch refused')
    })
    expect(toasts()).toEqual([])
  })

  it('shows the HTTP reason when repository discovery is refused', async () => {
    stubServer((url, method) => method === 'POST' && url.pathname === '/api/v1/repositories/discover'
      ? jsonResponse({ error: 'workspace unavailable' }, 403) : undefined)
    mount()
    await settled()
    buttonNamed('작업 공간 폴더에서 저장소 모두 찾아 등록')!.click()
    await vi.waitFor(() => {
      expect(toasts().some(toast => toast.includes('403 · workspace unavailable'))).toBe(true)
    })
  })

  it('shows the HTTP reason when repository removal is refused', async () => {
    stubServer((url, method) => method === 'DELETE' && url.pathname === '/api/v1/repositories/beta'
      ? jsonResponse({ error: 'repository missing' }, 404) : undefined)
    mount()
    await settled()
    buttonNamed('beta')!.click()
    await settled()
    buttonNamed('등록 해제')!.click()
    await vi.waitFor(() => expect(buttonNamed('해제 확인')).toBeDefined())
    buttonNamed('해제 확인')!.click()
    await vi.waitFor(() => {
      expect(toasts().some(toast => toast.includes('404 · repository missing'))).toBe(true)
    })
    expect(shownRepo()).toBe('beta')
  })

  const registerGamma = async () => {
    mount()
    await settled()
    buttonNamed('저장소 추가')!.click()
    await vi.waitFor(() => {
      expect(container.querySelector('.rp-form')).not.toBeNull()
    })
    const [name, address] = Array.from(container.querySelectorAll<HTMLInputElement>('.rp-form input'))
    const type = (input: HTMLInputElement, value: string) => act(() => {
      input.value = value
      input.dispatchEvent(new Event('input', { bubbles: true }))
    })
    await type(name!, 'gamma')
    await type(address!, '/srv/gamma')
    container.querySelector('.rp-form')!.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }))
  }

  const registeredGamma = {
    id: 'gamma', name: 'gamma', url: '/srv/gamma', resolved_local_path: '/work/gamma',
    default_branch: 'release', auto_sync: true, sync_interval: 60, status: 'active',
  }

  it('keeps the row selected by the operator while the registration read is pending', async () => {
    let registered = false
    let finish: (() => void) | undefined
    stubServer((url, method) => {
      if (url.pathname === '/api/v1/repositories' && method === 'POST') {
        registered = true
        return jsonResponse(registeredGamma)
      }
      if (registered && isRepositoriesRead(url)) {
        return new Promise<Response>(resolve => {
          finish = () => resolve(listOf([...REPOS_ROWS, repoRow('gamma')]))
        })
      }
      return undefined
    })
    await registerGamma()
    await vi.waitFor(() => expect(finish).toBeDefined())
    buttonNamed('beta')!.click()
    await vi.waitFor(() => expect(shownRepo()).toBe('beta'))
    await act(async () => finish!())
    await vi.waitFor(() => expect(repoLine('gamma')).toBeDefined())
    expect(shownRepo()).toBe('beta')
  })

  it('rereads the list without claiming another repository was removed', async () => {
    let reads = 0
    const seen = stubServer((url, method) => {
      if (isRepositoriesRead(url)) reads++
      if (method === 'DELETE') return jsonResponse({ id: 'other', removed: true })
      return undefined
    })
    mount()
    await settled()
    buttonNamed('beta')!.click()
    await settled()
    const before = reads
    buttonNamed('등록 해제')!.click()
    await vi.waitFor(() => expect(buttonNamed('해제 확인')).toBeDefined())
    buttonNamed('해제 확인')!.click()
    await vi.waitFor(() => {
      expect(toasts().some(t => t.includes('결과를 확인하지 못했습니다'))).toBe(true)
      expect(reads).toBeGreaterThan(before)
    })
    expect(seen.filter(s => s.startsWith('DELETE '))).toHaveLength(1)
    expect(shownRepo()).toBe('beta')
  })

  it('keeps an unconfirmed draft, rereads and never replays the write', async () => {
    let reads = 0
    const seen = stubServer((url, method) => {
      if (isRepositoriesRead(url)) reads++
      if (url.pathname === '/api/v1/repositories' && method === 'POST') {
        return jsonResponse({ ...registeredGamma, url: '/srv/other' })
      }
      return undefined
    })
    await registerGamma()
    await vi.waitFor(() => {
      expect(container.querySelector('.rp-form [role=alert]')).not.toBeNull()
      expect(reads).toBeGreaterThan(1)
    })
    expect(container.querySelector<HTMLInputElement>('.rp-form input')?.value).toBe('gamma')
    expect(seen.filter(line => line === 'POST /api/v1/repositories')).toHaveLength(1)
    expect(toasts()).toEqual([])
  })

  it('selects the registered id even if a different repository has the same name', async () => {
    let registered = false
    const seen = stubServer((url, method) => {
      if (url.pathname === '/api/v1/repositories' && method === 'POST') {
        registered = true
        return jsonResponse(registeredGamma)
      }
      if (isRepositoriesRead(url) && registered) {
        return listOf([...REPOS_ROWS, repoRow('other', { name: 'gamma' }), repoRow('gamma')])
      }
      if (url.pathname === '/api/v1/git/status' && url.searchParams.get('repo_id') === 'gamma') {
        return jsonResponse(GIT.beta)
      }
      return undefined
    })
    await registerGamma()
    await vi.waitFor(() => {
      expect(shownRepo()).toBe('gamma')
      expect(seen).toContain('GET /api/v1/git/status?repo_id=gamma')
    })
    expect(seen).not.toContain('GET /api/v1/git/status?repo_id=other')
    expect(toasts()).toEqual(["success: 저장소 'gamma' 등록 완료."])
    expect(container.querySelector('.rp-form')).toBeNull()
  })

  it('says the list could not be read, and not that no repository is registered', async () => {
    let unreadable = true
    stubServer(listAnswers(() => (unreadable ? listUnreadable() : undefined)))
    mount()
    await vi.waitFor(() => {
      expect(container.querySelector('[role="alert"]')?.textContent)
        .toContain('저장소 목록 조회 실패: repositories.toml: permission denied')
    })
    expect(container.textContent).not.toContain('등록된 저장소가 없습니다.')

    unreadable = false
    buttonNamed('다시 시도')!.click()
    await vi.waitFor(() => {
      expect(pullNumbers()).toEqual(['#13', '#12', '#11'])
    })
    expect(container.querySelector('[role="alert"]')).toBeNull()
  })

  it('keeps the repositories and the one that is open when a later read fails', async () => {
    let unreadable = false
    stubServer(listAnswers(() => (unreadable ? listUnreadable() : undefined)))
    mount()
    await settled()
    buttonNamed('beta')!.click()
    await settled()

    unreadable = true
    buttonNamed('새로고침')!.click()
    await vi.waitFor(() => {
      expect(container.querySelector('[role="alert"]')?.textContent).toContain('저장소 목록 조회 실패')
    })
    expect(repoNames()).toEqual(['alpha', 'beta'])
    expect(shownRepo()).toBe('beta')
  })

  it('shows a word of the server it has no wording for as it is', async () => {
    stubServer(listAnswers(() => listOf([
      alphaRow({ pulls: pullsRead({ pulls: [pull(11, { checks: 'SKIPPED' })] }) }),
      repoRow('beta', { status: 'ARCHIVED' }),
    ])))
    mount()
    await settled()
    expect(repoLine('beta')?.textContent).toContain('ARCHIVED')
    expect(container.querySelector('.rp-pulls tbody')?.textContent).toContain('SKIPPED')
  })

  it('keeps pull requests readable when the git call fails, and retries on request', async () => {
    let failGit = true
    stubServer((url) => (failGit && url.pathname === '/api/v1/git/status'
      ? jsonResponse({ error: 'git exited 128' }, 500)
      : undefined))
    mount()
    await settled()

    expect(container.querySelector('.rp-facts')?.textContent).toContain('조회 실패')
    expect(container.querySelector('.rp-facts')?.textContent).toContain('git exited 128')
    expect(pullNumbers()).toEqual(['#13', '#12', '#11'])

    failGit = false
    buttonNamed('다시 시도')!.click()
    await vi.waitFor(() => {
      expect(container.querySelector('.rp-facts')?.textContent).toContain('2,246커밋 뒤')
    })
  })

  it('says there is no local clone when the server finds none at the repository path', async () => {
    stubServer((url) => (url.pathname === '/api/v1/git/status'
      ? jsonResponse({ error: 'No Git repository at this workspace root' }, 404)
      : undefined))
    mount()
    await settled()

    const facts = container.querySelector('.rp-facts')?.textContent ?? ''
    expect(facts).toContain('로컬 클론 없음')
    expect(facts).toContain('No Git repository at this workspace root')
    expect(pullNumbers()).toEqual(['#13', '#12', '#11'])
  })

  it('requires a verified current approval for the ready badge and its filter', async () => {
    const approved = (id: number, headApproved: boolean | null) =>
      pull(id, { review: 'APPROVED', headReview: 'REVIEWED_ON_HEAD', headApproved })
    stubServer(listAnswers(() => listOf([
      alphaRow({ pulls: pullsRead({ pulls: [approved(11, false), approved(12, true), approved(13, null)] }) }),
    ])))
    mount()
    await settled()
    expect(container.textContent).toContain('최신 커밋 승인 대기')
    expect(container.textContent).toContain('최신 커밋 승인 미확인')
    const ready = buttonNamed('병합 준비 1')
    expect(ready).toBeDefined()
    ready!.click()
    await vi.waitFor(() => expect(pullNumbers()).toEqual(['#12']))
  })

  it('narrows the pull request table with a count chip and releases it on a second press', async () => {
    stubServer()
    mount()
    await settled()

    expect(conflictChip().textContent?.trim()).toBe('충돌 1')
    conflictChip().click()
    await vi.waitFor(() => {
      expect(pullNumbers()).toEqual(['#12'])
    })
    expect(conflictChip().getAttribute('aria-pressed')).toBe('true')

    conflictChip().click()
    await vi.waitFor(() => {
      expect(pullNumbers()).toEqual(['#13', '#12', '#11'])
    })
  })

  it('starts the pull request filter over when another repository is selected', async () => {
    stubServer()
    mount()
    await settled()

    conflictChip().click()
    await vi.waitFor(() => {
      expect(pullNumbers()).toEqual(['#12'])
    })
    buttonNamed('beta')!.click()
    await vi.waitFor(() => {
      expect(shownRepo()).toBe('beta')
    })
    buttonNamed('alpha')!.click()
    await vi.waitFor(() => {
      expect(pullNumbers()).toEqual(['#13', '#12', '#11'])
    })
  })

  it('counts pull requests it could not read beside the ones it could', async () => {
    stubServer(listAnswers(() => listOf([alphaRow({ pulls: pullsRead({ undecodable: 2 }) }), repoRow('beta')])))
    mount()
    await settled()

    expect(repoLine('alpha')?.textContent).toContain('읽지 못함 2')
    expect(container.querySelector('.rp-detail')?.textContent).toContain('PR 2건은 응답을 읽지 못해 표에 없습니다.')
  })

  it('reads again an answer that an event outdated while it was in flight', async () => {
    let listReads = 0
    let releaseSecond: (() => void) | null = null
    stubServer(listAnswers(() => {
      listReads += 1
      if (listReads !== 2) return undefined
      return new Promise<Response>((resolve) => { releaseSecond = () => resolve(listOf(REPOS_ROWS)) })
    }))
    mount()
    await settled()
    expect(listReads).toBe(1)

    resourceCache.invalidateTopic('repositories')
    await vi.waitFor(() => { expect(releaseSecond).not.toBeNull() })
    // The second read is still out when the next event arrives.
    resourceCache.invalidateTopic('repositories')
    releaseSecond!()

    await vi.waitFor(() => { expect(listReads).toBe(3) })
    // The third answer is current, so nothing asks a fourth time.
    await settled()
    expect(listReads).toBe(3)
  })

  it('keeps the repository on screen when one that sorts ahead of it appears', async () => {
    let rows = REPOS_ROWS
    stubServer(listAnswers(() => listOf(rows)))
    mount()
    await settled()
    expect(shownRepo()).toBe('alpha')

    rows = [...rows, repoRow('aardvark')]
    buttonNamed('새로고침')!.click()
    await vi.waitFor(() => {
      expect(repoLine('aardvark')).toBeDefined()
    })
    expect(shownRepo()).toBe('alpha')
  })

  it('keeps refresh focused and lets another press replace a stalled read', async () => {
    let repoReads = 0
    let releaseStalled: (() => void) | undefined
    stubServer(listAnswers(() => {
      repoReads += 1
      if (repoReads === 2) {
        return new Promise<Response>((resolve) => {
          releaseStalled = () => resolve(listOf([repoRow('stale')]))
        })
      }
      return repoReads === 3 ? listOf([...REPOS_ROWS, repoRow('updated')]) : undefined
    }))
    mount()
    await settled()

    const button = buttonNamed('새로고침')!
    button.focus()
    button.click()
    await vi.waitFor(() => {
      expect(repoReads).toBe(2)
      expect(button.getAttribute('aria-busy')).toBe('true')
    })
    expect(button.disabled).toBe(false)
    expect(document.activeElement).toBe(button)

    button.click()
    await vi.waitFor(() => {
      expect(repoLine('updated')).toBeDefined()
      expect(button.getAttribute('aria-busy')).toBe('false')
    })
    expect(document.activeElement).toBe(button)
    await act(async () => releaseStalled!())
    expect(repoReads).toBe(3)
    expect(repoLine('updated')).toBeDefined()
    expect(repoLine('stale')).toBeUndefined()
  })

  // The server announces `repositories` when a clone ends. The list is read
  // again on that event, and no timer reads it while the clone runs. `Date`
  // is faked too, so a timer that reads only past the list's cache age is
  // caught, and the async advance runs each timer the one before scheduled.
  it('reads a clone\'s end from the repositories event, not from a timer', async () => {
    vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout', 'setInterval', 'clearInterval', 'Date'] })
    let gammaStatus = 'CLONING'
    let listReads = 0
    stubServer(listAnswers(() => {
      listReads++
      return listOf([...REPOS_ROWS, repoRow('gamma', { status: gammaStatus, updatedAt: NOW_SEC - 10 })])
    }))
    const listAnswered = (reads: number) => vi.waitFor(() => {
      expect(listReads).toBe(reads)
      expect(resourceCache.peek(reposRead.key)).toMatchObject({ kind: 'value', stale: false })
    })
    await act(() => { mount() })
    await act(async () => { await listAnswered(1) })
    expect(repoLine('gamma')?.textContent).toContain('가져오는 중')

    await act(async () => { await vi.advanceTimersByTimeAsync(60_000) })
    expect(listReads).toBe(1)

    // The observer starts after the minute, so its own idle timer does not
    // reconnect inside the advanced time.
    let controller: ReadableStreamDefaultController<Uint8Array> | undefined
    const stream = startObserverStream({ autoReconnect: false, fetchImpl: async () =>
      new Response(new ReadableStream<Uint8Array>({ start: c => { controller = c } }),
        { headers: observerHeaders }) })
    try {
      // Reads the handshake starts land before the count is taken.
      await act(async () => { await vi.waitFor(() => { expect(observerConnected.value).toBe(true) }) })
      await settled()
      const readsBeforeEnd = listReads
      gammaStatus = 'ACTIVE'
      // The read starts from the effect that sees the entry go stale, which
      // runs when `act` is over, so the wait comes after it.
      await act(() => {
        controller!.enqueue(new TextEncoder().encode(
          'data: {"type":"workspace_dataset_changed","dataset":"repositories"}\n\n'))
      })
      await listAnswered(readsBeforeEnd + 1)
      await settled()
      expect(repoLine('gamma')?.textContent).not.toContain('가져오는 중')
    } finally {
      stopObserverStream()
      await stream
    }
  })

  it('reads the clone of another repository only when it is selected', async () => {
    const seen = stubServer()
    mount()
    await settled()

    buttonNamed('beta')!.click()
    await vi.waitFor(() => {
      expect(shownRepo()).toBe('beta')
    })
    await settled()

    expect(seen).toContain('GET /api/v1/git/status?repo_id=beta')
    const detail = container.querySelector('.rp-detail')?.textContent ?? ''
    expect(detail).toContain('topic')
    expect(detail).toContain('추적 브랜치 없음')
    expect(detail).toContain('깨끗함')
    expect(detail).toContain('GitHub 저장소가 아니어서 PR을 읽지 않습니다.')
  })

  it('says what GitHub answered for one repository, and why another was not read at all', async () => {
    stubServer(listAnswers(() => listOf([
      alphaRow({
        pulls: {
          __typename: 'PullsFailed',
          observedAt: NOW_SEC - 30,
          failure: { __typename: 'PullsGraphqlErrors', messages: ['bad credentials'] },
        },
      }),
      repoRow('beta', { pulls: { __typename: 'PullsNotRead' } }),
    ], { reader: { __typename: 'PullsReaderTokenUnreadable', error: 'NOT_PRIVATE' } })))
    mount()
    await settled()

    expect(container.querySelector('.rp-detail')?.textContent ?? '')
      .toContain('GitHub가 오류로 답했습니다: bad credentials')

    buttonNamed('beta')!.click()
    await vi.waitFor(() => {
      expect(shownRepo()).toBe('beta')
    })
    await settled()
    expect(container.querySelector('.rp-detail')?.textContent ?? '').toContain('권한을 600으로 두세요')
  })

  it('says why it shows authors by their GitHub account when the Keepers could not be listed', async () => {
    stubServer(listAnswers(() => listOf(REPOS_ROWS, {
      keepers: { __typename: 'PullsKeepersListFailed', reason: 'keeper registry unreadable' },
    })))
    mount()
    await settled()

    expect(container.querySelector('.rp-detail')?.textContent ?? '')
      .toContain('Keeper 목록을 읽지 못해 작성자를 GitHub 계정 이름으로만 보여 줍니다: keeper registry unreadable')
  })

  it('clears search then blurs on Escape and moves keyboard cursor with Home and End', async () => {
    stubServer(listAnswers(() => listOf([repoRow('alpha'), repoRow('beta'), repoRow('gamma')])))
    mount()
    await settled()

    const searchInput = container.querySelector<HTMLInputElement>('input[type="search"][data-shortcut-search="true"][aria-label="저장소 검색"]')!
    const rowButtons = () => Array.from(container.querySelectorAll<HTMLButtonElement>('.rp-repos tbody tr .rp-repo-btn'))
    expect(rowButtons().map(b => b.textContent?.trim())).toEqual(['alpha', 'beta', 'gamma'])

    // Focus search via /, filter to gamma.
    window.dispatchEvent(new KeyboardEvent('keydown', { key: '/', bubbles: true, cancelable: true }))
    expect(document.activeElement).toBe(searchInput)
    act(() => {
      searchInput.value = 'gamma'
      searchInput.dispatchEvent(new Event('input', { bubbles: true }))
    })
    await vi.waitFor(() => expect(rowButtons().map(b => b.textContent?.trim())).toEqual(['gamma']))

    // IME composing Escape must not clear or blur.
    searchInput.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', isComposing: true, bubbles: true, cancelable: true }))
    expect(searchInput.value).toBe('gamma')
    expect(document.activeElement).toBe(searchInput)

    // First Escape clears query and keeps focus.
    searchInput.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }))
    await vi.waitFor(() => expect(rowButtons().map(b => b.textContent?.trim())).toEqual(['alpha', 'beta', 'gamma']))
    expect(searchInput.value).toBe('')
    expect(document.activeElement).toBe(searchInput)

    // Second Escape blurs search input.
    searchInput.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }))
    expect(document.activeElement).not.toBe(searchInput)

    // Unmodified End/Home move keyboard cursor to last/first visible row.
    window.dispatchEvent(new KeyboardEvent('keydown', { key: 'End', bubbles: true, cancelable: true }))
    await vi.waitFor(() => expect(rowButtons()[2]?.getAttribute('data-kbd-cursor')).toBe('true'))
    expect(document.activeElement).toBe(rowButtons()[2])

    window.dispatchEvent(new KeyboardEvent('keydown', { key: 'Home', bubbles: true, cancelable: true }))
    await vi.waitFor(() => expect(rowButtons()[0]?.getAttribute('data-kbd-cursor')).toBe('true'))
    expect(document.activeElement).toBe(rowButtons()[0])
    expect(rowButtons()[2]?.getAttribute('data-kbd-cursor')).toBeNull()

    // Editable target and modified keys must not hijack End/Home.
    searchInput.focus()
    searchInput.dispatchEvent(new KeyboardEvent('keydown', { key: 'End', bubbles: true, cancelable: true }))
    expect(rowButtons()[0]?.getAttribute('data-kbd-cursor')).toBe('true')
    searchInput.blur()
  })

  it('recovers from 0-match repo search via 1-click 검색어 지우기 CTA and restores focus', async () => {
    stubServer(listAnswers(() => listOf([repoRow('alpha'), repoRow('beta'), repoRow('gamma')])))
    mount()
    await settled()

    const searchInput = container.querySelector<HTMLInputElement>('input[type="search"][data-shortcut-search="true"][aria-label="저장소 검색"]')!
    const rowButtons = () => Array.from(container.querySelectorAll<HTMLButtonElement>('.rp-repos tbody tr .rp-repo-btn'))

    act(() => {
      searchInput.value = 'zzz-no-repo'
      searchInput.dispatchEvent(new Event('input', { bubbles: true }))
    })
    await vi.waitFor(() => {
      expect(rowButtons()).toHaveLength(0)
      expect(container.querySelector('[data-testid="repos-empty-filter"]')?.textContent).toContain('조건에 맞는 저장소가 없습니다.')
    })

    const resetBtn = container.querySelector<HTMLButtonElement>('[data-testid="repos-filter-reset"]')!
    expect(resetBtn).not.toBeNull()
    expect(resetBtn.textContent?.trim()).toBe('검색어 지우기')

    resetBtn.focus()
    act(() => {
      resetBtn.click()
    })
    await vi.waitFor(() => {
      expect(searchInput.value).toBe('')
      expect(rowButtons().map(b => b.textContent?.trim())).toEqual(['alpha', 'beta', 'gamma'])
      expect(container.querySelector('[data-testid="repos-empty-filter"]')).toBeNull()
      expect(document.activeElement).toBe(searchInput)
    })
  })

  it('blocks same-tick double-submit on scan and remove and drops post-unmount settlement', async () => {
    let resolveDiscover!: (res: Response) => void
    let resolveRemove!: (res: Response) => void
    let discoverCount = 0
    let removeCount = 0
    const errorSpy = vi.spyOn(console, 'error').mockImplementation(() => {})

    stubServer((url, method) => {
      if (method === 'POST' && url.pathname === '/api/v1/repositories/discover') {
        discoverCount += 1
        return new Promise<Response>((resolve) => { resolveDiscover = resolve })
      }
      if (method === 'DELETE' && url.pathname === '/api/v1/repositories/beta') {
        removeCount += 1
        return new Promise<Response>((resolve) => { resolveRemove = resolve })
      }
      return undefined
    })

    try {
      mount()
      await settled()

      // 1. Same-tick double-click on Scan fires 1 POST /api/v1/repositories/discover
      const scanBtn = buttonNamed('작업 공간 폴더에서 저장소 모두 찾아 등록')!
      act(() => {
        scanBtn.click()
        scanBtn.click()
      })
      await vi.waitFor(() => expect(discoverCount).toBe(1))
      await act(async () => {
        resolveDiscover(jsonResponse({ discovered: 0, registered: 0 }))
        await Promise.resolve()
      })
      await vi.waitFor(() => expect(buttonNamed('작업 공간 폴더에서 저장소 모두 찾아 등록')?.disabled).toBe(false))

      // 2. Same-tick double-click on Remove Confirm fires 1 DELETE /api/v1/repositories/beta
      act(() => { buttonNamed('beta')!.click() })
      await settled()
      act(() => { buttonNamed('등록 해제')!.click() })
      await vi.waitFor(() => expect(buttonNamed('해제 확인')).toBeDefined())
      const confirmBtn = buttonNamed('해제 확인')!
      act(() => {
        confirmBtn.click()
        confirmBtn.click()
      })
      await vi.waitFor(() => expect(removeCount).toBe(1))

      // 3. Unmount while DELETE is pending -> settling emits no toast and no post-unmount error
      const toastsBeforeUnmount = toasts().length
      errorSpy.mockClear()
      render(null, { container })
      await act(async () => {
        resolveRemove(jsonResponse({ id: 'beta', removed: true }))
        await Promise.resolve()
      })
      expect(toasts().length).toBe(toastsBeforeUnmount)
      expect(errorSpy).not.toHaveBeenCalled()
    } finally {
      errorSpy.mockRestore()
    }
  })

  it('consumes linked ?repo=&path=&line=&memo= search targets, selects the matching repo even when switching live, and handles unregistered fallback checkouts', async () => {
    stubServer()
    const onInspect = vi.fn()
    let setLinked!: (next: LinkedRepoLocation | undefined) => void

    function LinkedReposHarness() {
      const [linked, setLinkedState] = useState<LinkedRepoLocation | undefined>({
        repo: 'beta',
        path: 'lib/search/global_search.ml',
        line: '42',
        memo: 'decision',
      })
      setLinked = setLinkedState
      return html`<${ReposTab} title="Git 저장소" linkedLocation=${linked} onInspect=${onInspect} />`
    }

    // 1. Initial mount linked directly to `beta` (second alphabetically after `alpha`): selects `beta` immediately
    renderInShell(html`<${LinkedReposHarness} />`, { container })
    await settled()

    expect(buttonNamed('beta')?.getAttribute('aria-pressed')).toBe('true')
    const callout = container.querySelector('[data-testid="repos-linked-location"]')
    expect(callout).not.toBeNull()
    expect(callout?.textContent).toContain('메모 · 결정')
    expect(callout?.textContent).toContain('beta')
    expect(callout?.textContent).toContain('lib/search/global_search.ml:42')

    // 2. Manual repo click is NOT overridden by the already-applied link
    act(() => { buttonNamed('alpha')!.click() })
    await settled()
    expect(buttonNamed('alpha')?.getAttribute('aria-pressed')).toBe('true')

    // 3. Dismissing hides the callout until a new linkedLocation arrives
    act(() => { container.querySelector<HTMLButtonElement>('[data-testid="repos-linked-location-dismiss"]')?.click() })
    expect(container.querySelector('[data-testid="repos-linked-location"]')).toBeNull()

    // 4. Live re-link to `beta` with a new path re-selects `beta` and re-opens the callout
    act(() => {
      setLinked({ repo: 'beta', path: 'src/router.ts', line: '7' })
    })
    await settled()
    expect(buttonNamed('beta')?.getAttribute('aria-pressed')).toBe('true')
    const nextCallout = container.querySelector('[data-testid="repos-linked-location"]')
    expect(nextCallout).not.toBeNull()
    expect(nextCallout?.textContent).toContain('검색 위치')
    expect(nextCallout?.textContent).toContain('src/router.ts:7')

    // 5. Missing repo ID when registered repos exist shows honest "not found in registered list" note
    act(() => {
      setLinked({ repo: 'deleted-repo', path: 'README.md', line: '1' })
    })
    await settled()
    const missingCallout = container.querySelector('[data-testid="repos-linked-location"]')
    expect(missingCallout).not.toBeNull()
    expect(missingCallout?.textContent).toContain('deleted-repo')
    expect(missingCallout?.textContent).toContain('README.md:1')
    expect(missingCallout?.textContent).toContain('등록된 저장소 목록에서 찾지 못했습니다')

    // 6. Unregistered single-repo host checkout fallback when 0 repos are registered
    stubServer(listAnswers(() => listOf([])))
    await act(async () => { await reposRead.refresh('manual') })
    act(() => {
      setLinked({ repo: 'masc-workspace', path: 'README.md', line: '1' })
    })
    await vi.waitFor(() => {
      const fallbackCallout = container.querySelector('[data-testid="repos-linked-location"]')
      expect(fallbackCallout).not.toBeNull()
      expect(fallbackCallout?.textContent).toContain('masc-workspace')
      expect(fallbackCallout?.textContent).toContain('등록된 저장소 목록에 없는 작업 공간 체크아웃')
    })
  })

  it('deep-links accessible Keepers from repository-activity turn_ref (list + inspect drawer) and surfaces 503 tool_call_store_unavailable honestly', async () => {
    const operatorKeeper = makeRosterKeeper({ name: 'scout', ownership: { kind: 'operator' } })
    const otherPersonKeeper = makeRosterKeeper({
      name: 'someone-personal',
      ownership: { kind: 'person', ownerAccountId: 'other-account' },
    })
    const listing: KeeperListing = {
      rows: [operatorKeeper, otherPersonKeeper],
      observerInstance: null,
      hasCandleProjection: false,
      readOrder: 1,
    }
    await resourceCache.fetch<KeeperListing>(
      keeperRosterSources.listing,
      async () => ok(listing),
      { ttlMs: 60_000, reason: 'manual' },
    )

    let activityMode: 'ok' | '503' = 'ok'
    stubServer((url) => {
      if (url.pathname === '/api/v1/ide/repository-activity') {
        if (activityMode === '503') {
          return jsonResponse(
            { ok: false, code: 'tool_call_store_unavailable', error: 'index unavailable' },
            503,
          )
        }
        return jsonResponse({
          ok: true,
          data: {
            repo_id: 'alpha',
            window_hours: 24,
            incomplete: 0,
            unattributed: 0,
            changes: [
              {
                at: NOW_SEC - 30,
                keeper: 'scout',
                turn: 4,
                turn_ref: 'tr-1#4',
                task_id: null,
                location: { kind: 'repo', repo_id: 'alpha', path: 'lib/a.ml' },
                change: { kind: 'edit', before: 'old', after: 'new' },
                succeeded: true,
              },
              {
                at: NOW_SEC - 60,
                keeper: 'someone-personal',
                turn: 9,
                turn_ref: 'tr-secret#9',
                task_id: null,
                location: { kind: 'repo', repo_id: 'alpha', path: 'lib/a.ml' },
                change: { kind: 'edit', before: 'x', after: 'y' },
                succeeded: true,
              },
            ],
          },
        })
      }
      return undefined
    })

    const inspected: WorkspaceInspectPayload[] = []
    mount(vi.fn((payload: WorkspaceInspectPayload) => inspected.push(payload)))
    await settled()

    const fileToggle = container.querySelector<HTMLButtonElement>('.rp-file-toggle')!
    act(() => { fileToggle.click() })

    // Only Operator Keeper `scout` gets the Causal Waterfall deep-link; `someone-personal` is suppressed
    const links = Array.from(container.querySelectorAll<HTMLAnchorElement>('[data-testid="repo-write-causal-link"]'))
    expect(links).toHaveLength(1)
    expect(links[0]!.getAttribute('href')).toBe('#/keepers/scout/chat?panel=debug&debugTab=causal&turnRef=tr-1%234')

    // Inspect drawer for `scout` also carries the deep-link
    const inspectBtns = Array.from(container.querySelectorAll<HTMLButtonElement>('.rp-write .rp-textbtn'))
      .filter((btn) => btn.textContent?.trim() === '전체 Diff')
    act(() => { inspectBtns[0]!.click() })
    expect(inspected).toHaveLength(1)
    const drawerHost = document.createElement('div')
    render(inspected[0]!.render!(), { container: drawerHost })
    const drawerLink = drawerHost.querySelector<HTMLAnchorElement>('[data-testid="repo-write-causal-link"]')
    expect(drawerLink?.getAttribute('href')).toBe('#/keepers/scout/chat?panel=debug&debugTab=causal&turnRef=tr-1%234')
    render(null, { container: drawerHost })

    // HTTP 503 tool_call_store_unavailable surfaces honestly instead of showing an empty list
    activityMode = '503'
    resourceCache.invalidateTopic('repository_activity')
    await vi.waitFor(() => {
      const alertText = container.querySelector('[role="alert"]')?.textContent ?? ''
      expect(alertText).toContain('도구 호출 색인 저장소')
    })
    expect(container.textContent).toContain('저장소 일시 불가')
    expect(container.textContent).not.toContain('최근 24시간 동안 Keeper가 이 저장소에 쓴 파일이 없습니다.')
  })
})
