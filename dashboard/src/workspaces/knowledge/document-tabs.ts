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

import { html } from '../../lib/html'
import { isDismissEscape, isImeComposing, isUnmodifiedKeyDown } from '../../lib/keyboard'
import {
  useCallback,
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

export interface DocumentTabItem {
  readonly id: string
  readonly kind: 'wiki' | 'artifact'
  readonly title: string
  readonly dirty?: boolean
  readonly badge?: string
}

export interface DocumentTabsProps {
  readonly tabs: readonly DocumentTabItem[]
  readonly activeId: string | null
  readonly maxVisible?: number
  readonly ariaLabel?: string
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
  onSelect,
  onClose,
  onReorder,
}: DocumentTabsProps) {
  const [pendingCloseId, setPendingCloseId] = useState<string | null>(null)
  const [draggingId, setDraggingId] = useState<string | null>(null)
  const [dragOverId, setDragOverId] = useState<string | null>(null)
  const tabRefs = useRef<Map<string, HTMLButtonElement>>(new Map())
  const closeBtnRefs = useRef<Map<string, HTMLButtonElement>>(new Map())
  const pendingFocusTabIdRef = useRef<string | null>(null)

  useLayoutEffect(() => {
    const targetId = pendingFocusTabIdRef.current
    if (!targetId) return
    pendingFocusTabIdRef.current = null
    const btn = tabRefs.current.get(targetId)
    if (btn?.isConnected) btn.focus()
  }, [tabs])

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

  const requestClose = useCallback((tab: DocumentTabItem) => {
    if (tab.dirty) {
      setPendingCloseId(tab.id)
      return
    }
    setPendingCloseId((prev) => (prev === tab.id ? null : prev))
    onClose(tab.id)
  }, [onClose])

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
    const idx = visibleTabs.findIndex((t) => t.id === id)
    const nextNeighbor =
      (idx >= 0 ? visibleTabs[idx + 1]?.id ?? visibleTabs[idx - 1]?.id : undefined)
      ?? tabs.find((t) => t.id !== id)?.id
      ?? null
    pendingFocusTabIdRef.current = nextNeighbor
    setPendingCloseId(null)
    onClose(id)
    if (nextNeighbor) {
      queueMicrotask(() => {
        if (pendingFocusTabIdRef.current !== nextNeighbor) return
        const btn = tabRefs.current.get(nextNeighbor)
        if (btn?.isConnected) {
          pendingFocusTabIdRef.current = null
          btn.focus()
        }
      })
    }
  }, [pendingCloseId, visibleTabs, tabs, onClose])

  const focusTab = useCallback((id: string) => {
    const btn = tabRefs.current.get(id)
    btn?.focus()
  }, [])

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
