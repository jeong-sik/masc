import { useRef, type MouseEvent, type RefObject } from 'react'
import { html } from '../../lib/html'

/** Something to know about one waiting edit before it is saved. */
export interface EditNotice {
  readonly key: string
  readonly name: string
  readonly text: string
}

interface SaveBarProps {
  /** Unsaved edits, including ones that do not parse yet. */
  readonly count: number
  /** Some edit is used only after the server starts again. */
  readonly needsRestart: boolean
  readonly notices: readonly EditNotice[]
  /** Drops the edit a notice is about. */
  readonly onDrop: (fullKey: string) => void
  readonly busy: 'preview' | 'apply' | null
  /** An edit does not parse, or the schema is not loaded. */
  readonly blocked: boolean
  /** The open list of what a save changes, or null while it is closed. */
  readonly previewId: string | null
  readonly saveButtonRef: RefObject<HTMLButtonElement | null>
  readonly onDiscard: () => void
  /** Opens or closes that list. */
  readonly onPreview: (event: MouseEvent<HTMLButtonElement>) => void
  readonly onSave: (event: MouseEvent<HTMLButtonElement>) => void
}

/** Stays at the bottom of the settings page while edits are unsaved, so the
 *  way to save them is in view wherever the page is scrolled. */
export function SettingsSaveBar({
  count, needsRestart, notices, onDrop, busy, blocked, previewId, saveButtonRef, onDiscard, onPreview, onSave,
}: SaveBarProps) {
  const discardButton = useRef<HTMLButtonElement>(null)
  if (count === 0) return null
  // The pressed 「빼기」 leaves with its row, so focus moves first: to the next
  // row's 「빼기」, then to the first action that can be pressed.
  const drop = (event: MouseEvent<HTMLButtonElement>, fullKey: string) => {
    const row = event.currentTarget.closest('li')
    const neighbour = (row?.nextElementSibling ?? row?.previousElementSibling)?.querySelector('button') ?? null
    const save = saveButtonRef.current
    const next = neighbour ?? (save && !save.disabled ? save : discardButton.current)
    next?.focus()
    onDrop(fullKey)
  }
  return html`
    <div className="set-save-bar" role="region" aria-label="저장하지 않은 변경" data-testid="settings-save-bar">
      <span className="set-save-bar-text">저장하지 않은 변경 ${count}개${needsRestart ? ' · 저장하고 서버를 다시 시작하면 적용됩니다' : ''}</span>
      ${notices.length > 0 ? html`
        <ul className="set-save-bar-notices" aria-label="저장하기 전에 볼 것">
          ${notices.map(({ key, name, text }) => html`
            <li key=${key}>
              <strong>${name}</strong>
              <span>${text}</span>
              <button
                type="button"
                className="btn-ghost"
                aria-label=${`${name} 변경 빼기`}
                disabled=${busy === 'apply'}
                onClick=${(event: MouseEvent<HTMLButtonElement>) => drop(event, key)}
              >빼기</button>
            </li>
          `)}
        </ul>
      ` : null}
      <div className="set-save-bar-actions">
        <button type="button" className="btn-ghost" ref=${discardButton} disabled=${busy === 'apply'} onClick=${onDiscard}>
          모두 취소
        </button>
        <button
          type="button"
          className="btn-ghost"
          aria-expanded=${previewId === null ? 'false' : 'true'}
          aria-controls=${previewId ?? undefined}
          disabled=${blocked || busy !== null}
          onClick=${onPreview}
        >
          ${busy === 'preview' ? '확인하는 중…' : previewId === null ? '바뀌는 것 보기' : '바뀌는 것 접기'}
        </button>
        <button type="button" className="btn-primary" ref=${saveButtonRef} disabled=${blocked || busy !== null} onClick=${onSave}>
          ${busy === 'apply' ? '저장하는 중…' : '저장'}
        </button>
      </div>
    </div>
  `
}
