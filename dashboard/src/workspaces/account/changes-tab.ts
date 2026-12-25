/**
 * Account → 접근 변경: the access changes of the installation, for an Admin.
 *
 * Wired to `lib/auth/login_change_routes.mli`:
 * - `GET /api/v1/auth/changes?before=<seq>`
 *
 * The server answers from the ring it keeps in memory, newest first. `more` says the ring holds older
 * changes than the last one of the page, so 더 보기 asks again with `before` set to that last `seq`.
 * `older` says the ring let changes go: those are only in the server's authz.jsonl file.
 */

import { html } from '../../lib/html'
import { matchesEveryWord } from '../../lib/match-words'
import { type ReactElement, useCallback, useEffect, useRef, useState } from 'react'
import { RefreshButton } from '../../components/primitives/refresh-button'
import { currentSessionEpoch, isEpochCurrent, sessionEpoch } from '../../core/auth'
import { useUnnamedReads } from '../../core/followed-reads'
import './account-ux.css'
import {
  AccountFilterBar,
  useAccountListNav,
  useAccountSlashSearchFocus,
} from './account-keyboard'
import { ShortId } from '../../components/common/short-id'
import { authorWords, changeRefs, changeWords, formatChangeTime } from './words'
import { listChanges, type ChangeEntry, type ChangesHead } from './wire'

function ChangeRow({ entry, isCursor }: { readonly entry: ChangeEntry; readonly isCursor: boolean }): ReactElement {
  const author = authorWords(entry.author)
  return html`
    <li
      className="ap-acct-row"
      data-change-seq=${entry.seq}
      data-change-kind=${entry.change.kind}
      data-kbd-cursor=${isCursor ? 'true' : undefined}
    >
      <div>
        <div className="ap-acct-row-top">
          <span className="ap-muted mono">${formatChangeTime(entry.atMs)}</span>
          <span>${author.label}</span>
          ${author.id !== null && html`<${ShortId} value=${author.id} what="작성자 ID" />`}
        </div>
        <div className="ap-acct-row-top">
          <span>${changeWords(entry.change)}</span>
          ${changeRefs(entry.change).map((ref) => html`
            <span key=${`${ref.label}:${ref.id}`} className="ap-acct-row-top">
              <span className="ap-muted">${ref.label}</span>
              <${ShortId} value=${ref.id} what=${`${ref.label} ID`} />
            </span>
          `)}
        </div>
      </div>
    </li>
  `
}

export function ChangesTab(): ReactElement {
  const epoch = sessionEpoch.value
  const [changes, setChanges] = useState<readonly ChangeEntry[]>([])
  const changesRef = useRef(changes)
  changesRef.current = changes
  const [head, setHead] = useState<ChangesHead | null>(null)
  const [more, setMore] = useState(false)
  const [older, setOlder] = useState(false)
  const [loading, setLoading] = useState(true)
  const [loadingMore, setLoadingMore] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const [loadedOnce, setLoadedOnce] = useState(false)
  const [query, setQuery] = useState('')
  const mountedRef = useRef(true)
  // One read is live at a time: a new read aborts the one before it, so a page that arrives late is dropped.
  const loadAbortRef = useRef<AbortController | null>(null)
  const sectionRef = useRef<HTMLElement | null>(null)
  const searchInputRef = useRef<HTMLInputElement | null>(null)

  const reload = useCallback(async () => {
    loadAbortRef.current?.abort()
    const ctrl = new AbortController()
    loadAbortRef.current = ctrl
    const startEpoch = currentSessionEpoch()
    setLoading(true)
    setLoadingMore(false)
    setError(null)
    const res = await listChanges(undefined, undefined, ctrl.signal)
    if (!mountedRef.current || ctrl.signal.aborted || !isEpochCurrent(startEpoch)) return
    if (res.ok) {
      const newest = res.value
      // The older pages that are open stay, if the newest page reaches down to them.
      const shown = changesRef.current
      const reached = shown.findIndex((entry) => entry.seq === newest.changes.at(-1)?.seq)
      const below = reached === -1 ? [] : shown.slice(reached + 1)
      setChanges([...newest.changes, ...below])
      setHead(newest.head)
      if (below.length === 0) {
        setMore(newest.more)
        setOlder(newest.older)
      }
      setLoadedOnce(true)
    } else if (res.error.kind !== 'epoch_stale' && res.error.kind !== 'aborted') {
      setError(res.error.message)
    }
    setLoading(false)
  }, [])

  const loadMore = useCallback(async (before: number) => {
    loadAbortRef.current?.abort()
    const ctrl = new AbortController()
    loadAbortRef.current = ctrl
    const startEpoch = currentSessionEpoch()
    setLoadingMore(true)
    setError(null)
    const res = await listChanges(before, undefined, ctrl.signal)
    if (!mountedRef.current || ctrl.signal.aborted || !isEpochCurrent(startEpoch)) return
    if (res.ok) {
      const page = res.value
      setChanges((prev) => {
        const known = new Set(prev.map((entry) => entry.seq))
        return [...prev, ...page.changes.filter((entry) => !known.has(entry.seq))]
      })
      setHead(page.head)
      setMore(page.more)
      setOlder(page.older)
    } else if (res.error.kind !== 'epoch_stale' && res.error.kind !== 'aborted') {
      setError(res.error.message)
    }
    setLoadingMore(false)
  }, [])

  useEffect(() => {
    mountedRef.current = true
    setChanges([])
    setHead(null)
    setMore(false)
    setOlder(false)
    setLoadedOnce(false)
    setLoadingMore(false)
    setError(null)
    void reload()
    return () => {
      mountedRef.current = false
      loadAbortRef.current?.abort()
    }
  }, [reload, epoch])
  useUnnamedReads(() => { void reload() })

  const lastSeq = changes.length === 0 ? null : changes[changes.length - 1]?.seq ?? null
  const filteredChanges = changes.filter((entry) => {
    const author = authorWords(entry.author)
    const refs = changeRefs(entry.change)
    return matchesEveryWord(query, [
      String(entry.seq),
      author.label,
      author.id,
      entry.change.kind,
      changeWords(entry.change),
      ...refs.flatMap((ref) => [ref.label, ref.id]),
    ])
  })

  useAccountSlashSearchFocus(searchInputRef, !loading && changes.length > 0)
  const { cursorKey, clearCursor } = useAccountListNav({
    keys: filteredChanges.map((entry) => String(entry.seq)),
    rowAttr: 'data-change-seq',
    containerRef: sectionRef,
    enabled: !loading && filteredChanges.length > 0,
  })

  useEffect(() => {
    setQuery('')
    clearCursor()
  }, [epoch, clearCursor])

  return html`
    <section ref=${sectionRef} className="ap-card" data-testid="account-changes-tab">
      <header className="ap-card-head">
        <div>
          <h2 className="ap-card-title">접근 변경 (${changes.length})</h2>
          <p className="ap-card-sub">
            관리자 전용 화면입니다. 접근 변경 기록을 최신순으로 표시합니다.
          </p>
        </div>
        <${RefreshButton} onRefresh=${reload} />
      </header>

      ${error && html`<div className="ap-inline-alert ap-inline-alert--err" role="alert">${error}</div>`}

      ${!loading && changes.length > 0 && html`
        <${AccountFilterBar}
          inputRef=${searchInputRef}
          value=${query}
          onChange=${setQuery}
          shown=${filteredChanges.length}
          total=${changes.length}
          label="접근 변경 필터"
          placeholder="접근 변경 필터 (작성자, 변경 내용, ID)"
          testId="changes-filter-bar"
        />
        <p className="ap-acct-filter-hint">J / K 이동 · / 필터</p>
      `}

      ${loading
        ? html`<p className="ap-muted">접근 변경을 불러오는 중…</p>`
        : changes.length === 0
          ? (error || !loadedOnce ? null : html`<p className="ap-muted">접근을 바꾼 기록이 아직 없습니다.</p>`)
          : filteredChanges.length === 0
            ? html`<p className="ap-muted">검색 조건에 맞는 접근 변경이 없습니다.</p>`
            : html`
              <ul className="ap-acct-list">
                ${filteredChanges.map((entry) => html`<${ChangeRow} key=${entry.seq} entry=${entry} isCursor=${cursorKey === String(entry.seq)} />`)}
              </ul>
            `}

      ${!loading && more && lastSeq !== null && html`
        <button
          type="button"
          className="btn-ghost"
          data-action="load-more"
          disabled=${loadingMore}
          onClick=${() => { void loadMore(lastSeq) }}
        >
          ${loadingMore ? '불러오는 중…' : '더 보기'}
        </button>
      `}
      ${!loading && older && !more && html`
        <p className="ap-muted" data-testid="account-changes-older">이보다 오래된 기록은 서버의 authz.jsonl 에 있습니다</p>
      `}
      ${!loading && head !== null && html`
        <p className="ap-muted mono" data-testid="account-changes-head">기록 머리 #${head.seq} · ${head.hash}</p>
      `}
    </section>
  `
}
