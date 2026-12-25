import { useRef, type MouseEvent } from 'react'
import type { ConfigFieldSpec } from '../../api/config-schema'
import { html } from '../../lib/html'
import { variableAfterSave, type FieldChange } from './settings-change-preview'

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
  /** An environment variable decides these, so the server keeps the value it has. */
  readonly held: number
}

export function whenEditsApply(edits: readonly FieldChange[]): EditsApply {
  const used = edits.filter(({ field, change }) => variableAfterSave(field, change.op === 'remove')?.kind !== 'holds')
  const afterRestart = used.filter(({ field }) => field.reload_scope === 'restart_required').length
  return { onSave: used.length - afterRestart, afterRestart, held: edits.length - used.length }
}

export function sayWhenEditsApply({ onSave, afterRestart, held }: EditsApply): string {
  if (onSave + afterRestart === 0) return '환경변수가 정하는 설정이라 저장해도 서버는 지금 값을 씁니다'
  const used = afterRestart === 0 ? '저장하면 적용됩니다'
    : onSave === 0 ? `저장하고 ${RESTART}`
      : `저장하면 ${onSave}개가 바로 적용되고, ${afterRestart}개는 ${RESTART}`
  return held === 0 ? used : `${used} · ${held}개는 환경변수가 정해서 그대로입니다`
}

interface SaveBarProps {
  /** Unsaved edits, including ones that do not parse yet. */
  readonly count: number
  /** What the bar says while nothing is edited. Null where the page has no field to edit, or saves above them on its own. */
  readonly resting: string | null
  /** Says when the waiting edits are used. Null while one of them cannot be saved or is no longer a known setting. */
  readonly applies: string | null
  readonly notices: readonly EditNotice[]
  /** Drops the edit a notice is about. */
  readonly onDrop: (fullKey: string) => void
  readonly busy: 'preview' | 'apply' | null
  /** An edit does not parse, or the schema is not loaded. */
  readonly blocked: boolean
  /** The open list of what a save changes, or null while it is closed. */
  readonly previewId: string | null
  readonly onDiscard: () => void
  /** Puts back what was dropped last. Null when there is nothing to put back. */
  readonly onPutBack: (() => void) | null
  /** Opens or closes that list. */
  readonly onPreview: (event: MouseEvent<HTMLButtonElement>) => void
  readonly onSave: (event: MouseEvent<HTMLButtonElement>) => void
}

/** Before the first edit it says how a change is saved, and then it saves. */
export function SettingsSaveBar({
  count, resting, applies, notices, onDrop, busy, blocked, previewId, onDiscard, onPutBack, onPreview, onSave,
}: SaveBarProps) {
  const discardButton = useRef<HTMLButtonElement>(null)
  if (count === 0 && resting === null && onPutBack === null) return null
  // The pressed 「빼기」 leaves with its row, so focus moves first: to the next
  // row's 「빼기」, then to 「모두 취소」, which puts back once no edit is left.
  const drop = (event: MouseEvent<HTMLButtonElement>, fullKey: string) => {
    const row = event.currentTarget.closest('li')
    const neighbour = (row?.nextElementSibling ?? row?.previousElementSibling)?.querySelector('button')
    const next = neighbour ?? discardButton.current
    next?.focus()
    onDrop(fullKey)
  }
  return html`
    <div className="set-save-bar" role="region" aria-label="설정 저장" data-edited=${count > 0 ? 'true' : undefined} data-testid="settings-save-bar">
      <span className="set-save-bar-text">${count > 0
        ? `저장하지 않은 변경 ${count}개${applies === null ? '' : ` · ${applies}`}`
        : resting}</span>
      <span className="sr-only" role="status">${busy === 'preview' ? '확인하는 중' : busy === 'apply' ? '저장하는 중' : ''}</span>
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
        ${(count > 0 || onPutBack !== null) && html`
          <button
            type="button"
            className="btn-ghost"
            ref=${discardButton}
            disabled=${busy === 'apply'}
            onClick=${({ detail }: MouseEvent) => {
              // The second click of a double one was for the button that stood here before.
              if (detail < 2) (count > 0 ? onDiscard : onPutBack)?.()
            }}
          >
            ${count > 0 ? '모두 취소' : '취소한 변경 되살리기'}
          </button>
        `}
        ${count > 0 && html`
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
        <button type="button" className="btn-primary" disabled=${blocked || busy !== null} onClick=${onSave}>
          ${/* Once the edits are saved the bar rests while the file is read again. */ busy === 'apply' && count > 0 ? '저장하는 중…' : '저장'}
        </button>
      </div>
    </div>
  `
}
