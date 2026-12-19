import type { MouseEvent, RefObject } from 'react'
import { html } from '../../lib/html'

interface SaveBarProps {
  /** Unsaved edits, including ones that do not parse yet. */
  readonly count: number
  readonly busy: 'preview' | 'apply' | 'export' | null
  /** An edit does not parse, or the schema is not loaded. */
  readonly blocked: boolean
  readonly previewButtonRef: RefObject<HTMLButtonElement | null>
  readonly onDiscard: () => void
  readonly onPreview: (event: MouseEvent<HTMLButtonElement>) => void
}

/** Stays at the bottom of the settings page while edits are unsaved, so the
 *  way to check and save them is in view wherever the page is scrolled. */
export function SettingsSaveBar({
  count, busy, blocked, previewButtonRef, onDiscard, onPreview,
}: SaveBarProps) {
  if (count === 0) return null
  return html`
    <div className="set-save-bar" role="region" aria-label="저장하지 않은 변경" data-testid="settings-save-bar">
      <span className="set-save-bar-text">저장하지 않은 변경 ${count}개</span>
      <div className="set-save-bar-actions">
        <button type="button" className="btn-ghost" disabled=${busy === 'apply'} onClick=${onDiscard}>
          모두 취소
        </button>
        <button
          type="button"
          className="btn-primary"
          ref=${previewButtonRef}
          disabled=${blocked || busy !== null}
          onClick=${onPreview}
        >
          ${busy === 'preview' ? '확인하는 중…' : '바뀌는 것 보기'}
        </button>
      </div>
    </div>
  `
}
