/**
 * Settings: Git repositories
 *
 * The registered repositories as a table, and below it the one that is
 * selected: its clone, its open pull requests, and what Keepers wrote in it.
 * The reads are in `repos-reads.ts`; the selected repository is `RepoDetail`.
 *
 * - POST /api/v1/repositories        register
 * - POST /api/v1/repositories/<id>/sync
 */

import { ApiRequestError } from '../../api/core'
import { html } from '../../lib/html'
import { isDismissEscape } from '../../lib/keyboard'
import { listNavDelta as sharedListNavDelta } from '../../lib/list-keyboard-shortcuts'
import { useShortcutSearchTarget } from '../../lib/shortcut-search'
import { useEffect, useMemo, useRef, useState, type KeyboardEvent as ReactKeyboardEvent, type ReactNode, type SyntheticEvent } from 'react'

function listNavDelta(event: KeyboardEvent): -1 | 1 | 'home' | 'end' | 'enter' | null {
  return sharedListNavDelta(event, { homeEnd: 'always', acceptLowercaseJK: false })
}
import {
  decodeRepositoryAdvance,
  type RegisteredRepository,
  discoverRepositories,
  removeRepository,
  repositoryAdvanceSummary,
} from '../../api/repositories'
import { RefreshButton } from '../../components/primitives'
import { apiMutate, authSession, currentSessionEpoch, isEpochCurrent, resourceCache } from '../../core'
import { pushShellToast } from '../../shell/shell-state'
import { RepoDetail, type UnfinishedSync } from './repos-detail'
import { RepoAddForm, RepoTable } from './repos-list'
import { firstByName, type Fact } from './repos-model'
import type { PullsSnapshot } from './repos-pulls-model'
import {
  PULLS_KEY,
  REPOS_KEY,
  activityKey,
  canAdminRepos,
  canReadRepos,
  gitKey,
  loadActivity,
  loadGit,
  loadPulls,
  loadRepos,
  useRefetchWhenStale,
} from './repos-reads'
import { Ago, FailLine, WaitLine } from './repos-sections'
import type { InfraRepository, WorkspaceViewProps } from './types'
import './infra.css'
import './repos-lists.css'

function isRepositoryRefusal(error: unknown): error is ApiRequestError & { status: number } {
  return error instanceof ApiRequestError && error.status !== undefined
    && error.status >= 400 && error.status < 500 && error.status !== 408
}

const MS_PER_SECOND = 1000
const NO_REPOS: readonly InfraRepository[] = []

/** When the oldest reading on screen was taken. One refresh re-reads them all. */
function OldestRead(props: { readonly keys: readonly string[] }) {
  let oldestMs: number | null = null
  for (const key of props.keys) {
    const observed = resourceCache.observe<unknown>(key).value
    if (observed.kind === 'value' && (oldestMs === null || observed.updatedAt < oldestMs)) oldestMs = observed.updatedAt
  }
  return oldestMs === null ? null : html`<${Ago} atSec=${oldestMs / MS_PER_SECOND} what="조회" />`
}

interface ReposTabProps {
  /** The heading of the settings page. The actions sit beside it. */
  readonly title: ReactNode
  /** What the page adds beside them for the settings under the list, and how it reads those again. */
  readonly actions?: ReactNode
  readonly onRefresh?: () => Promise<unknown>
  readonly onInspect: WorkspaceViewProps['onInspect']
}

export function ReposTab({ title, actions, onRefresh, onInspect }: ReposTabProps) {
  const session = authSession.value
  const readable = canReadRepos(session)
  const admin = canAdminRepos(session)
  const reposObs = resourceCache.observe<readonly InfraRepository[]>(REPOS_KEY).value
  const pullsObs = resourceCache.observe<PullsSnapshot>(PULLS_KEY).value
  const [selectedRepoId, setSelectedRepoId] = useState<string | null>(null)
  const selectionRevision = useRef(0)
  const selectRepo = (id: string) => {
    selectionRevision.current += 1
    setSelectedRepoId(id)
  }
  const [query, setQuery] = useState('')
  const [showAddForm, setShowAddForm] = useState(false)
  const rootRef = useRef<HTMLDivElement>(null)
  const searchInputRef = useRef<HTMLInputElement>(null)
  useShortcutSearchTarget(rootRef)
  const tableWrapRef = useRef<HTMLDivElement>(null)
  const kbdCursorRef = useRef<number | null>(null)
  const [scanning, setScanning] = useState(false)
  const [removingId, setRemovingId] = useState<string | null>(null)
  const [syncing, setSyncing] = useState<ReadonlySet<string>>(new Set())
  const [unfinishedSyncs, setUnfinishedSyncs] = useState<Readonly<Record<string, UnfinishedSync>>>({})
  // The app mounts a workspace anew for each session (`app.ts` keys it on the
  // session epoch), so an answer that arrives after the tab is gone, or for a
  // session that ended, has nothing here to tell.
  const mountedRef = useRef(true)
  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
    }
  }, [])

  const repos = reposObs.kind === 'value' ? reposObs.data : NO_REPOS
  const filteredRepos = useMemo(() => {
    const needle = query.trim().toLowerCase()
    if (needle === '') return repos
    return repos.filter((repo) =>
      repo.name.toLowerCase().includes(needle)
      || repo.id.toLowerCase().includes(needle)
      || (repo.local_path?.toLowerCase().includes(needle) ?? false))
  }, [repos, query])
  const selectedRepo = repos.find((repo) => repo.id === selectedRepoId) ?? firstByName(repos)
  const scanningRef = useRef(false)
  const removingRef = useRef(false)
  const syncingRef = useRef<Set<string>>(new Set())

  useEffect(() => {
    if (!readable) return
    const onKeyDown = (event: KeyboardEvent) => {
      const action = listNavDelta(event)
      if (action === null) return
      const rowBtns = Array.from(
        tableWrapRef.current?.querySelectorAll<HTMLButtonElement>('.rp-repos tbody tr .rp-repo-btn') ?? [],
      )
      if (rowBtns.length === 0) return
      const activeIdx = document.activeElement instanceof HTMLButtonElement
        ? rowBtns.indexOf(document.activeElement)
        : -1
      const pressedIdx = rowBtns.findIndex((btn) => btn.getAttribute('aria-pressed') === 'true')
      const currentIdx = activeIdx >= 0
        ? activeIdx
        : kbdCursorRef.current !== null && kbdCursorRef.current >= 0 && kbdCursorRef.current < rowBtns.length
          ? kbdCursorRef.current
          : pressedIdx
      if (action === 'enter') {
        const targetIdx = currentIdx >= 0 ? currentIdx : 0
        const btn = rowBtns[targetIdx]
        if (!btn) return
        event.preventDefault()
        kbdCursorRef.current = targetIdx
        btn.click()
        return
      }
      const nextIdx = action === 'home'
        ? 0
        : action === 'end'
          ? rowBtns.length - 1
          : currentIdx < 0
            ? 0
            : Math.max(0, Math.min(rowBtns.length - 1, currentIdx + action))
      event.preventDefault()
      kbdCursorRef.current = nextIdx
      rowBtns.forEach((btn, idx) => {
        if (idx === nextIdx) btn.setAttribute('data-kbd-cursor', 'true')
        else btn.removeAttribute('data-kbd-cursor')
      })
      const target = rowBtns[nextIdx]
      if (target) {
        target.scrollIntoView?.({ block: 'nearest' })
        target.focus()
      }
    }
    window.addEventListener('keydown', onKeyDown)
    return () => window.removeEventListener('keydown', onKeyDown)
  }, [readable])
  // The default is pinned once it is shown, so a repository that later sorts
  // ahead of it does not take the detail away.
  useEffect(() => {
    if (selectedRepo !== null && selectedRepo.id !== selectedRepoId) {
      setSelectedRepoId(selectedRepo.id)
    }
  }, [selectedRepo, selectedRepoId])

  // The loaders send nothing for a session that may not read.
  useEffect(() => {
    void loadRepos('mount')
    void loadPulls('mount')
  }, [readable])

  // Every status write, a clone's start and end included, announces
  // `repositories` on the observer stream, which makes these reads stale.
  useRefetchWhenStale(reposObs, () => void loadRepos('mount'))
  useRefetchWhenStale(pullsObs, () => void loadPulls('mount'))

  const refreshAll = async () => {
    await Promise.all([
      loadRepos('manual'),
      loadPulls('manual'),
      onRefresh?.(),
      ...(selectedRepo !== null ? [loadGit(selectedRepo.id, 'manual'), loadActivity(selectedRepo.id, 'manual')] : []),
    ])
  }

  const handleAdded = async ({ name, id }: RegisteredRepository) => {
    const startEpoch = currentSessionEpoch()
    const revision = ++selectionRevision.current
    pushShellToast(`저장소 '${name}' 등록 완료.`, 'success')
    setShowAddForm(false)
    void loadPulls('manual')
    const list = await loadRepos('manual')
    if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
    if (revision === selectionRevision.current && list.kind === 'value' && list.data.some((repo) => repo.id === id)) {
      setSelectedRepoId(id)
    }
  }

  const handleScan = async () => {
    if (!canAdminRepos(authSession.peek()) || scanningRef.current || scanning) return
    const startEpoch = currentSessionEpoch()
    scanningRef.current = true
    setScanning(true)
    try {
      const registered = await discoverRepositories()
      if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
      await Promise.all([loadRepos('manual'), loadPulls('manual')])
      if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
      pushShellToast(registered > 0 ? `작업 공간에서 저장소 ${registered}개를 찾아 등록했습니다.` : '작업 공간에 새로 등록할 저장소가 없습니다.', 'success')
    } catch (error) {
      if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
      if (isRepositoryRefusal(error)) {
        pushShellToast(`저장소 검색 실패 · ${error.status} · ${error.detail ?? error.message}`, 'error')
        return
      }
      void loadRepos('manual')
      pushShellToast('저장소 검색과 등록 결과를 확인하지 못했습니다. 목록을 확인하세요.', 'error')
    } finally {
      scanningRef.current = false
      if (mountedRef.current) setScanning(false)
    }
  }

  const handleRemove = async (repo: InfraRepository) => {
    if (!canAdminRepos(authSession.peek()) || removingRef.current || removingId !== null) return
    const startEpoch = currentSessionEpoch()
    removingRef.current = true
    setRemovingId(repo.id)
    try {
      await removeRepository(repo.id)
      if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
      setSelectedRepoId((cur) => (cur === repo.id ? null : cur))
      resourceCache.invalidateKey(gitKey(repo.id))
      resourceCache.invalidateKey(activityKey(repo.id))
      await Promise.all([loadRepos('manual'), loadPulls('manual')])
      if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
      pushShellToast(`저장소 '${repo.name}' 등록을 해제했습니다.`, 'success')
    } catch (error) {
      if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
      if (isRepositoryRefusal(error)) {
        if (error.status === 404 || error.status === 409) void loadRepos('manual')
        pushShellToast(`저장소 등록 해제 실패 · ${error.status} · ${error.detail ?? error.message}`, 'error')
        return
      }
      void loadRepos('manual')
      pushShellToast('등록 해제 결과를 확인하지 못했습니다. 목록을 확인하세요.', 'error')
    } finally {
      removingRef.current = false
      if (mountedRef.current) setRemovingId(null)
    }
  }

  const handleSync = async (repo: InfraRepository) => {
    if (!canAdminRepos(authSession.peek()) || syncingRef.current.has(repo.id)) return
    const startEpoch = currentSessionEpoch()
    syncingRef.current.add(repo.id)
    setSyncing((prev) => new Set(prev).add(repo.id))
    try {
      const res = await apiMutate(
        'POST',
        `/api/v1/repositories/${encodeURIComponent(repo.id)}/sync`,
        {},
        { decode: (raw: unknown) => decodeRepositoryAdvance(raw, repo.id) },
      )
      if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
      const atSec = Date.now() / MS_PER_SECOND
      // A sync that did what was asked says so in a toast and leaves the page as
      // it is. One that left the working tree alone, or failed, stays beside the
      // repository until its next sync answers.
      let done: string | null = null
      let unfinished: Fact | null = null
      if (!res.ok) {
        unfinished = { text: `동기화 실패: ${res.error.message}`, tone: 'bad' }
      } else {
        const summary = repositoryAdvanceSummary(res.value)
        if (summary.tone === 'success') done = `${repo.name} 동기화 완료. ${summary.message}`
        else unfinished = { text: summary.message, tone: 'warn' }
      }
      // The row is read before the result shows, so the result and the status
      // the sync left behind appear together.
      await loadRepos('manual')
      if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
      setUnfinishedSyncs(({ [repo.id]: _previous, ...rest }) => (
        unfinished === null ? rest : { ...rest, [repo.id]: { fact: unfinished, atSec } }
      ))
      if (done !== null) pushShellToast(done, 'success')
      // What was read about the clone before the sync is out of date, whether or
      // not this repository is the one on screen.
      resourceCache.invalidateKey(gitKey(repo.id))
      resourceCache.invalidateKey(activityKey(repo.id))
    } finally {
      syncingRef.current.delete(repo.id)
      if (mountedRef.current) {
        setSyncing((prev) => {
          const next = new Set(prev)
          next.delete(repo.id)
          return next
        })
      }
    }
  }

  // The first repository is what the page is for, so its form stands open. A read that fails later leaves it, with
  // what is typed in it, until a read lists a repository.
  const [none, setNone] = useState(false)
  const listsNone = reposObs.kind === 'value' ? repos.length === 0 : none
  if (listsNone !== none) setNone(listsNone)
  const readKeys = [
    REPOS_KEY,
    PULLS_KEY,
    ...(selectedRepo !== null ? [gitKey(selectedRepo.id)] : []),
    ...(selectedRepo !== null && admin ? [activityKey(selectedRepo.id)] : []),
  ]

  if (!readable) {
    return html`
      <div className="ap-tab-body" data-testid="settings-repositories">
        <header className="set-page-head">${title}</header>
        <div className="rp-empty" data-testid="infra-repos-mode-notice" role="status">
          저장소 목록을 조회하려면 작업 공간 구성원(Worker 또는 Admin) 권한이 필요합니다.
        </div>
      </div>
    `
  }

  return html`
    <div ref=${rootRef} className="ap-tab-body" data-testid="settings-repositories">
      <header className="set-page-head">
        ${title}
        <div className="rp-head-actions">
          <${OldestRead} keys=${readKeys} />
          ${actions}
          <${RefreshButton} onRefresh=${refreshAll} />
          ${admin && html`
            <button type="button" className="btn-ghost" disabled=${scanning} onClick=${() => void handleScan()}>
              ${scanning ? '찾는 중…' : '작업 공간 폴더에서 저장소 모두 찾아 등록'}
            </button>
            ${!none && html`
              <button type="button" className=${showAddForm ? 'btn-ghost' : 'btn-primary'} aria-expanded=${showAddForm} onClick=${() => setShowAddForm((v) => !v)}>
                ${showAddForm ? '추가 취소' : '저장소 추가'}
              </button>
            `}
          `}
        </div>
      </header>

      ${reposObs.kind === 'value' && none && html`<div className="rp-empty">등록된 저장소가 없습니다.</div>`}
      ${admin && (none || showAddForm) && html`<${RepoAddForm}
        onAdded=${(repo: RegisteredRepository) => void handleAdded(repo)}
        onUnconfirmed=${() => {
          setShowAddForm(true)
          void loadRepos('manual')
        }}
      />`}

      ${reposObs.kind === 'loading' && html`<${WaitLine} what="저장소 목록" />`}
      ${reposObs.kind === 'failed' && html`
        <${FailLine} what="저장소 목록" message=${reposObs.error.message} onRetry=${() => void loadRepos('manual')} />
      `}
      ${(reposObs.kind === 'absent' || reposObs.kind === 'unreported') && html`
        <div className="rp-empty">서버가 저장소 목록을 보내지 않았습니다.</div>
      `}

      ${repos.length > 0 && html`
        <div style=${{ display: 'flex', alignItems: 'center', gap: 'var(--sp-2)', marginBottom: 'var(--sp-2)' }}>
          <input
            ref=${searchInputRef}
            type="search"
            className="ap-input"
            data-shortcut-search="true"
            aria-label="저장소 검색"
            placeholder="저장소 이름 / 경로 검색…"
            value=${query}
            onInput=${(e: SyntheticEvent) => {
              kbdCursorRef.current = null
              setQuery((e.currentTarget as HTMLInputElement).value)
            }}
            onKeyDown=${(e: ReactKeyboardEvent<HTMLInputElement>) => {
              if (!isDismissEscape(e)) return
              e.preventDefault()
              e.stopPropagation()
              if (query !== '') {
                kbdCursorRef.current = null
                setQuery('')
              } else {
                e.currentTarget.blur()
              }
            }}
            style=${{ flex: '0 1 20rem', minWidth: 0 }}
          />
          ${query.trim() !== '' && html`
            <span className="rp-plain">${filteredRepos.length} / ${repos.length}</span>
          `}
        </div>
        ${filteredRepos.length === 0
          ? html`
            <div
              className="rp-empty"
              data-testid="repos-empty-filter"
              style=${{ display: 'flex', flexWrap: 'wrap', alignItems: 'center', justifyContent: 'space-between', gap: 'var(--sp-2)' }}
            >
              <span>조건에 맞는 저장소가 없습니다.</span>
              <button
                type="button"
                className="btn-ghost btn-compact"
                data-testid="repos-filter-reset"
                onClick=${() => {
                  kbdCursorRef.current = null
                  setQuery('')
                  queueMicrotask(() => {
                    if (searchInputRef.current?.isConnected) searchInputRef.current.focus()
                  })
                }}
              >
                검색어 지우기
              </button>
            </div>
          `
          : html`
            <div ref=${tableWrapRef}>
              <${RepoTable} repos=${filteredRepos} pulls=${pullsObs} selectedId=${selectedRepo?.id ?? null} onSelect=${selectRepo} />
            </div>
          `}
      `}

      ${selectedRepo !== null && html`
        <${RepoDetail}
          key=${selectedRepo.id}
          repo=${selectedRepo}
          pulls=${pullsObs}
          canAdmin=${admin}
          syncing=${syncing.has(selectedRepo.id)}
          removing=${removingId !== null}
          unfinishedSync=${unfinishedSyncs[selectedRepo.id]}
          onSync=${() => void handleSync(selectedRepo)}
          onRemove=${() => void handleRemove(selectedRepo)}
          onInspect=${onInspect}
        />
      `}
    </div>
  `
}
