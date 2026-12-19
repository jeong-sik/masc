/**
 * The form an Admin saves a host provider key with. The provider id is free
 * text, and the server writes the key only into a provider runtime.toml
 * declares as HTTP (the inventory's `api_key_writable`); it refuses any other
 * id.
 */

import { html } from '../../lib/html'
import type { ReactElement, SyntheticEvent } from 'react'

export interface HostKeyFormValue {
  readonly providerId: string
  readonly secret: string
}

export interface HostKeyFormProps {
  readonly value: HostKeyFormValue
  readonly saving: boolean
  readonly loginDisabled: boolean
  readonly onProvider: (providerId: string) => void
  readonly onSecret: (secret: string) => void
  readonly onClose: () => void
  readonly onSubmit: (ev: SyntheticEvent<HTMLFormElement>) => void
  readonly onLogin: (providerId: string) => void
}

const INPUT_STYLE = {
  minWidth: 0,
  padding: 'var(--sp-1) var(--sp-2)',
  background: 'var(--input-bg)',
  border: '1px solid var(--input-border)',
  borderRadius: 'var(--radius-sm)',
}

const LABEL_STYLE = { display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)', fontSize: 'var(--fs-12)' }

export function HostKeyForm(props: HostKeyFormProps): ReactElement {
  const { value } = props
  return html`
    <form tabIndex=${-1} aria-busy=${props.saving} aria-label="호스트 제공자 API 키" className="wka-card" data-testid="host-key-form" onSubmit=${props.onSubmit} style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-3)', borderColor: 'var(--line-2)' }}>
      <div className="wka-h">
        <h3>제공자 API 키 등록 / 갱신 (호스트)</h3>
        <button type="button" className="btn-ghost" disabled=${props.saving} onClick=${props.onClose}>닫기</button>
      </div>
      <div style=${{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(min(100%, 200px), 1fr))', gap: 'var(--sp-2)' }}>
        <label style=${LABEL_STYLE}>
          <span>제공자</span>
          <input
            type="text"
            autoFocus
            value=${value.providerId}
            onInput=${(e: SyntheticEvent) => props.onProvider((e.target as HTMLInputElement).value)}
            style=${INPUT_STYLE}
            disabled=${props.saving}
            required
          />
        </label>
        <label style=${LABEL_STYLE}>
          <span>API 키 / 시크릿</span>
          <input
            type="password"
            autoComplete="off"
            placeholder="sk-..."
            value=${value.secret}
            onInput=${(e: SyntheticEvent) => props.onSecret((e.target as HTMLInputElement).value)}
            style=${INPUT_STYLE}
            disabled=${props.saving}
            required
          />
        </label>
      </div>
      <div style=${{ display: 'flex', gap: 'var(--sp-2)', flexWrap: 'wrap' }}>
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
