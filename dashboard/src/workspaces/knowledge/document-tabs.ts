/**
 * Shared multi-document `overflow-tabs` bar for Knowledge Wiki & Artifacts.
 *
 * - ARIA `tablist`/`tab` + ArrowLeft/ArrowRight/Home/End/Delete keyboard navigation
 * - Drag-and-drop + Alt+ArrowLeft/ArrowRight tab reordering
 * - Dirty indicator dot + accessible inline close confirmation guard (no window.confirm)
 * - Overflow popover menu when open tabs exceed visible budget
 * - 100% semantic OKLCH CSS tokens, 0 inline styles
 * - Not drawn on a phone: there a document is opened from its list, one at a time
 */

import { canAccessMemberWorkspace, type AuthSession } from '../../core/auth'
import { html } from '../../lib/html'
import { isDismissEscape, isEditableTarget, isImeComposing, isUnmodifiedKeyDown } from '../../lib/keyboard'
import { hasOpenModalDialog } from '../../lib/list-keyboard-shortcuts'
import {
  useCallback,
  useEffect,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
  type DragEvent as ReactDragEvent,
  type KeyboardEvent as ReactKeyboardEvent,
  type SyntheticEvent,
} from 'react'
import { PopoverMenu } from '../../components/primitives/popover-menu'

/** A phone draws no strip, so a list row carries the strip's dot for a
 *  document with unsaved edits, read as "저장되지 않은 변경". */
export function UnsavedRowMark({ testId }: { readonly testId: string }) {
  return html`<span className="kn-row-dirty" data-testid=${testId}><span className="sr-only">저장되지 않은 변경</span></span>`
}

export type DocumentTabKind = 'wiki' | 'artifact'

export interface DocumentTabScope {
  readonly workspaceId: string
  readonly reportedWorkspaceId?: string | null
  readonly accountId: string
  readonly kind: DocumentTabKind
}

export const MAX_PERSISTED_DOCUMENT_TABS = 8
const DOCUMENT_TABS_STORAGE_PREFIX = 'masc.knowledge.doc-tabs.'

type TabStorageLike = Pick<Storage, 'getItem' | 'setItem' | 'removeItem'>

export function documentTabScopeFromSession(
  session: AuthSession,
  kind: DocumentTabKind,
): DocumentTabScope | null {
  if (!canAccessMemberWorkspace(session) || session.kind !== 'signed_in') return null
  const accountId = session.accountId.trim()
  const workspaceId = session.workspaceId.trim()
  if (accountId === '' || workspaceId === '') return null
  return {
    workspaceId,
    reportedWorkspaceId: session.reportedWorkspaceId?.trim() || '',
    accountId,
    kind,
  }
}

export function documentTabsStorageKey(scope: DocumentTabScope): string {
  return DOCUMENT_TABS_STORAGE_PREFIX + JSON.stringify([
    scope.workspaceId,
    scope.reportedWorkspaceId?.trim() || '',
    scope.accountId,
    scope.kind,
  ])
}

export function normalizeDocumentTabIds(ids: readonly string[]): readonly string[] {
  const deduped: string[] = []
  const seen = new Set<string>()
  for (const raw of ids) {
    const trimmed = raw.trim()
    if (trimmed === '' || trimmed !== raw || seen.has(raw)) continue
    seen.add(raw)
    deduped.push(raw)
  }
  return deduped
}

export function nextActiveTabAfterClose(
  ids: readonly string[],
  closingId: string,
): string | null {
  const idx = ids.indexOf(closingId)
  if (idx === -1) return ids[ids.length - 1] ?? null
  const remaining = ids.filter((id) => id !== closingId)
  if (remaining.length === 0) return null
  return remaining[idx] ?? remaining[idx - 1] ?? null
}

export function boundDocumentTabIds(
  ids: readonly string[],
  options?: {
    readonly max?: number
    readonly keepIds?: ReadonlySet<string>
  },
): readonly string[] {
  const max = Math.max(0, options?.max ?? MAX_PERSISTED_DOCUMENT_TABS)
  const keepIds = options?.keepIds
  const deduped = normalizeDocumentTabIds(ids)
  if (deduped.length <= max) return deduped
  const dropCount = deduped.length - max
  const dropped = new Set<number>()
  for (let i = 0; i < deduped.length && dropped.size < dropCount; i += 1) {
    if (!keepIds?.has(deduped[i]!)) {
      dropped.add(i)
    }
  }
  for (let i = 0; i < deduped.length && dropped.size < dropCount; i += 1) {
    dropped.add(i)
  }
  return deduped.filter((_, index) => !dropped.has(index))
}

export function decodePersistedDocumentTabs(raw: string | null): readonly string[] | null {
  if (raw === null) return null
  let parsed: unknown
  try {
    parsed = JSON.parse(raw)
  } catch {
    return null
  }
  if (!Array.isArray(parsed)) return null
  const seen = new Set<string>()
  const decoded: string[] = []
  for (const entry of parsed) {
    if (typeof entry !== 'string') return null
    const trimmed = entry.trim()
    if (trimmed === '' || trimmed !== entry) return null
    if (!seen.has(entry)) {
      seen.add(entry)
      decoded.push(entry)
    }
  }
  return decoded.length > MAX_PERSISTED_DOCUMENT_TABS
    ? decoded.slice(decoded.length - MAX_PERSISTED_DOCUMENT_TABS)
    : decoded
}

function resolveTabStorage(storage?: TabStorageLike | null): TabStorageLike | null {
  if (storage !== undefined) return storage
  try {
    if (typeof window === 'undefined' || !window.sessionStorage) return null
    return window.sessionStorage
  } catch {
    return null
  }
}

export function readPersistedDocumentTabs(
  scope: DocumentTabScope | null,
  storage?: TabStorageLike | null,
): readonly string[] {
  if (scope === null || scope.accountId.trim() === '' || scope.workspaceId.trim() === '') return []
  const store = resolveTabStorage(storage)
  if (!store) return []
  try {
    return decodePersistedDocumentTabs(store.getItem(documentTabsStorageKey(scope))) ?? []
  } catch {
    return []
  }
}

export function writePersistedDocumentTabs(
  scope: DocumentTabScope | null,
  ids: readonly string[],
  options?: {
    readonly keepIds?: ReadonlySet<string>
    readonly storage?: TabStorageLike | null
  },
): void {
  if (scope === null || scope.accountId.trim() === '' || scope.workspaceId.trim() === '') return
  const store = resolveTabStorage(options?.storage)
  if (!store) return
  const key = documentTabsStorageKey(scope)
  const bounded = boundDocumentTabIds(ids, {
    max: MAX_PERSISTED_DOCUMENT_TABS,
    keepIds: options?.keepIds,
  })
  try {
    if (bounded.length === 0) {
      store.removeItem(key)
    } else {
      store.setItem(key, JSON.stringify(bounded))
    }
  } catch {
    // Private browsing or storage quota exhaustion must not disrupt tab navigation.
  }
}

export function pruneDocumentTabIds(
  openIds: readonly string[],
  existingIds: ReadonlySet<string>,
  preserveIds?: ReadonlySet<string>,
): readonly string[] {
  let changed = false
  const next: string[] = []
  for (const id of openIds) {
    if (existingIds.has(id) || preserveIds?.has(id)) {
      next.push(id)
    } else {
      changed = true
    }
  }
  return changed ? next : openIds
}

export type DocumentTabShortcutAction = 'prev' | 'next' | 'close'

const BLOCKING_DIALOG_SELECTOR =
  '[role="dialog"]:not(dialog), [role="alertdialog"]:not(dialog), [aria-modal="true"]:not(dialog), dialog[open]'

function isEditableShortcutTarget(target: EventTarget | null): boolean {
  if (isEditableTarget(target)) return true
  if (!(target instanceof HTMLElement)) return false
  const attr = target.getAttribute('contenteditable')
  if (attr !== null && attr.toLowerCase() !== 'false') return true
  return target.closest('[contenteditable]:not([contenteditable="false"])') !== null
}

function hasOpenBlockingDialog(
  doc: Document | undefined = typeof document !== 'undefined' ? document : undefined,
): boolean {
  if (hasOpenModalDialog(doc)) return true
  if (doc === undefined) return false
  return doc.querySelector(BLOCKING_DIALOG_SELECTOR) !== null
}

/**
 * Classifies non-editable document tab shortcuts:
 * - `Alt+[` (`BracketLeft`): cycle to previous open tab
 * - `Alt+]` (`BracketRight`): cycle to next open tab
 * - `Alt+W` (`KeyW`): request close of active tab (reusing inline dirty-close guard)
 */
export function documentTabShortcutAction(
  event: KeyboardEvent,
  doc?: Document,
): DocumentTabShortcutAction | null {
  if (event.defaultPrevented || isImeComposing(event)) return null
  if (!event.altKey || event.ctrlKey || event.metaKey || event.shiftKey) return null
  if (isEditableShortcutTarget(event.target)) return null
  if (hasOpenBlockingDialog(doc)) return null
  if (event.code === 'BracketLeft' || event.key === '[') return 'prev'
  if (event.code === 'BracketRight' || event.key === ']') return 'next'
  if (!event.repeat && (event.code === 'KeyW' || event.key.toLowerCase() === 'w')) return 'close'
  return null
}

export interface DocumentTabItem {
  readonly id: string
  readonly kind: DocumentTabKind
  readonly title: string
  readonly dirty?: boolean
  readonly badge?: string
}

export interface DocumentTabsProps {
  readonly tabs: readonly DocumentTabItem[]
  readonly activeId: string | null
  readonly maxVisible?: number
  readonly ariaLabel?: string
  readonly enableShortcuts?: boolean
  readonly onSelect: (id: string) => void
  readonly onClose: (id: string) => void
  readonly onReorder?: (fromIndex: number, toIndex: number) => void
}

const DEFAULT_MAX_VISIBLE = 6

export function reorderDocumentTabs<T>(items: readonly T[], fromIndex: number, toIndex: number): readonly T[] {
  if (
    fromIndex < 0
    || toIndex < 0
    || fromIndex >= items.length
    || toIndex >= items.length
    || fromIndex === toIndex
  ) {
    return items
  }
  const next = items.slice()
  const [moved] = next.splice(fromIndex, 1)
  if (moved === undefined) return items
  next.splice(toIndex, 0, moved)
  return next
}

export function DocumentTabs({
  tabs,
  activeId,
  maxVisible = DEFAULT_MAX_VISIBLE,
  ariaLabel = '열린 문서 탭',
  enableShortcuts = true,
  onSelect,
  onClose,
  onReorder,
}: DocumentTabsProps) {
  const [pendingCloseId, setPendingCloseId] = useState<string | null>(null)
  const [draggingId, setDraggingId] = useState<string | null>(null)
  const [dragOverId, setDragOverId] = useState<string | null>(null)
  const tabRefs = useRef<Map<string, HTMLButtonElement>>(new Map())
  const closeBtnRefs = useRef<Map<string, HTMLButtonElement>>(new Map())
  const closingFocusRef = useRef<{
    readonly closingId: string
    readonly wasActive: boolean
    readonly neighborId: string | null
  } | null>(null)

  // The screen decides which document follows a closed one, so focus goes to the tab it made active.
  // Closing a tab that was not being read leaves the document alone, and focus goes to the tab beside it.
  useLayoutEffect(() => {
    const closing = closingFocusRef.current
    if (closing === null || tabs.some((t) => t.id === closing.closingId)) return
    closingFocusRef.current = null
    const focused = document.activeElement
    if (focused !== null && focused !== document.body) return
    const targetId = closing.wasActive && activeId !== null && tabs.some((t) => t.id === activeId)
      ? activeId
      : closing.neighborId
    if (targetId !== null) tabRefs.current.get(targetId)?.focus()
  }, [tabs, activeId])

  const { visibleTabs, overflowTabs } = useMemo(() => {
    if (tabs.length <= maxVisible) {
      return { visibleTabs: tabs, overflowTabs: [] as readonly DocumentTabItem[] }
    }
    const visible = tabs.slice(0, maxVisible)
    const overflow = tabs.slice(maxVisible)
    if (activeId && !visible.some((t) => t.id === activeId)) {
      const activeTab = overflow.find((t) => t.id === activeId)
      if (activeTab) {
        const swappedOut = visible[visible.length - 1]!
        return {
          visibleTabs: [...visible.slice(0, -1), activeTab],
          overflowTabs: [swappedOut, ...overflow.filter((t) => t.id !== activeId)],
        }
      }
    }
    return { visibleTabs: visible, overflowTabs: overflow }
  }, [tabs, activeId, maxVisible])

  const pickSurvivingNeighbor = useCallback((id: string): string | null => {
    const idx = visibleTabs.findIndex((t) => t.id === id)
    return (idx >= 0 ? visibleTabs[idx + 1]?.id ?? visibleTabs[idx - 1]?.id : undefined)
      ?? tabs.find((t) => t.id !== id)?.id
      ?? null
  }, [visibleTabs, tabs])

  const moveFocusAfterClose = useCallback((id: string) => {
    closingFocusRef.current = {
      closingId: id,
      wasActive: id === activeId,
      neighborId: pickSurvivingNeighbor(id),
    }
  }, [activeId, pickSurvivingNeighbor])

  const requestClose = useCallback((tab: DocumentTabItem) => {
    if (tab.dirty) {
      setPendingCloseId(tab.id)
      return
    }
    const activeEl = typeof document !== 'undefined' ? document.activeElement : null
    const focusedClosingTab = activeEl !== null
      && (activeEl === tabRefs.current.get(tab.id) || activeEl === closeBtnRefs.current.get(tab.id))
    if (focusedClosingTab) {
      moveFocusAfterClose(tab.id)
    }
    setPendingCloseId((prev) => (prev === tab.id ? null : prev))
    onClose(tab.id)
  }, [onClose, moveFocusAfterClose])

  const cancelClose = useCallback(() => {
    const id = pendingCloseId
    setPendingCloseId(null)
    if (id) {
      queueMicrotask(() => {
        const closeBtn = closeBtnRefs.current.get(id)
        if (closeBtn?.isConnected) closeBtn.focus()
        else tabRefs.current.get(id)?.focus()
      })
    }
  }, [pendingCloseId])

  const confirmClose = useCallback(() => {
    if (!pendingCloseId) return
    const id = pendingCloseId
    setPendingCloseId(null)
    moveFocusAfterClose(id)
    onClose(id)
  }, [pendingCloseId, moveFocusAfterClose, onClose])

  const focusTab = useCallback((id: string) => {
    const btn = tabRefs.current.get(id)
    btn?.focus()
  }, [])

  const shortcutStateRef = useRef({
    tabs,
    activeId,
    onSelect,
    requestClose,
  })
  shortcutStateRef.current = { tabs, activeId, onSelect, requestClose }

  useEffect(() => {
    if (!enableShortcuts || typeof window === 'undefined') return undefined
    const onWindowKeyDown = (event: KeyboardEvent) => {
      const action = documentTabShortcutAction(event)
      if (action === null) return
      const state = shortcutStateRef.current
      if (state.tabs.length === 0) return
      if (action === 'close') {
        const activeTab = state.activeId
          ? state.tabs.find((t) => t.id === state.activeId) ?? null
          : null
        if (!activeTab) return
        event.preventDefault()
        state.requestClose(activeTab)
        return
      }
      if (state.tabs.length < 2) return
      const curIdx = state.activeId
        ? state.tabs.findIndex((t) => t.id === state.activeId)
        : -1
      const delta = action === 'next' ? 1 : -1
      const nextIdx = curIdx >= 0
        ? (curIdx + delta + state.tabs.length) % state.tabs.length
        : (action === 'next' ? 0 : state.tabs.length - 1)
      const target = state.tabs[nextIdx]
      if (!target) return
      event.preventDefault()
      state.onSelect(target.id)
    }
    window.addEventListener('keydown', onWindowKeyDown)
    return () => window.removeEventListener('keydown', onWindowKeyDown)
  }, [enableShortcuts])

  const handleKeyDown = useCallback((event: ReactKeyboardEvent, tab: DocumentTabItem, visibleIndex: number) => {
    const fullIndex = tabs.findIndex((t) => t.id === tab.id)
    if (
      event.altKey
      && !event.defaultPrevented
      && !isImeComposing(event)
      && !event.ctrlKey
      && !event.metaKey
      && !event.shiftKey
      && (event.key === 'ArrowLeft' || event.key === 'ArrowRight')
      && onReorder
      && fullIndex !== -1
    ) {
      const delta = event.key === 'ArrowLeft' ? -1 : 1
      const targetIndex = fullIndex + delta
      if (targetIndex >= 0 && targetIndex < tabs.length) {
        event.preventDefault()
        onReorder(fullIndex, targetIndex)
        queueMicrotask(() => focusTab(tab.id))
      }
      return
    }
    if (!isUnmodifiedKeyDown(event)) return
    if (event.key === 'ArrowRight') {
      event.preventDefault()
      const next = visibleTabs[(visibleIndex + 1) % visibleTabs.length]
      if (next) {
        onSelect(next.id)
        focusTab(next.id)
      }
    } else if (event.key === 'ArrowLeft') {
      event.preventDefault()
      const prev = visibleTabs[(visibleIndex - 1 + visibleTabs.length) % visibleTabs.length]
      if (prev) {
        onSelect(prev.id)
        focusTab(prev.id)
      }
    } else if (event.key === 'Home') {
      event.preventDefault()
      const first = visibleTabs[0]
      if (first) {
        onSelect(first.id)
        focusTab(first.id)
      }
    } else if (event.key === 'End') {
      event.preventDefault()
      const last = visibleTabs[visibleTabs.length - 1]
      if (last) {
        onSelect(last.id)
        focusTab(last.id)
      }
    } else if (event.key === 'Delete') {
      event.preventDefault()
      requestClose(tab)
    }
  }, [tabs, visibleTabs, onSelect, onReorder, focusTab, requestClose])

  if (tabs.length === 0) return null

  const pendingCloseTab = pendingCloseId ? tabs.find((t) => t.id === pendingCloseId) ?? null : null

  return html`
    <div className="kn-doc-tabs-shell" data-testid="document-tabs">
      <div className="kn-doc-tabs-bar" role="tablist" aria-label=${ariaLabel}>
        ${visibleTabs.map((tab, idx) => {
          const isActive = tab.id === activeId
          const isDragOver = dragOverId === tab.id && draggingId !== tab.id
          return html`
            <div
              key=${tab.id}
              className=${`kn-doc-tab-wrap${isActive ? ' kn-doc-tab-wrap--active' : ''}${isDragOver ? ' kn-doc-tab-wrap--drop' : ''}`}
              draggable=${Boolean(onReorder)}
              onDragStart=${(e: ReactDragEvent) => {
                setDraggingId(tab.id)
                if (e.dataTransfer) {
                  e.dataTransfer.effectAllowed = 'move'
                  e.dataTransfer.setData('text/plain', tab.id)
                }
              }}
              onDragOver=${(e: ReactDragEvent) => {
                if (!onReorder || !draggingId || draggingId === tab.id) return
                e.preventDefault()
                if (e.dataTransfer) e.dataTransfer.dropEffect = 'move'
                setDragOverId(tab.id)
              }}
              onDragLeave=${() => {
                setDragOverId((prev) => (prev === tab.id ? null : prev))
              }}
              onDrop=${(e: ReactDragEvent) => {
                e.preventDefault()
                const sourceId = draggingId ?? e.dataTransfer?.getData('text/plain') ?? null
                setDraggingId(null)
                setDragOverId(null)
                if (!onReorder || !sourceId || sourceId === tab.id) return
                const fromIdx = tabs.findIndex((t) => t.id === sourceId)
                const toIdx = tabs.findIndex((t) => t.id === tab.id)
                if (fromIdx !== -1 && toIdx !== -1) onReorder(fromIdx, toIdx)
              }}
              onDragEnd=${() => {
                setDraggingId(null)
                setDragOverId(null)
              }}
            >
              <button
                ref=${(el: HTMLButtonElement | null) => {
                  if (el) tabRefs.current.set(tab.id, el)
                  else tabRefs.current.delete(tab.id)
                }}
                type="button"
                role="tab"
                className="kn-doc-tab-btn"
                aria-selected=${isActive ? 'true' : 'false'}
                tabIndex=${isActive ? 0 : -1}
                data-testid=${`doc-tab-${tab.id}`}
                onClick=${() => onSelect(tab.id)}
                onKeyDown=${(e: ReactKeyboardEvent) => handleKeyDown(e, tab, idx)}
                title=${tab.title}
              >
                ${tab.dirty && html`
                  <span
                    className="kn-doc-tab-dirty"
                    data-testid=${`doc-tab-dirty-${tab.id}`}
                    aria-label="저장되지 않은 변경"
                    title="저장되지 않은 변경"
                  />
                `}
                <span className="kn-doc-tab-title">${tab.title}</span>
                ${tab.badge && html`<span className="kn-doc-tab-note">${tab.badge}</span>`}
              </button>
              <button
                ref=${(el: HTMLButtonElement | null) => {
                  if (el) closeBtnRefs.current.set(tab.id, el)
                  else closeBtnRefs.current.delete(tab.id)
                }}
                type="button"
                className="kn-doc-tab-close"
                aria-label=${`${tab.title} 탭 닫기`}
                data-testid=${`doc-tab-close-${tab.id}`}
                onClick=${(e: SyntheticEvent) => {
                  e.stopPropagation()
                  requestClose(tab)
                }}
              >
                ×
              </button>
            </div>
          `
        })}

        ${overflowTabs.length > 0 && html`
          <div className="kn-doc-tabs-overflow">
            <${PopoverMenu}
              align="right"
              triggerLabel=${`+${overflowTabs.length} 더 보기`}
              triggerClassName="btn-ghost kn-btn-compact"
              triggerTestId="doc-tabs-overflow-trigger"
              popoverTestId="doc-tabs-overflow-menu"
              ariaLabel="숨겨진 문서 탭 목록"
              items=${overflowTabs.map((t) => ({
                id: t.id,
                testId: `doc-tab-overflow-${t.id}`,
                label: t.dirty ? `● ${t.title}` : t.title,
                description: t.badge ?? (t.kind === 'wiki' ? 'Wiki' : 'Artifact'),
                onSelect: () => onSelect(t.id),
              }))}
            />
          </div>
        `}
      </div>

      ${pendingCloseTab && html`
        <div
          className="kn-notice kn-notice--warn kn-doc-tab-confirm"
          role="alertdialog"
          aria-label="저장되지 않은 변경 닫기 확인"
          data-testid="doc-tab-close-confirm"
          onKeyDown=${(e: ReactKeyboardEvent) => {
            if (!isDismissEscape(e)) return
            e.preventDefault()
            e.stopPropagation()
            cancelClose()
          }}
        >
          <span>"${pendingCloseTab.title}"에 저장되지 않은 편집이 있습니다. 닫으시겠습니까?</span>
          <div className="kn-actions">
            <button
              type="button"
              className="btn-ghost kn-btn-compact"
              data-testid="doc-tab-close-cancel"
              autoFocus=${true}
              onClick=${cancelClose}
            >
              계속 편집
            </button>
            <button
              type="button"
              className="btn-primary kn-btn-compact"
              data-testid="doc-tab-close-confirm-btn"
              onClick=${confirmClose}
            >
              저장 안 하고 닫기
            </button>
          </div>
        </div>
      `}
    </div>
  `
}
