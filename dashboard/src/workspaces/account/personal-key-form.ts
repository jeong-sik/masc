/** The form a member adds an API key with. It opens in the row of its service. */

import { useId, type ReactElement, type SyntheticEvent } from 'react'
import { resolveCopy } from '../../lib/copy'
import { html } from '../../lib/html'

export interface PersonalKeyFormProps {
  readonly service: string
  readonly secret: string
  readonly saving: boolean
  /** Why the last save did not go through. */
  readonly failure: string | null
  readonly onSecret: (secret: string) => void
  readonly onClose: () => void
  readonly onSubmit: (ev: SyntheticEvent) => void
}

export function PersonalKeyForm(props: PersonalKeyFormProps): ReactElement {
  const inputId = useId()
  const errId = useId()
  return html`
    <form className="ap-key-form" data-testid="personal-key-form" onSubmit=${props.onSubmit}>
      <label htmlFor=${inputId}>${resolveCopy({ ko: `${props.service} API 키`, en: `API key of ${props.service}` })}</label>
      <div className="ap-key-form-line">
        <input
          id=${inputId}
          type="password"
          className="ap-input mono"
          autoComplete="off"
          autoFocus
          value=${props.secret}
          aria-invalid=${props.failure !== null ? 'true' : undefined}
          aria-describedby=${props.failure !== null ? errId : undefined}
          onInput=${(e: SyntheticEvent) => props.onSecret((e.target as HTMLInputElement).value)}
          required
        />
        <button type="submit" className="btn-primary" disabled=${props.saving}>
          ${props.saving ? resolveCopy({ ko: '저장 중…', en: 'Saving…' }) : resolveCopy({ ko: '저장', en: 'Save' })}
        </button>
        <button type="button" className="btn-ghost" disabled=${props.saving} onClick=${props.onClose}>${resolveCopy({ ko: '닫기', en: 'Close' })}</button>
      </div>
      ${props.failure !== null && html`<div id=${errId} className="ap-error" role="alert">${props.failure}</div>`}
    </form>
  `
}
