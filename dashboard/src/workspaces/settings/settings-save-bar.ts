import { useRef, type MouseEvent, type RefObject } from 'react'
import type { ConfigFieldSpec } from '../../api/config-schema'
import { html } from '../../lib/html'

/** Something to know about one waiting edit before it is saved. */
export interface EditNotice {
  readonly key: string
  readonly name: string
  readonly text: string
}

const RESTART = '서버를 다시 시작하면 적용됩니다(서버 컴퓨터에서 masc restart)'

/** When the server uses what a save of these fields writes, or null when none of them can be edited here. */
export function whenASaveApplies(fields: readonly ConfigFieldSpec[]): string | null {
  const scopes = new Set(fields.filter((field) => field.writable).map((field) => field.reload_scope))
  if (scopes.size === 0) return null
  if (!scopes.has('restart_required')) return '저장하면 적용됩니다.'
  // What applies sooner says so on its own row or heading, so the bar speaks of the rest.
  return scopes.size > 1 ? `따로 적지 않은 설정은 저장하고 ${RESTART}.` : `저장하고 ${RESTART}.`
}

/** How many of the waiting edits each moment puts to use. */
export interface EditsApply {
  readonly onSave: number
  readonly afterRestart: number
}

/** Null while one of the edits is no longer a known setting. */
export function whenEditsApply(fields: readonly (ConfigFieldSpec | undefined)[]): EditsApply | null {
  if (fields.includes(undefined)) return null
  const afterRestart = fields.filter((field) => field?.reload_scope === 'restart_required').length
  return { onSave: fields.length - afterRestart, afterRestart }
}

function sayWhenEditsApply({ onSave, afterRestart }: EditsApply): string {
  if (afterRestart === 0) return '저장하면 적용됩니다'
  if (onSave === 0) return `저장하고 ${RESTART}`
  return `저장하면 ${onSave}개가 바로 적용되고, ${afterRestart}개는 ${RESTART}`
}

interface SaveBarProps {
  /** Unsaved edits, including ones that do not parse yet. */
  readonly count: number
  /** What the bar says while nothing is edited. Null where the page has no field to edit, or saves above them on its own. */
  readonly resting: string | null
  /** When the waiting edits are used. Null while one of them cannot be saved or is no longer a known setting. */
  readonly applies: EditsApply | null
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

/** Stays at the bottom of the settings page, in view wherever it is scrolled:
 *  before the first edit it says how a change is saved, and then it saves. */
export function SettingsSaveBar({
  count, resting, applies, notices, onDrop, busy, blocked, previewId, saveButtonRef, onDiscard, onPreview, onSave,
}: SaveBarProps) {
  const discardButton = useRef<HTMLButtonElement>(null)
  if (count === 0 && resting === null) return null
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
    <div className="set-save-bar" role="region" aria-label="설정 저장" data-edited=${count > 0 ? 'true' : undefined} data-testid="settings-save-bar">
      <span className="set-save-bar-text">${count > 0
        ? `저장하지 않은 변경 ${count}개${applies === null ? '' : ` · ${sayWhenEditsApply(applies)}`}`
        : resting}</span>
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
        ${count > 0 && html`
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
        `}
        <button type="button" className="btn-primary" ref=${saveButtonRef} disabled=${blocked || busy !== null} onClick=${onSave}>
          ${/* Once the edits are saved the bar rests while the file is read again. */ busy === 'apply' && count > 0 ? '저장하는 중…' : '저장'}
        </button>
      </div>
    </div>
  `
}
