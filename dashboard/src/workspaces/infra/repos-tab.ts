/**
 * Infra L1 Tab 2: Repos
 *
 * The registered repositories as a table, and below it the one that is
 * selected: its clone, its open pull requests, and what Keepers wrote in it.
 * The reads are in `repos-reads.ts`; the selected repository is `RepoDetail`.
 *
 * - POST /api/v1/repositories        register
 * - POST /api/v1/repositories/<id>/sync
 */

import { html } from '../../lib/html'
import { isDismissEscape, isEditableTarget, isImeComposing } from '../../lib/keyboard'
import { useShortcutSearchTarget } from '../../lib/shortcut-search'
import { useEffect, useMemo, useRef, useState, type KeyboardEvent as ReactKeyboardEvent, type SyntheticEvent } from 'react'

const KBD_INTERACTIVE_ENTER_SELECTOR =
  'button, a, input, select, textarea, summary, [role="button"], [role="tab"], [role="radio"], [role="menuitem"], [role="option"]'
const KBD_NAV_CONTAINER_SELECTOR =
  '[role="tablist"], [role="menu"], [role="listbox"], [role="radiogroup"], [role="dialog"], dialog[open], [aria-modal="true"]'

function listNavDelta(event: KeyboardEvent): -1 | 1 | 'home' | 'end' | 'enter' | null {
  if (event.defaultPrevented || isImeComposing(event)) return null
  if (event.altKey || event.ctrlKey || event.metaKey || event.shiftKey) return null
  if (isEditableTarget(event.target)) return null
  if (typeof document !== 'undefined' && document.querySelector('[role="dialog"][aria-modal="true"], dialog[open]')) {
    return null
  }
  if (event.target instanceof Element && event.target.closest(KBD_NAV_CONTAINER_SELECTOR)) return null
  if (event.code === 'KeyJ' || event.key === 'ArrowDown') return 1
  if (event.code === 'KeyK' || event.key === 'ArrowUp') return -1
  if (event.key === 'Home') return 'home'
  if (event.key === 'End') return 'end'
  if (event.key === 'Enter') {
    if (event.target instanceof Element && event.target.closest(KBD_INTERACTIVE_ENTER_SELECTOR)) return null
    return 'enter'
  }
  return null
}
import {
  decodeRepositoryAdvance,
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

export function ReposTab(props: WorkspaceViewProps) {
  const session = authSession.value
  const readable = canReadRepos(session)
  const admin = canAdminRepos(session)
  const reposObs = resourceCache.observe<readonly InfraRepository[]>(REPOS_KEY).value
  const pullsObs = resourceCache.observe<PullsSnapshot>(PULLS_KEY).value
  const [selectedRepoId, setSelectedRepoId] = useState<string | null>(null)
  const [query, setQuery] = useState('')
  const [showAddForm, setShowAddForm] = useState(false)
  const rootRef = useRef<HTMLDivElement>(null)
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
      ...(selectedRepo !== null ? [loadGit(selectedRepo.id, 'manual'), loadActivity(selectedRepo.id, 'manual')] : []),
    ])
  }

  const handleAdded = async (name: string) => {
    const startEpoch = currentSessionEpoch()
    pushShellToast(`저장소 '${name}' 등록 완료.`, 'success')
    setShowAddForm(false)
    void loadPulls('manual')
    const list = await loadRepos('manual')
    if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
    const created = list.kind === 'value' ? list.data.find((repo) => repo.name === name) : undefined
    if (created) setSelectedRepoId(created.id)
  }

  const handleScan = async () => {
    if (!canAdminRepos(authSession.peek()) || scanning) return
    const startEpoch = currentSessionEpoch()
    setScanning(true)
    try {
      const discovered = await discoverRepositories()
      if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
      await Promise.all([loadRepos('manual'), loadPulls('manual')])
      if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
      pushShellToast(`작업공간 스캔 완료 (${discovered.length}개 저장소 신규 등록).`, 'success')
    } catch (err) {
      if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
      const msg = err instanceof Error ? err.message : '작업공간 스캔 실패'
      pushShellToast(`작업공간 스캔 실패: ${msg}`, 'error')
    } finally {
      if (mountedRef.current) setScanning(false)
    }
  }

  const handleRemove = async (repo: InfraRepository) => {
    if (!canAdminRepos(authSession.peek()) || removingId !== null) return
    const startEpoch = currentSessionEpoch()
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
    } catch (err) {
      if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
      const msg = err instanceof Error ? err.message : '등록 해제 실패'
      pushShellToast(`등록 해제 실패: ${msg}`, 'error')
    } finally {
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

  const readKeys = [
    REPOS_KEY,
    PULLS_KEY,
    ...(selectedRepo !== null ? [gitKey(selectedRepo.id)] : []),
    ...(selectedRepo !== null && admin ? [activityKey(selectedRepo.id)] : []),
  ]

  const title = html`
    <div>
      <h1>저장소</h1>
    </div>
  `

  if (!readable) {
    return html`
      <div className="ov" data-testid="infra-repos-tab">
        <header className="ov-head">${title}</header>
        <div className="rp-empty" data-testid="infra-repos-mode-notice" role="status">
          저장소 목록(<span className="mono">/api/v1/repositories</span>)을 조회하려면 워크스페이스 멤버(Worker 또는 Admin) 권한이 필요합니다.
        </div>
      </div>
    `
  }

  return html`
    <div ref=${rootRef} className="ov" data-testid="infra-repos-tab">
      <header className="ov-head">
        ${title}
        <div className="rp-head-actions">
          <${OldestRead} keys=${readKeys} />
          <${RefreshButton} onRefresh=${refreshAll} />
          ${admin && html`
            <button type="button" className="btn-ghost" disabled=${scanning} onClick=${() => void handleScan()}>
              ${scanning ? '스캔 중…' : '작업공간 스캔'}
            </button>
            <button type="button" className="btn-ghost" aria-expanded=${showAddForm} onClick=${() => setShowAddForm((v) => !v)}>
              ${showAddForm ? '추가 취소' : '저장소 추가'}
            </button>
          `}
        </div>
      </header>

      ${admin && showAddForm && html`<${RepoAddForm} onAdded=${(name: string) => void handleAdded(name)} />`}

      ${reposObs.kind === 'loading' && html`<${WaitLine} what="저장소 목록" />`}
      ${reposObs.kind === 'failed' && html`
        <${FailLine} what="저장소 목록" message=${reposObs.error.message} onRetry=${() => void loadRepos('manual')} />
      `}
      ${(reposObs.kind === 'absent' || reposObs.kind === 'unreported') && html`
        <div className="rp-empty">서버가 저장소 목록을 보내지 않았습니다.</div>
      `}
      ${reposObs.kind === 'value' && repos.length === 0 && html`
        <div className="rp-empty">등록된 저장소가 없습니다.</div>
      `}

      ${repos.length > 0 && html`
        <div style=${{ display: 'flex', alignItems: 'center', gap: 'var(--sp-2)', marginBottom: 'var(--sp-2)' }}>
          <input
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
          ? html`<div className="rp-empty">조건에 맞는 저장소가 없습니다.</div>`
          : html`
            <div ref=${tableWrapRef}>
              <${RepoTable} repos=${filteredRepos} pulls=${pullsObs} selectedId=${selectedRepo?.id ?? null} onSelect=${setSelectedRepoId} />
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
          onInspect=${props.onInspect}
        />
      `}
    </div>
  `
}
