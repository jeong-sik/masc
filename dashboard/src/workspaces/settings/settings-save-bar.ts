import { useRef, type MouseEvent, type RefObject } from 'react'
import { html } from '../../lib/html'

interface SaveBarProps {
  /** Unsaved edits, including ones that do not parse yet. */
  readonly count: number
  /** Drafts whose key the schema no longer lists, by full key. */
  readonly missing: readonly string[]
  /** Drops one draft of `missing`; no field is left to undo it on. */
  readonly onDropMissing: (fullKey: string) => void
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
  count, missing, onDropMissing, busy, blocked, previewButtonRef, onDiscard, onPreview,
}: SaveBarProps) {
  const discardButton = useRef<HTMLButtonElement>(null)
  if (count === 0) return null
  // The pressed 「빼기」 leaves with its row, so focus moves first: to the next
  // row's 「빼기」, then to the first action that can be pressed.
  const dropMissing = (event: MouseEvent<HTMLButtonElement>, fullKey: string) => {
    const row = event.currentTarget.closest('li')
    const neighbour = (row?.nextElementSibling ?? row?.previousElementSibling)?.querySelector('button') ?? null
    const preview = previewButtonRef.current
    const next = neighbour ?? (preview && !preview.disabled ? preview : discardButton.current)
    next?.focus()
    onDropMissing(fullKey)
  }
  return html`
    <div className="set-save-bar" role="region" aria-label="저장하지 않은 변경" data-testid="settings-save-bar">
      <span className="set-save-bar-text">저장하지 않은 변경 ${count}개</span>
      ${missing.length > 0 ? html`
        <ul className="set-save-bar-missing" aria-label="목록에서 사라진 설정">
          ${missing.map((fullKey) => html`
            <li key=${fullKey}>
              <code>${fullKey}</code>
              <span>목록에서 사라진 설정입니다. 저장하면 파일에 다시 씁니다.</span>
              <button
                type="button"
                className="btn-ghost"
                aria-label=${`${fullKey} 변경 빼기`}
                disabled=${busy === 'apply'}
                onClick=${(event: MouseEvent<HTMLButtonElement>) => dropMissing(event, fullKey)}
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
