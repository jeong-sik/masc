/**
 * Accessible Keyboard Shortcuts Help Modal (`?`).
 *
 * - Lazily mounted on first `?` press or TopBar `[?]` click.
 * - Uses `useFocusScope` for strict Tab focus trapping and trigger focus restore.
 * - Places the active workspace's contextual shortcut group highlighted at top.
 * - Instant filter input matches keys, labels, descriptions, and keywords (`ko` | `en`).
 */

import { html } from '../lib/html'
import {
  type ReactElement,
  useEffect,
  useMemo,
  useRef,
  useState,
  type SyntheticEvent,
} from 'react'
import { useFocusScope } from '../lib/use-focus-scope'
import { useBackdropPress } from '../lib/backdrop-press'
import { currentUiLang, resolveCopy } from '../lib/copy'
import { isDismissEscape, isEditableTarget, isImeComposing } from '../lib/keyboard'
import { useKeyboardListNav } from '../lib/use-keyboard-list-nav'
import type { WorkspaceId } from '../workspaces/types'
import { ShellIcon } from './icons'
import { closeShortcutHelp, shortcutHelpOpen } from './shell-state'
import { groupShortcutsForContext } from './shortcut-registry'
import './shell-ux.css'

export interface ShortcutHelpModalProps {
  readonly workspace: WorkspaceId | null
  readonly subroute?: string
}

const MODAL_COPY = {
  title: { ko: '키보드 단축키', en: 'Keyboard Shortcuts' },
  close: { ko: '닫기', en: 'Close' },
  filterLabel: { ko: '단축키 검색', en: 'Filter shortcuts' },
  filterPlaceholder: { ko: '키, 동작, 화면 이름으로 검색…', en: 'Filter by key, action, or screen…' },
  contextBadge: { ko: '현재 화면', en: 'Current' },
  empty: { ko: '일치하는 단축키가 없습니다.', en: 'No matching shortcuts.' },
  clearFilter: { ko: '검색어 지우기', en: 'Clear filter' },
  footer: { ko: 'Esc 또는 ? 로 닫기 · 한글 IME 상태에서도 단일 키 이동 지원', en: 'Press Esc or ? to close · Single-key navigation stays IME-safe' },
} as const

export function ShortcutHelpModal({ workspace, subroute }: ShortcutHelpModalProps): ReactElement | null {
  const open = shortcutHelpOpen.value
  const lang = currentUiLang()
  const [query, setQuery] = useState('')
  const dialogRef = useRef<HTMLDivElement>(null)
  const inputRef = useRef<HTMLInputElement>(null)

  useFocusScope({
    containerRef: dialogRef,
    active: open,
    initialFocus: () => inputRef.current,
  })

  useEffect(() => {
    if (!open) return
    setQuery('')
    queueMicrotask(() => inputRef.current?.focus())
  }, [open])

  useEffect(() => {
    if (!open) return
    const onWindowKeyDown = (event: KeyboardEvent) => {
      if (isDismissEscape(event)) {
        event.preventDefault()
        event.stopPropagation()
        closeShortcutHelp()
        return
      }
      if (event.defaultPrevented || isImeComposing(event)) return
      if (event.ctrlKey || event.metaKey || event.altKey) return
      if (!isEditableTarget(event.target) && (event.key === '?' || (event.code === 'Slash' && event.shiftKey))) {
        event.preventDefault()
        event.stopPropagation()
        closeShortcutHelp()
      }
    }
    window.addEventListener('keydown', onWindowKeyDown, true)
    return () => window.removeEventListener('keydown', onWindowKeyDown, true)
  }, [open])

  const groups = useMemo(
    () => groupShortcutsForContext(workspace, lang, query, subroute),
    [workspace, subroute, lang, query],
  )
  const flatEntries = useMemo(
    () => groups.flatMap((group) => group.entries),
    [groups],
  )
  const listNav = useKeyboardListNav({
    items: flatEntries,
    wrap: true,
    disabled: !open,
    roleMode: 'listbox',
    allowArrowsInEditable: true,
    onDismiss: closeShortcutHelp,
  })
  useEffect(() => {
    listNav.setActiveIndex(-1)
  }, [query, open])
  const entryIndexById = useMemo(
    () => new Map(flatEntries.map((entry, idx) => [entry.id, idx])),
    [flatEntries],
  )

  const backdrop = useBackdropPress(closeShortcutHelp)
  if (!open) return null

  return html`
    <div
      className="cmdk-backdrop"
      role="presentation"
      data-testid="shortcut-help-backdrop"
      ...${backdrop}
    >
      <div
        ref=${dialogRef}
        className="ap-shortcuts-dialog"
        role="dialog"
        aria-modal="true"
        aria-labelledby="ap-shortcut-help-title"
        data-testid="shortcut-help-dialog"
      >
        <header className="ap-shortcuts-head">
          <h2 id="ap-shortcut-help-title" className="ap-shortcuts-title">
            ${resolveCopy(MODAL_COPY.title, lang)}
          </h2>
          <button
            type="button"
            className="ap-cmdk-close"
            aria-label=${resolveCopy(MODAL_COPY.close, lang)}
            data-testid="shortcut-help-close"
            onClick=${closeShortcutHelp}
          >
            <${ShellIcon} name="x" size=${16} />
          </button>
        </header>

        <div className="ap-shortcuts-search-row">
          <${ShellIcon} name="search" size=${14} className="ap-muted" />
          <input
            ref=${inputRef}
            type="search"
            enterKeyHint="search"
            className="ap-shortcuts-search"
            aria-label=${resolveCopy(MODAL_COPY.filterLabel, lang)}
            aria-controls="ap-shortcut-help-listbox"
            aria-activedescendant=${listNav.activeDescendantId}
            placeholder=${resolveCopy(MODAL_COPY.filterPlaceholder, lang)}
            value=${query}
            data-testid="shortcut-help-filter"
            onKeyDown=${listNav.onKeyDown}
            onInput=${(event: SyntheticEvent) => setQuery((event.currentTarget as HTMLInputElement).value)}
          />
        </div>

        <div
          ref=${listNav.containerRef}
          id="ap-shortcut-help-listbox"
          role="listbox"
          aria-label=${resolveCopy(MODAL_COPY.title, lang)}
          aria-activedescendant=${listNav.activeDescendantId}
          className="ap-shortcuts-body"
          data-testid="shortcut-help-list"
          tabIndex=${-1}
          onKeyDown=${listNav.onKeyDown}
        >
          ${groups.length === 0
            ? html`
                <div className="ap-shortcuts-empty">
                  <p role="status" style=${{ margin: 0 }}>${resolveCopy(MODAL_COPY.empty, lang)}</p>
                  ${query.trim() !== '' && html`
                    <button
                      type="button"
                      className="btn-ghost btn-compact"
                      data-testid="shortcut-help-clear"
                      style=${{ marginTop: 'var(--sp-2)' }}
                      onClick=${() => {
                        setQuery('')
                        inputRef.current?.focus()
                      }}
                    >
                      ${resolveCopy(MODAL_COPY.clearFilter, lang)}
                    </button>
                  `}
                </div>
              `
            : groups.map((group) => html`
                <section
                  key=${group.id}
                  role="group"
                  aria-labelledby=${`ap-shortcut-group-${group.id}`}
                  className=${`ap-shortcuts-group${group.isContextHighlighted ? ' is-context' : ''}`}
                  data-shortcut-group=${group.id}
                  data-context-highlight=${group.isContextHighlighted ? 'true' : undefined}
                >
                  <div className="ap-shortcuts-group-head">
                    <h3 id=${`ap-shortcut-group-${group.id}`} className="ap-shortcuts-group-title">${group.label}</h3>
                    ${group.isContextHighlighted && html`
                      <span className="ap-pill ap-shortcuts-context">
                        ${resolveCopy(MODAL_COPY.contextBadge, lang)}
                      </span>
                    `}
                  </div>
                  <ul className="ap-shortcuts-rows" role="presentation">
                    ${group.entries.map((entry) => {
                      const flatIndex = entryIndexById.get(entry.id) ?? -1
                      const itemProps = flatIndex >= 0 ? listNav.getItemProps(flatIndex) : undefined
                      return html`
                        <li
                          key=${entry.id}
                          role="option"
                          ...${itemProps}
                          className="ap-shortcuts-row"
                          data-shortcut-id=${entry.id}
                        >
                          <div className="ap-shortcuts-copy">
                            <span className="ap-shortcuts-label">${resolveCopy(entry.label, lang)}</span>
                            <span className="ap-shortcuts-desc">${resolveCopy(entry.description, lang)}</span>
                            <span className="sr-only"> (${entry.keys.join(' ')})</span>
                          </div>
                          <div className="ap-shortcuts-keys" aria-hidden="true">
                            ${entry.keys.map((keyLabel) => html`
                              <kbd key=${keyLabel} className="ap-kbd">${keyLabel}</kbd>
                            `)}
                          </div>
                        </li>
                      `
                    })}
                  </ul>
                </section>
              `)}
        </div>

        <footer className="ap-shortcuts-foot">
          <span>${resolveCopy(MODAL_COPY.footer, lang)}</span>
        </footer>
      </div>
    </div>
  `
}

export default ShortcutHelpModal
