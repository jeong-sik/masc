/**
 * What one running CLI OAuth login shows: its id and state, the provider's
 * page and device code, the box for the text the CLI asks for, and the CLI's
 * last output.
 */

import { html } from '../../lib/html'
import { useId, useLayoutEffect, useRef, useState, type ReactElement, type SyntheticEvent } from 'react'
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

function loginStatus(receipt: LoginReceipt, cancelPending: boolean, inputBusy: boolean): string {
  if (cancelPending) return '로그인 취소 결과를 기다리고 있습니다.'
  switch (receipt.status) {
    case 'starting': return '로그인 연결 중'
    case 'running':
      if (!receipt.streaming) return '연결이 끊겼습니다. 영수증을 새로고침해 결과를 확인하세요.'
      return inputBusy ? '입력을 전달하고 있습니다.' : '로그인 진행 중'
    case 'complete': return '로그인 완료'
    case 'cancelled': return '로그인이 취소됐습니다. 저장된 인증 정보는 별도로 확인하세요.'
    case 'failed': return '로그인 실패'
    case 'interrupted': return '로그인 중단'
    default: return receipt.status
  }
}

export function LoginPanel({ login, receipt, onFailure, onVerify }: LoginPanelProps): ReactElement {
  // The code copied last, by login: a new login's code shows as not copied.
  const [copiedCode, setCopiedCode] = useState<string | null>(null)
  const codeKey = `${receipt.loginId}:${receipt.deviceCode ?? ''}`
  const running = receipt.streaming && receipt.status === 'running' && !!receipt.loginId
  const inputBusy = login.busy === 'login-input' || !receipt.inputReady || login.cancelPending
  const hintId = useId()
  const title = useRef<HTMLHeadingElement>(null)
  const response = useRef<HTMLInputElement>(null)
  const status = useRef<HTMLSpanElement>(null)
  const focusedControl = useRef<HTMLElement | null>(null)
  useLayoutEffect(() => {
    if (receipt.status === 'starting') title.current?.focus()
  }, [receipt.status])
  useLayoutEffect(() => {
    const previous = focusedControl.current
    if (!previous) return
    const doc = previous.ownerDocument
    if (doc.activeElement !== doc.body && doc.activeElement !== previous) return
    if (!running && !previous.isConnected) status.current?.focus()
    else if (running && inputBusy && previous.matches('button:disabled')) response.current?.focus()
  }, [running, inputBusy])
  return html`
    <section
      className="wka-card"
      data-testid="setup-login-panel"
      onFocus=${(e: SyntheticEvent) => { focusedControl.current = e.target as HTMLElement }}
      style=${{ borderColor: 'var(--info-border)', background: 'var(--info-soft)', display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)' }}
    >
      <div className="wka-h">
        <h3 ref=${title} tabIndex=${-1} style=${{ overflowWrap: 'anywhere' }}>CLI OAuth 로그인 · ${receipt.integrationId}</h3>
        <div style=${{ display: 'flex', flexWrap: 'wrap', gap: 'var(--sp-2)' }}>
          ${running && html`
            <button type="button" className="btn-ghost" aria-disabled=${login.cancelPending}
              style=${{ color: 'var(--err-fg)' }} onClick=${() => void login.cancel()}>
              로그인 취소
            </button>
          `}
          <button type="button" className="btn-ghost" onClick=${login.dismiss}>닫기</button>
        </div>
      </div>

      <span role="status" ref=${status} tabIndex=${-1}>${loginStatus(receipt, login.cancelPending, inputBusy)}</span>

      ${(receipt.authUrl || receipt.deviceCode) && html`
        <div style=${{ display: 'flex', alignItems: 'center', gap: 'var(--sp-2)', flexWrap: 'wrap', padding: 'var(--sp-2)', borderRadius: 'var(--radius-sm)', background: 'var(--bg-1)', border: '1px solid var(--line-quiet)' }}>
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

      ${running && html`
        <span id=${hintId} className="ap-muted">CLI에서 응답을 요청할 때만 입력하세요.</span>
        <form
          data-testid="setup-login-input-form"
          aria-busy=${inputBusy}
          onSubmit=${login.submitInput}
          style=${{ display: 'flex', gap: 'var(--sp-2)', flexWrap: 'wrap', alignItems: 'center' }}
        >
          <input
            ref=${response}
            type="text"
            aria-label="CLI 로그인 응답 입력"
            aria-describedby=${hintId}
            readOnly=${login.cancelPending}
            autoComplete="off"
            placeholder="인증 코드 또는 응답"
            value=${login.inputText}
            onInput=${(e: SyntheticEvent) => login.setInputText((e.target as HTMLInputElement).value)}
            className="mono"
            style=${{ flex: '1 1 220px', minWidth: 0, padding: 'var(--sp-1) var(--sp-2)', background: 'var(--input-bg)', border: '1px solid var(--input-edge-border)', borderRadius: 'var(--radius-sm)' }}
          />
          <button type="submit" className="btn-primary" disabled=${inputBusy || !login.inputText.trim()}>
            응답 전송
          </button>
          <button type="button" className="btn-ghost" disabled=${inputBusy} onClick=${() => void login.sendEnter()}>
            Enter 전송
          </button>
        </form>
      `}

      <details>
        <summary>로그인 연결 정보</summary>
        <div className="mono" style=${{ fontSize: 'var(--fs-12)', display: 'flex', flexWrap: 'wrap', gap: 'var(--sp-3)', overflowWrap: 'anywhere' }}>
          <span>login_id: ${receipt.loginId || '연결 중…'}</span>
          <span>상태: ${receipt.status}${receipt.streaming ? ' (SSE 실시간)' : ''}</span>
          ${!receipt.streaming && receipt.status === 'running' && receipt.message && html`<span>${receipt.message}</span>`}
          ${receipt.authentication && html`<span>인증: ${receipt.authentication}</span>`}
          ${receipt.accountRef && html`<span>ref: ${receipt.accountRef.slice(0, 12)}…</span>`}
        </div>
      </details>

      ${receipt.outputTail && html`
        <details>
          <summary style=${{ cursor: 'pointer', fontSize: 'var(--fs-11)', color: 'var(--fg-2)' }}>CLI 로그인 출력 로그</summary>
          <pre className="mono" style=${{ margin: 'var(--sp-1) 0 0', padding: 'var(--sp-2)', background: 'var(--bg-0)', border: '1px solid var(--line-quiet)', borderRadius: 'var(--radius-sm)', fontSize: 'var(--fs-11)', maxHeight: '180px', overflow: 'auto', whiteSpace: 'pre-wrap' }}>
            ${receipt.outputTail}
          </pre>
        </details>
      `}

      <div style=${{ display: 'flex', flexWrap: 'wrap', gap: 'var(--sp-2)' }}>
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
