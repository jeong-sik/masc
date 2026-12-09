/**
 * The form a member registers a provider API key with. The provider is one of
 * those that take a key (keyConnectableRows); there is no free-text id.
 */

import { html } from '../../lib/html'
import type { ReactElement, SyntheticEvent } from 'react'
import type { PersonConnectRow } from '../runtime/person-connect'

export interface PersonalKeyFormValue {
  readonly providerId: string
  readonly secret: string
}

export interface PersonalKeyFormProps {
  readonly value: PersonalKeyFormValue
  readonly keyRows: readonly PersonConnectRow[]
  readonly saving: boolean
  readonly loginDisabled: boolean
  readonly onProvider: (providerId: string) => void
  readonly onSecret: (secret: string) => void
  readonly onClose: () => void
  readonly onSubmit: (ev: SyntheticEvent) => void
  readonly onLogin: (providerId: string) => void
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
        <h3>제공자 API 키 등록 / 갱신 (개인 계정)</h3>
        <button type="button" className="btn-ghost" onClick=${props.onClose}>닫기</button>
      </div>
      <div style=${{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(200px, 1fr))', gap: 'var(--sp-2)' }}>
        <label style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)', fontSize: 'var(--fs-12)' }}>
          <span>제공자</span>
          <select
            aria-label="API 키로 연결할 제공자"
            value=${value.providerId}
            onChange=${(e: SyntheticEvent) => props.onProvider((e.target as HTMLSelectElement).value)}
            style=${INPUT_STYLE}
            required
          >
            <option value="" disabled>${keyRows.length === 0 ? 'API 키로 연결할 수 있는 제공자가 없어요' : '제공자를 골라요'}</option>
            ${keyRows.map((row) => html`<option key=${row.integrationId} value=${row.integrationId}>${row.displayName} (${row.integrationId})</option>`)}
          </select>
        </label>
        <label style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)', fontSize: 'var(--fs-12)' }}>
          <span>API 키 / 시크릿</span>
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
          ${props.saving ? '저장 중…' : '저장'}
        </button>
        <button
          type="button"
          className="btn-ghost"
          onClick=${() => props.onLogin(value.providerId)}
          disabled=${props.loginDisabled}
        >
          CLI OAuth 로그인 시작
        </button>
      </div>
    </form>
  `
}
