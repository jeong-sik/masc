/**
 * Live Keeper Code & Diff Side Panel (docked beside Keeper Chat).
 *
 * - RBAC fail-closed: only Admin or the owner of a personal Keeper can read
 *   git changes and workspace files (0 fetches when unauthorized).
 * - Reuses `ChangedFilesPanel`, `FileChangeView`, and `HighlightedCodeBlock`.
 * - Subscribes to Observer SSE frames (`keeper_runtime_trace` / `keeper_turns`
 *   scoped to this Keeper, plus `keeper_turn_succeeded` / `keeper_turn_changed`,
 *   reconnect, and resync) with 350ms trailing debounce + monotonic refresh seq
 *   + session epoch guard, invalidating ONLY this Keeper's active cache keys so
 *   `resourceCache` retains `kind: 'value'` (zero DOM unmount / scroll loss).
 * - Supports one-click `Ide_memo` steer into the live Keeper Chat composer
 *   draft without touching `keeper-chat-composer.ts` or `keeper-chat-draft.ts`.
 */

import { Suspense, useCallback, useEffect, useMemo, useRef, useState, type MouseEvent as ReactMouseEvent } from 'react'
import { ErrorBoundary } from '../../components/common/error-boundary'
import { HighlightedCodeBlock, type CodeLineSelection } from '../../components/common/rich-code-preview'
import { languageTagOfPath } from '../../components/common/source-payload'
import type { DiffLineSelection } from '../../components/common/unified-diff'
import {
  authSession,
  canAccessAdmin,
  currentSessionEpoch,
  isEpochCurrent,
  observerConnected,
  RETAINED_VALUE_NOTE,
  resourceCache,
  sessionEpoch,
  subscribeObserverFrames,
  subscribeObserverReconnect,
  subscribeObserverResync,
  type AuthSession,
  type Observed,
} from '../../core'
import { html } from '../../lib/html'
import {
  appendMemoSteerDraft,
  extractDiffIdeMemos,
  extractIdeMemos,
  formatCodeLineSteerDraft,
  formatDiffLineSteerDraft,
  formatMemoSteerDraft,
  indexDiffIdeMemos,
  indexLineIdeMemos,
  type DiffAnchor,
  type DiffIdeMemo,
  type IdeMemo,
} from '../../lib/ide-memo'
import { createPreloadableLazy } from '../../lib/lazy-component'
import { isRecord } from '../../lib/type-guards'
import { currentRoute, keeperTabAddress, navigate } from '../../routes/router'
import { isPersonKeeperOwner } from './keeper-access'
import { ChangedFilesPanel } from './keeper-changed-files'
import {
  folderChangesKey,
  loadFolderChanges,
  loadWorkFolders,
  workFoldersKey,
  type FolderChanges,
  type WorkFolders,
} from './keeper-changed-files-api'
import { keeperChatDraft, keeperChatDraftScope, typeMessage } from './keeper-chat-draft'
import { FileChangeView } from './keeper-file-history'
import {
  changeKey,
  loadFileChange,
  newFileChange,
  type FileChange,
  type FileComparison,
} from './keeper-file-history-api'
import {
  FILE_ABSENT_TEXT,
  fileFailureText,
  fileKey,
  loadFile,
  type FilesFileRead,
} from './keeper-files-api'
import { keeperEvent } from './keeper-observer-events'
import type { KeeperSymbolGrepDrawerProps } from './keeper-symbol-grep-drawer'
import type { KeeperOwnership, KeeperRosterItem } from './types'
import './keeper-code-side-panel.css'

const symbolGrepDrawer = createPreloadableLazy<KeeperSymbolGrepDrawerProps>(
  async () => (await import('./keeper-symbol-grep-drawer')).KeeperSymbolGrepDrawer,
)

const REFRESH_DEBOUNCE_MS = 350

type CodePanelViewMode = 'diff' | 'source'

export interface KeeperCodeSidePanelProps {
  readonly keeper: KeeperRosterItem
  readonly onClose?: () => void
  readonly onFocusComposer: () => void
  /** Docked inside a workbench slot (omits outer aside border and redundant close button). */
  readonly embedded?: boolean
  /**
   * When false (secondary workbench slot in `shared_snapshot` or paused mode),
   * skips automatic Observer-triggered background refetches and exposes a manual
   * refresh control instead. Defaults to `true`.
   */
  readonly liveSync?: boolean
}

function canAccessKeeperCodePanel(
  ownership: KeeperOwnership | undefined,
  session: AuthSession,
): boolean {
  if (!ownership || ownership.kind === 'unknown') return false
  return canAccessAdmin(session) || isPersonKeeperOwner(ownership, session)
}

/**
 * Whether an Observer SSE frame indicates tool or turn activity for `keeperName`
 * that may have modified files or git state in this Keeper's workspace.
 */
export function isKeeperCodeRefreshFrame(data: unknown, keeperName: string): boolean {
  const direct = keeperEvent(data)
  if (direct !== null && direct.keeper === keeperName) {
    return direct.type === 'keeper_turn_succeeded' || direct.type === 'keeper_turn_changed'
  }
  if (!isRecord(data) || data.type !== 'workspace_dataset_changed') return false
  if (data.dataset !== 'dashboard_observation') return false
  if (data.topic !== 'keeper_runtime_trace' && data.topic !== 'keeper_turns') return false
  if (Array.isArray(data.scope) && data.scope[0] === 'keeper' && typeof data.scope[1] === 'string') {
    return data.scope[1] === keeperName
  }
  if (typeof data.keeper === 'string') {
    return data.keeper === keeperName
  }
  return false
}

function observedCodeChange(
  keeperName: string,
  path: string,
  comparison: FileComparison,
  file: Observed<FilesFileRead>,
): Observed<FileChange> {
  if (comparison.kind !== 'new_file') {
    return resourceCache.observeKeepingLastValue<FileChange>(changeKey(keeperName, path, comparison)).value
  }
  return file.kind === 'value' ? { ...file, data: newFileChange(file.data.content, file.data.revision) } : file
}

function hasRetainedRefreshError(obs: Observed<unknown> | null | undefined): boolean {
  return obs?.kind === 'value' && obs.refreshError !== undefined
}

function hasHardReadFailure(obs: Observed<unknown> | null | undefined): boolean {
  return obs?.kind === 'failed'
}

export function KeeperCodeSidePanel(props: KeeperCodeSidePanelProps) {
  const session = authSession.value
  const epoch = sessionEpoch.value
  if (!canAccessKeeperCodePanel(props.keeper.ownership, session)) {
    const unknownOwnership = !props.keeper.ownership || props.keeper.ownership.kind === 'unknown'
    if (props.embedded) {
      return html`
        <div className="kp-code-panel kp-code-panel-embedded" data-testid="keeper-code-panel-locked">
          <div className="kp-empty" role="status">
            ${unknownOwnership
              ? 'Keeper 소유권을 확인할 수 없어 코드와 변경 내역 조회가 차단되었습니다.'
              : '이 Keeper의 코드와 변경 내역은 Keeper 소유자와 관리자만 볼 수 있습니다.'}
          </div>
        </div>
      `
    }
    return html`
      <aside className="kp-companion kp-code-panel" aria-label="코드 · 변경 사이드 패널" data-testid="keeper-code-panel-locked">
        <div className="kp-companion-head">
          <span className="kp-roster-name">코드 · 변경</span>
          ${props.onClose && html`<button type="button" className="btn-ghost" onClick=${props.onClose}>닫기</button>`}
        </div>
        <div className="kp-companion-body">
          <div className="kp-empty" role="status">
            ${unknownOwnership
              ? 'Keeper 소유권을 확인할 수 없어 코드와 변경 내역 조회가 차단되었습니다.'
              : '이 Keeper의 코드와 변경 내역은 Keeper 소유자와 관리자만 볼 수 있습니다.'}
          </div>
        </div>
      </aside>
    `
  }
  return html`<${KeeperCodeSidePanelView} key=${JSON.stringify([epoch, props.keeper.name])} ...${props} />`
}

interface PanelSelectedFile {
  readonly path: string
  readonly comparison: FileComparison | null
}

function KeeperCodeSidePanelView(props: KeeperCodeSidePanelProps) {
  const { keeper, onClose, onFocusComposer, embedded = false, liveSync = true } = props
  const keeperName = keeper.name
  const [selected, setSelected] = useState<PanelSelectedFile | null>(null)
  const [highlightLine, setHighlightLine] = useState<number | null>(null)
  const [viewMode, setViewMode] = useState<CodePanelViewMode>('diff')
  const [searchOpen, setSearchOpen] = useState(false)
  const [refreshing, setRefreshing] = useState(false)

  const mountedRef = useRef(true)
  const searchToggleRef = useRef<HTMLButtonElement>(null)
  const prevLiveSyncRef = useRef(liveSync)
  const refreshSeqRef = useRef(0)
  const refreshTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null)
  const selectedRef = useRef<PanelSelectedFile | null>(selected)
  const viewModeRef = useRef<CodePanelViewMode>(viewMode)
  const ownershipRef = useRef<KeeperOwnership | undefined>(keeper.ownership)
  selectedRef.current = selected
  viewModeRef.current = viewMode
  ownershipRef.current = keeper.ownership

  const readSelectedChange = useCallback(
    (path: string, comparison: FileComparison, reason: 'mount' | 'manual') => {
      if (comparison.kind === 'new_file') void loadFile(keeperName, path, reason)
      else void loadFileChange(keeperName, path, comparison, reason)
    },
    [keeperName],
  )

  const handleOpenChange = useCallback(
    (path: string, comparison: FileComparison) => {
      setSelected({ path, comparison })
      setHighlightLine(null)
      setViewMode('diff')
      void loadFile(keeperName, path, 'mount')
      if (comparison.kind !== 'new_file') {
        void loadFileChange(keeperName, path, comparison, 'mount')
      }
    },
    [keeperName],
  )

  const handleOpenLocationFromDrawer = useCallback(
    (path: string, line: number) => {
      setSelected({ path, comparison: null })
      setHighlightLine(line)
      setViewMode('source')
      void loadFile(keeperName, path, 'mount')
    },
    [keeperName],
  )

  const runRefresh = useCallback(
    (startEpoch: number) => {
      if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
      if (!canAccessKeeperCodePanel(ownershipRef.current, authSession.peek())) return
      const seq = ++refreshSeqRef.current

      const foldersObs = resourceCache.peek<WorkFolders>(workFoldersKey(keeperName))
      const openFolders = foldersObs?.kind === 'value'
        ? foldersObs.data.folders.filter(folder =>
            resourceCache.peek<FolderChanges>(folderChangesKey(keeperName, folder)) !== undefined)
        : []

      resourceCache.invalidateKey(workFoldersKey(keeperName))
      const loads: Promise<unknown>[] = [loadWorkFolders(keeperName, 'sse')]
      for (const folder of openFolders) {
        resourceCache.invalidateKey(folderChangesKey(keeperName, folder))
        loads.push(loadFolderChanges(keeperName, folder, 'sse'))
      }

      const curSelected = selectedRef.current
      if (curSelected !== null) {
        const shouldReloadFile =
          resourceCache.peek<FilesFileRead>(fileKey(keeperName, curSelected.path)) !== undefined
          || curSelected.comparison === null
          || curSelected.comparison.kind === 'new_file'
          || viewModeRef.current === 'source'
        if (shouldReloadFile) {
          resourceCache.invalidateKey(fileKey(keeperName, curSelected.path))
          loads.push(loadFile(keeperName, curSelected.path, 'mount'))
        }
        if (curSelected.comparison !== null && curSelected.comparison.kind !== 'new_file') {
          resourceCache.invalidateKey(changeKey(keeperName, curSelected.path, curSelected.comparison))
          loads.push(loadFileChange(keeperName, curSelected.path, curSelected.comparison, 'mount'))
        }
      }

      setRefreshing(true)
      void Promise.allSettled(loads).then(() => {
        if (!mountedRef.current || seq !== refreshSeqRef.current || !isEpochCurrent(startEpoch)) return
        setRefreshing(false)
      })
    },
    [keeperName],
  )

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      refreshSeqRef.current += 1
      if (refreshTimerRef.current !== null) {
        clearTimeout(refreshTimerRef.current)
        refreshTimerRef.current = null
      }
    }
  }, [keeperName])

  useEffect(() => {
    const resumedFromPaused = !prevLiveSyncRef.current && liveSync
    prevLiveSyncRef.current = liveSync
    if (!liveSync) return undefined

    if (resumedFromPaused) {
      runRefresh(currentSessionEpoch())
    }

    const scheduleRefresh = () => {
      if (!mountedRef.current) return
      const startEpoch = currentSessionEpoch()
      if (refreshTimerRef.current !== null) clearTimeout(refreshTimerRef.current)
      refreshTimerRef.current = setTimeout(() => {
        refreshTimerRef.current = null
        runRefresh(startEpoch)
      }, REFRESH_DEBOUNCE_MS)
    }

    const unsubFrames = subscribeObserverFrames((frame) => {
      if (isKeeperCodeRefreshFrame(frame.data, keeperName)) {
        scheduleRefresh()
      }
    })
    const unsubReconnect = subscribeObserverReconnect(scheduleRefresh)
    const unsubResync = subscribeObserverResync(() => scheduleRefresh())

    return () => {
      if (refreshTimerRef.current !== null) {
        clearTimeout(refreshTimerRef.current)
        refreshTimerRef.current = null
      }
      unsubFrames()
      unsubReconnect()
      unsubResync()
    }
  }, [keeperName, liveSync, runRefresh])

  const foldersObs = resourceCache.observeKeepingLastValue<WorkFolders>(workFoldersKey(keeperName)).value
  const openFolders = foldersObs.kind === 'value'
    ? foldersObs.data.folders.filter(folder =>
        resourceCache.peek<FolderChanges>(folderChangesKey(keeperName, folder)) !== undefined)
    : []
  const loadedFolderChanges = openFolders.map(
    folder => resourceCache.observeKeepingLastValue<FolderChanges>(folderChangesKey(keeperName, folder)).value,
  )

  const file: Observed<FilesFileRead> | null =
    selected === null
      ? null
      : resourceCache.observeKeepingLastValue<FilesFileRead>(fileKey(keeperName, selected.path)).value
  const activeChange: Observed<FileChange> | null =
    selected === null || selected.comparison === null || file === null
      ? null
      : observedCodeChange(keeperName, selected.path, selected.comparison, file)

  const activeViewerObs = viewMode === 'diff' ? activeChange : file
  const viewerRetainedError = activeViewerObs?.kind === 'value' ? activeViewerObs.refreshError : undefined
  const changesRetainedError =
    hasRetainedRefreshError(foldersObs) || loadedFolderChanges.some(hasRetainedRefreshError)
  // The view that is not shown has no note of its own, so the status names it.
  const otherView = viewMode === 'diff'
    ? { name: '원문', observed: file }
    : { name: 'Diff', observed: activeChange }
  const anyHardFailure =
    hasHardReadFailure(foldersObs)
    || loadedFolderChanges.some(hasHardReadFailure)
    || hasHardReadFailure(activeChange)
    || hasHardReadFailure(file)

  const connected = observerConnected.value
  const isCurrent = (obs: Observed<unknown>) => obs.kind === 'value' && !obs.stale
  const complete = foldersObs.kind === 'value' && foldersObs.data.complete && !foldersObs.stale
    && loadedFolderChanges.every(isCurrent) && (activeViewerObs === null || isCurrent(activeViewerObs))
  const liveStatus: {
    readonly kind: 'live' | 'refreshing' | 'error' | 'snapshot'
    readonly label: string
  } = changesRetainedError || viewerRetainedError !== undefined
    ? { kind: 'error', label: '갱신 실패' }
    : hasRetainedRefreshError(otherView.observed)
      ? { kind: 'error', label: `${otherView.name} 갱신 실패` }
      : anyHardFailure
        ? { kind: 'error', label: '읽기 실패' }
        : refreshing
          ? { kind: 'refreshing', label: '갱신 중…' }
          : foldersObs.kind === 'loading'
            ? { kind: 'refreshing', label: '읽는 중…' }
            : !liveSync
              ? { kind: 'snapshot', label: '공유 스냅샷' }
              : !connected
                ? { kind: 'snapshot', label: '스냅샷' }
                : complete
                  ? { kind: 'live', label: '실시간' }
                  : { kind: 'snapshot', label: '스냅샷' }

  const retryChangesList = () => {
    void loadWorkFolders(keeperName, 'manual')
    for (const folder of openFolders) {
      void loadFolderChanges(keeperName, folder, 'manual')
    }
  }

  const diffText =
    activeChange?.kind === 'value' && activeChange.data.kind === 'lines'
      ? activeChange.data.diffText
      : null
  const diffMemos = useMemo(() => {
    if (diffText === null) return undefined
    const extracted = extractDiffIdeMemos(diffText)
    return extracted.length > 0 ? indexDiffIdeMemos(extracted) : undefined
  }, [diffText])

  const sourceContent = file?.kind === 'value' ? file.data.content : null
  const sourceMemos = useMemo(() => {
    if (sourceContent === null) return undefined
    const extracted = extractIdeMemos(sourceContent)
    return extracted.length > 0 ? indexLineIdeMemos(extracted) : undefined
  }, [sourceContent])

  const canSteer = keeperChatDraftScope(keeper, authSession.value, sessionEpoch.value) !== null
  const steerReadOnlyNotice = canSteer
    ? null
    : '이 Keeper의 채팅 입력 권한이 없어 코드 줄 메모는 읽기 전용으로 표시합니다.'

  const appendSteerSnippet = useCallback(
    (snippet: string) => {
      if (snippet.trim().length === 0) return
      const scope = keeperChatDraftScope(keeper, authSession.peek(), currentSessionEpoch())
      if (scope === null) return
      const draft = keeperChatDraft(scope)
      typeMessage(draft, appendMemoSteerDraft(draft.text.peek(), snippet))
      onFocusComposer()
    },
    [keeper, onFocusComposer],
  )

  const steerWithMemo = useCallback(
    (path: string, line: number | null, memo: IdeMemo) => {
      appendSteerSnippet(formatMemoSteerDraft({ path, line, memo }))
    },
    [appendSteerSnippet],
  )

  const steerWithCodeLines = useCallback(
    (path: string, lines: readonly CodeLineSelection[], revision: string | null) => {
      appendSteerSnippet(
        formatCodeLineSteerDraft(lines.map((entry) => ({ path, line: entry.line, text: entry.text, revision }))),
      )
    },
    [appendSteerSnippet],
  )

  const steerWithDiffLines = useCallback(
    (path: string, selections: readonly DiffLineSelection[], anchor: DiffAnchor) => {
      appendSteerSnippet(
        formatDiffLineSteerDraft(
          selections.map((entry) => ({
            path,
            diffKind: entry.diffKind,
            oldLine: entry.oldLine,
            newLine: entry.newLine,
            text: entry.text,
            anchor,
          })),
        ),
      )
    },
    [appendSteerSnippet],
  )

  const filesTargetPath = keeperTabAddress(keeperName, currentRoute.peek().query, 'files')
  const openFilesTab = (event: ReactMouseEvent<HTMLAnchorElement>) => {
    if (event.metaKey || event.ctrlKey || event.shiftKey || event.altKey || event.button !== 0) return
    event.preventDefault()
    navigate(filesTargetPath)
  }

  const closeSearchDrawer = useCallback(() => {
    setSearchOpen(false)
    const trigger = searchToggleRef.current
    if (trigger?.isConnected) trigger.focus({ preventScroll: true })
  }, [])

  const panelContent = html`
      <div className="kp-companion-head">
        <div className="kp-code-panel-head-left">
          <span className="kp-roster-name">코드 · 변경</span>
          <span
            className=${`kp-code-live-pill is-${liveStatus.kind}`}
            data-status=${liveStatus.kind}
            data-testid="code-panel-live-status"
          >${liveStatus.label}</span>
        </div>
        <div className="kp-code-panel-head-actions">
          <button
            ref=${searchToggleRef}
            type="button"
            className="btn-ghost"
            aria-expanded=${searchOpen ? 'true' : 'false'}
            data-testid="code-panel-symbol-grep-toggle"
            onPointerEnter=${() => void symbolGrepDrawer.preload()}
            onFocus=${() => void symbolGrepDrawer.preload()}
            onClick=${() => setSearchOpen((value) => !value)}
          >심볼 · 검색</button>
          ${(embedded || !liveSync) && html`
            <button
              type="button"
              className="btn-ghost"
              data-testid="code-panel-manual-refresh"
              aria-busy=${refreshing}
              onClick=${() => runRefresh(currentSessionEpoch())}
            >새로고침</button>
          `}
          <a
            className="btn-ghost kp-code-files-link"
            href=${`#${filesTargetPath}`}
            data-testid="code-panel-open-files-tab"
            onClick=${openFilesTab}
          >파일 탭에서 열기 ↗</a>
          ${!embedded && onClose && html`<button type="button" className="btn-ghost" onClick=${onClose}>닫기</button>`}
        </div>
      </div>

      ${searchOpen && html`
        <div className="kp-code-panel-drawer-slot" data-testid="code-panel-symbol-grep-slot">
          <${ErrorBoundary}
            label="심볼 · 검색"
            severity="recoverable"
            resetKey=${keeperName}
            fallback=${(_error: Error, reset: () => void) => html`
              <div className="kp-code-retained-banner" role="alert">
                <span>심볼 · 검색 드로어를 불러오지 못했습니다.</span>
                <button type="button" className="rich-code-btn" onClick=${reset}>다시 시도</button>
              </div>
            `}
          >
            <${Suspense} fallback=${html`<p className="kp-code-panel-note" role="status">심볼 · 검색 불러오는 중…</p>`}>
              <${symbolGrepDrawer.Component}
                keeperName=${keeperName}
                currentPath=${selected?.path ?? null}
                onOpenLocation=${handleOpenLocationFromDrawer}
                onClose=${closeSearchDrawer}
              />
            <//>
          <//>
        </div>
      `}

      <div className="kp-companion-body kp-code-panel-body" data-file-open=${selected === null ? 'false' : 'true'}>
        <div className="kp-code-panel-changes">
          ${changesRetainedError && html`
            <div className="kp-code-retained-banner" role="status" data-testid="code-panel-changes-retained-note">
              <span>${RETAINED_VALUE_NOTE}</span>
              <button type="button" className="rich-code-btn" onClick=${retryChangesList}>다시</button>
            </div>
          `}
          <${ChangedFilesPanel}
            keeper=${keeperName}
            open=${selected !== null && selected.comparison !== null ? { path: selected.path, comparison: selected.comparison } : null}
            onOpen=${handleOpenChange}
          />
        </div>

        <section className="kp-code-panel-viewer" aria-label="선택한 파일 보기">
          ${selected === null
            ? html`
                <div className="kp-empty kp-code-panel-empty" data-testid="code-panel-empty">
                  위 목록에서 바뀐 파일을 고르면 변경 내역(Diff)과 원문, 코드 메모를 바로 볼 수 있습니다.
                </div>
              `
            : html`
                <header className="kp-code-viewer-head">
                  <span className="kp-code-viewer-path mono" data-testid="code-panel-open-path" title=${selected.path}>${selected.path}</span>
                  <div className="kp-code-viewer-toggle" role="group" aria-label="파일 보기 방식">
                    <button
                      type="button"
                      className="kp-code-viewer-toggle-btn"
                      aria-pressed=${viewMode === 'diff' ? 'true' : 'false'}
                      data-testid="code-panel-mode-diff"
                      onClick=${() => {
                        setViewMode('diff')
                        if (selected.comparison === null) {
                          const nextComp: FileComparison = { kind: 'uncommitted' }
                          setSelected({ path: selected.path, comparison: nextComp })
                          void loadFileChange(keeperName, selected.path, nextComp, 'mount')
                        }
                      }}
                    >Diff</button>
                    <button
                      type="button"
                      className="kp-code-viewer-toggle-btn"
                      aria-pressed=${viewMode === 'source' ? 'true' : 'false'}
                      data-testid="code-panel-mode-source"
                      onClick=${() => {
                        setViewMode('source')
                        void loadFile(keeperName, selected.path, 'mount')
                      }}
                    >원문</button>
                  </div>
                </header>

                ${viewerRetainedError !== undefined && html`
                  <div className="kp-code-retained-banner" role="status" data-testid="code-panel-retained-note">
                    <span>${RETAINED_VALUE_NOTE}</span>
                    <button
                      type="button"
                      className="rich-code-btn"
                      onClick=${() => {
                        if (viewMode === 'diff' && selected.comparison !== null) {
                          readSelectedChange(selected.path, selected.comparison, 'manual')
                        } else {
                          void loadFile(keeperName, selected.path, 'manual')
                        }
                      }}
                    >다시</button>
                  </div>
                `}

                <div className="kp-code-viewer-body" data-testid="code-panel-viewer-body">
                  ${viewMode === 'diff' && activeChange !== null && selected.comparison !== null
                    ? html`
                        <${FileChangeView}
                          observed=${activeChange}
                          path=${selected.path}
                          comparison=${selected.comparison}
                          onRetry=${() => readSelectedChange(selected.path, selected.comparison!, 'manual')}
                          ideMemos=${diffMemos}
                          onMemoSteer=${canSteer
                            ? (entry: DiffIdeMemo) => steerWithMemo(selected.path, entry.newLine ?? entry.oldLine, entry.memo)
                            : undefined}
                          onLineSteer=${canSteer
                            ? (sel: DiffLineSelection, anchor: DiffAnchor) => steerWithDiffLines(selected.path, [sel], anchor)
                            : undefined}
                          onBatchLinesSteer=${canSteer
                            ? (sels: readonly DiffLineSelection[], anchor: DiffAnchor) => steerWithDiffLines(selected.path, sels, anchor)
                            : undefined}
                          steerReadOnlyNotice=${steerReadOnlyNotice}
                        />
                      `
                    : html`
                        ${file?.kind === 'loading' && html`<p className="kp-code-panel-note" role="status">파일 원문을 읽는 중…</p>`}
                        ${file?.kind === 'failed' && html`
                          <div className="kp-code-panel-note" data-testid="code-panel-source-failed">
                            <span role="alert">${fileFailureText(file.error)}</span>
                            <button
                              type="button"
                              className="rich-code-btn"
                              onClick=${() => void loadFile(keeperName, selected.path, 'manual')}
                            >다시</button>
                          </div>
                        `}
                        ${file?.kind === 'absent' && html`
                          <div className="kp-code-panel-note" data-testid="code-panel-source-absent">
                            <span role="alert">${FILE_ABSENT_TEXT}</span>
                            <button
                              type="button"
                              className="rich-code-btn"
                              onClick=${() => void loadFile(keeperName, selected.path, 'manual')}
                            >다시</button>
                          </div>
                        `}
                        ${file?.kind === 'unreported' && html`
                          <p className="kp-code-panel-note">${file.reason ?? '파일 원문을 읽지 못했습니다.'}</p>
                        `}
                        ${file?.kind === 'value' && html`
                          <${HighlightedCodeBlock}
                            source=${file.data.content}
                            rawLang=${languageTagOfPath(selected.path) ?? ''}
                            scopeKey=${selected.path}
                            firstLine=${1}
                            highlightLine=${highlightLine}
                            fold=${false}
                            ideMemos=${sourceMemos}
                            onMemoSteer=${canSteer
                              ? (line: number, memo: IdeMemo) => steerWithMemo(selected.path, line, memo)
                              : undefined}
                            onLineSteer=${canSteer
                              ? (line: number, text: string) => steerWithCodeLines(selected.path, [{ line, text }], file.data.revision)
                              : undefined}
                            onBatchLinesSteer=${canSteer
                              ? (lines: readonly CodeLineSelection[]) => steerWithCodeLines(selected.path, lines, file.data.revision)
                              : undefined}
                            steerReadOnlyNotice=${steerReadOnlyNotice}
                          />
                        `}
                      `}
                </div>
              `}
        </section>
      </div>
  `
  if (embedded) {
    return html`
      <div
        className="kp-code-panel kp-code-panel-embedded"
        data-testid="keeper-code-side-panel"
        data-live-sync=${liveSync ? 'true' : 'false'}
      >
        ${panelContent}
      </div>
    `
  }
  return html`
    <aside className="kp-companion kp-code-panel" aria-label="코드 · 변경 사이드 패널" data-testid="keeper-code-side-panel">
      ${panelContent}
    </aside>
  `
}
