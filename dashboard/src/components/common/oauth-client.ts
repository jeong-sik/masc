import { useCallback, useId, useLayoutEffect, useRef, useState, type KeyboardEvent, type SyntheticEvent } from 'react'
import { html } from '../../lib/html'
import { isDismissEscape, isUnmodifiedKeyDown } from '../../lib/keyboard'
import type { OAuthClientSetup } from '../../lib/oauth-client-setup'
import { copyToClipboard } from './copyable-code'
import './oauth-client.css'

export interface OAuthClientDraft {
  readonly provider: string
  readonly providerLabel: string
  readonly clientId: string
  readonly clientSecret: string
  readonly scopes: string
  readonly callbackUrl: string | null
  readonly callbackProblem: string | null
  /** The provider's own instructions for making the app, when it declares them. */
  readonly setup: OAuthClientSetup | null
}

// A reply can move a service between lists or remove the picker altogether.
// Capture focus at reply time so navigating away during a request wins.
export function useOAuthFocus(providers: readonly unknown[] | null, client: OAuthClientDraft | null) {
  const heading = useRef<HTMLHeadingElement>(null)
  const opener = useRef<HTMLButtonElement>(null)
  const input = useRef<HTMLInputElement>(null)
  const beforeRefresh = useRef<HTMLElement | null>(null)
  const capture = useCallback(() => {
    const active = document.activeElement
    beforeRefresh.current = active instanceof HTMLElement && heading.current?.closest('section')?.contains(active)
      ? active : null
  }, [])
  useLayoutEffect(() => {
    const previous = beforeRefresh.current
    beforeRefresh.current = null
    if (previous && (!previous.isConnected || previous.matches(':disabled')) && document.activeElement === document.body) {
      heading.current?.focus()
    }
  }, [providers])

  const restore = useRef(false)
  useLayoutEffect(() => {
    if (input.current) input.current.focus()
    else if (restore.current) {
      const button = opener.current
      if (document.activeElement === document.body) {
        const target = button?.isConnected && !button.disabled ? button : heading.current
        target?.focus()
      }
    }
    restore.current = false
  }, [client?.provider])

  const restoreOnClose = () => { restore.current = true }
  const restoreAfterSave = () => {
    if (input.current?.form?.contains(document.activeElement)) restoreOnClose()
  }
  return { heading, opener, input, capture, restoreOnClose, restoreAfterSave }
}

/** The steps a provider declares for making its app, in the order they are followed. */
export function OAuthClientSetupGuide({ providerLabel, setup }: {
  readonly providerLabel: string
  readonly setup: OAuthClientSetup
}) {
  return html`
    <ol className="ap-oauth-guide" aria-label=${`${providerLabel} 앱 만드는 순서`}>
      <li>
        <a href=${setup.url} target="_blank" rel="noopener noreferrer">
          ${providerLabel} 앱 만들기 페이지 열기 ↗
        </a>
      </li>
      ${setup.notes.map((note, index) => html`<li key=${index}>${note}</li>`)}
      <li>만든 Client ID와 Client Secret을 아래에 붙여 넣고 저장하세요.</li>
    </ol>
  `
}

interface ClientFormProps {
  readonly draft: OAuthClientDraft
  readonly busy: boolean
  readonly focus: ReturnType<typeof useOAuthFocus>
  readonly onEdit: (draft: OAuthClientDraft) => void
  readonly onSubmit: (event: SyntheticEvent) => void
  readonly onClose: () => void
}

export function OAuthClientForm({ draft, busy, focus, onEdit, onSubmit, onClose }: ClientFormProps) {
  const scopeId = useId()
  const [copyResult, setCopyResult] = useState('')
  const close = () => {
    if (busy) return
    focus.restoreOnClose()
    onClose()
  }
  const edit = (key: 'clientId' | 'clientSecret' | 'scopes') => (event: SyntheticEvent<HTMLInputElement>) => {
    if (!busy) onEdit({ ...draft, [key]: event.currentTarget.value })
  }
  return html`
    <form
      className="ap-card ap-oauth-form"
      aria-label=${`${draft.providerLabel} 앱 설정`}
      onKeyDown=${(e: KeyboardEvent) => {
        if (busy || !isDismissEscape(e) || !isUnmodifiedKeyDown(e) || e.repeat) return
        e.preventDefault()
        e.stopPropagation()
        close()
      }}
      onSubmit=${onSubmit}
    >
      <div className="ap-card-head">
        <strong>공용 OAuth 앱 · ${draft.providerLabel}</strong>
        <button type="button" className="btn-ghost" onClick=${close} disabled=${busy}>닫기</button>
      </div>
      <p id=${scopeId} className="ap-service-note">
        같은 클라이언트 그룹의 모든 서비스와 Keeper에 적용됩니다.
        Client Secret을 비워 저장하면 기존 값이 삭제됩니다.
        Scopes를 비우면 다음 인증에서 서비스가 공개한 권한 전체를 요청할 수 있습니다.
      </p>
      ${draft.callbackUrl && html`
        <div className="ap-service-actions">
          <span>Callback URL</span>
          <code>${draft.callbackUrl}</code>
          <button type="button" className="btn-ghost" onClick=${async () => {
            if (draft.callbackUrl) {
              const copied = await copyToClipboard(draft.callbackUrl)
              setCopyResult(copied ? 'URL을 복사했습니다.' : 'URL을 복사할 수 없습니다.')
            }
          }}>복사</button>
          <span role="status">${copyResult}</span>
        </div>
      `}
      ${!draft.callbackUrl && draft.callbackProblem && html`
        <div className="ap-error" role="alert">${draft.callbackProblem}</div>
      `}
      ${draft.setup && html`<${OAuthClientSetupGuide} providerLabel=${draft.providerLabel} setup=${draft.setup} />`}
      <label className="ap-field">
        <span>OAuth Client ID</span>
        <input className="ap-input mono" ref=${focus.input} required readOnly=${busy}
          value=${draft.clientId} onInput=${edit('clientId')} />
      </label>
      <label className="ap-field">
        <span>OAuth Client Secret</span>
        <input type="password" className="ap-input" autoComplete="new-password" readOnly=${busy}
          aria-describedby=${scopeId} value=${draft.clientSecret} onInput=${edit('clientSecret')} />
      </label>
      <label className="ap-field">
        <span>OAuth Scopes</span>
        <input className="ap-input mono" placeholder="공백으로 구분" readOnly=${busy}
          aria-describedby=${scopeId} value=${draft.scopes} onInput=${edit('scopes')} />
      </label>
      <button type="submit" className="btn-primary" aria-disabled=${busy} aria-describedby=${scopeId}>
        ${busy ? '저장 중…' : '공용 앱 저장'}
      </button>
    </form>
  `
}
