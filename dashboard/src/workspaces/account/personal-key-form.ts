/**
 * The form a member adds an API key of a service with. The service is one of
 * those that take a key (keyConnectableRows); there is no free-text id.
 */

import { resolveCopy } from '../../lib/copy'
import { html } from '../../lib/html'
import type { ReactElement, SyntheticEvent } from 'react'
import type { PersonConnectRow } from './person-connect'

export interface PersonalKeyFormValue {
  readonly providerId: string
  readonly secret: string
}

export interface PersonalKeyFormProps {
  readonly value: PersonalKeyFormValue
  readonly keyRows: readonly PersonConnectRow[]
  readonly saving: boolean
  readonly onProvider: (providerId: string) => void
  readonly onSecret: (secret: string) => void
  readonly onClose: () => void
  readonly onSubmit: (ev: SyntheticEvent) => void
}

const INPUT_STYLE = {
  padding: 'var(--sp-1) var(--sp-2)',
  background: 'var(--input-bg)',
  border: '1px solid var(--input-border)',
  borderRadius: 'var(--radius-sm)',
}

export function PersonalKeyForm(props: PersonalKeyFormProps): ReactElement {
  const { value, keyRows } = props
  return html`
    <form className="wka-card" data-testid="personal-key-form" onSubmit=${props.onSubmit} style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-3)', borderColor: 'var(--line-2)' }}>
      <div className="wka-h">
        <h3>${resolveCopy({ ko: 'API 키로 계정 연결', en: 'Connect an account with an API key' })}</h3>
        <button type="button" className="btn-ghost" onClick=${props.onClose}>${resolveCopy({ ko: '닫기', en: 'Close' })}</button>
      </div>
      <div style=${{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(200px, 1fr))', gap: 'var(--sp-2)' }}>
        <label style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)', fontSize: 'var(--fs-12)' }}>
          <span>${resolveCopy({ ko: '서비스', en: 'Service' })}</span>
          <select
            className="ap-select"
            aria-label=${resolveCopy({ ko: 'API 키로 연결할 서비스', en: 'Service to connect with an API key' })}
            value=${value.providerId}
            onChange=${(e: SyntheticEvent) => props.onProvider((e.target as HTMLSelectElement).value)}
            required
          >
            <option value="" disabled>${keyRows.length === 0 ? resolveCopy({ ko: 'API 키로 연결할 수 있는 서비스가 없습니다', en: 'No service takes an API key' }) : resolveCopy({ ko: '서비스를 고르세요', en: 'Choose a service' })}</option>
            ${keyRows.map((row) => html`<option key=${row.integrationId} value=${row.integrationId}>${row.displayName} (${row.integrationId})</option>`)}
          </select>
        </label>
        <label style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)', fontSize: 'var(--fs-12)' }}>
          <span>${resolveCopy({ ko: 'API 키', en: 'API key' })}</span>
          <input
            type="password"
            autoComplete="off"
            placeholder="sk-..."
            value=${value.secret}
            onInput=${(e: SyntheticEvent) => props.onSecret((e.target as HTMLInputElement).value)}
            style=${INPUT_STYLE}
            required
          />
        </label>
      </div>
      <div style=${{ display: 'flex', gap: 'var(--sp-2)' }}>
        <button type="submit" className="btn-primary" disabled=${props.saving}>
          ${props.saving ? resolveCopy({ ko: '저장 중…', en: 'Saving…' }) : resolveCopy({ ko: '저장', en: 'Save' })}
        </button>
      </div>
    </form>
  `
}
