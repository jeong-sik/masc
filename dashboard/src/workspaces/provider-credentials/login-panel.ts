/**
 * What one running CLI OAuth login shows: its id and state, the provider's
 * page and device code, the box for the text the CLI asks for, and the CLI's
 * last output.
 */

import { html } from '../../lib/html'
import { useState, type ReactElement, type SyntheticEvent } from 'react'
import { copyToClipboard } from '../../components/common/copyable-code'
import { RefreshButton } from '../../components/primitives'
import type { ProviderLogin } from './login-flow'
import type { LoginReceipt } from './login-receipt'

export interface LoginPanelProps {
  readonly login: ProviderLogin
  readonly receipt: LoginReceipt
  readonly onFailure: (text: string) => void
  /** A personal login's account can be checked against a model once the
   *  login names it; a host login has no such check. */
  readonly onVerify: ((integrationId: string, accountRef: string) => void) | null
}

export function LoginPanel({ login, receipt, onFailure, onVerify }: LoginPanelProps): ReactElement {
  // The code copied last, by login: a new login's code shows as not copied.
  const [copiedCode, setCopiedCode] = useState<string | null>(null)
  const codeKey = `${receipt.loginId}:${receipt.deviceCode ?? ''}`
  const inputBusy = login.busy === 'login-input'
  return html`
    <section
      className="wka-card"
      data-testid="setup-login-panel"
      style=${{ borderColor: 'var(--info-border)', background: 'var(--info-soft)', display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)' }}
    >
      <div className="wka-h">
        <h3>CLI OAuth 로그인 스트림 · ${receipt.integrationId}</h3>
        <div style=${{ display: 'flex', gap: 'var(--sp-2)' }}>
          ${receipt.streaming && html`
            <button type="button" className="btn-ghost" style=${{ color: 'var(--err-fg)' }} onClick=${() => void login.cancel()}>
              로그인 취소
            </button>
          `}
          <button type="button" className="btn-ghost" onClick=${login.dismiss}>닫기</button>
        </div>
      </div>

      <div className="mono" style=${{ fontSize: 'var(--fs-12)', display: 'flex', flexWrap: 'wrap', gap: 'var(--sp-3)' }}>
        <span>login_id: ${receipt.loginId || '연결 중…'}</span>
        <span>상태: ${receipt.status}${receipt.streaming ? ' (SSE 실시간)' : ''}</span>
        ${receipt.authentication && html`<span>인증: ${receipt.authentication}</span>`}
        ${receipt.accountRef && html`<span>ref: ${receipt.accountRef.slice(0, 12)}…</span>`}
      </div>

      ${(receipt.authUrl || receipt.deviceCode) && html`
        <div style=${{ display: 'flex', alignItems: 'center', gap: 'var(--sp-2)', flexWrap: 'wrap', padding: 'var(--sp-2)', borderRadius: 'var(--radius-sm)', background: 'var(--bg-1)', border: '1px solid var(--line-2)' }}>
          ${receipt.authUrl && html`
            <a
              href=${receipt.authUrl}
              target="_blank"
              rel="noopener noreferrer"
              className="btn-primary"
              data-testid="setup-login-auth-url"
            >
              OAuth 인증 페이지 열기 ↗
            </a>
          `}
          ${receipt.deviceCode && html`
            <span className="mono" data-testid="setup-login-device-code" style=${{ padding: 'var(--sp-1) var(--sp-2)', borderRadius: 'var(--radius-sm)', background: 'var(--brass-soft)', color: 'var(--brass-1)', fontWeight: 700, fontSize: 'var(--fs-13)' }}>
              ${receipt.deviceCode}
            </span>
            <button
              type="button"
              className="btn-ghost"
              onClick=${() => {
                void copyToClipboard(receipt.deviceCode ?? '').then((copied) => {
                  if (copied) setCopiedCode(codeKey)
                  else onFailure('클립보드 복사에 실패했습니다. 코드를 직접 선택해 복사하세요.')
                })
              }}
            >
              ${copiedCode === codeKey ? '복사됨 ✓' : '코드 복사'}
            </button>
          `}
          ${receipt.popupBlocked && html`
            <span style=${{ fontSize: 'var(--fs-11)', color: 'var(--warn-fg)' }}>
              브라우저 팝업이 차단되었습니다 — 위 버튼을 직접 클릭하세요.
            </span>
          `}
        </div>
      `}

      ${receipt.inputReady && receipt.loginId && html`
        <form
          data-testid="setup-login-input-form"
          onSubmit=${login.submitInput}
          style=${{ display: 'flex', gap: 'var(--sp-2)', flexWrap: 'wrap', alignItems: 'center' }}
        >
          <input
            type="text"
            aria-label="CLI 로그인 응답 입력"
            placeholder="인증 코드 또는 응답을 입력하세요…"
            value=${login.inputText}
            onInput=${(e: SyntheticEvent) => login.setInputText((e.target as HTMLInputElement).value)}
            className="mono"
            style=${{ flex: '1 1 220px', minWidth: 0, padding: 'var(--sp-1) var(--sp-2)', background: 'var(--input-bg)', border: '1px solid var(--input-border)', borderRadius: 'var(--radius-sm)' }}
          />
          <button type="submit" className="btn-primary" disabled=${inputBusy || !login.inputText.trim()}>
            응답 전송
          </button>
          <button type="button" className="btn-ghost" disabled=${inputBusy} onClick=${() => void login.sendEnter()}>
            Enter 전송
          </button>
        </form>
      `}

      ${receipt.outputTail && html`
        <details>
          <summary style=${{ cursor: 'pointer', fontSize: 'var(--fs-11)', color: 'var(--fg-2)' }}>CLI 로그인 출력 로그</summary>
          <pre className="mono" style=${{ margin: 'var(--sp-1) 0 0', padding: 'var(--sp-2)', background: 'var(--bg-0)', border: '1px solid var(--line-1)', borderRadius: 'var(--radius-sm)', fontSize: 'var(--fs-11)', maxHeight: '180px', overflow: 'auto', whiteSpace: 'pre-wrap' }}>
            ${receipt.outputTail}
          </pre>
        </details>
      `}

      <div style=${{ display: 'flex', gap: 'var(--sp-2)' }}>
        ${receipt.loginId && html`
          <${RefreshButton} label="영수증 상태 새로고침" onRefresh=${login.refresh} />
        `}
        ${onVerify !== null && receipt.accountRef && html`
          <button
            type="button"
            className="btn-primary"
            onClick=${() => onVerify(receipt.integrationId, receipt.accountRef ?? '')}
          >
            계정 검증
          </button>
        `}
      </div>
    </section>
  `
}
