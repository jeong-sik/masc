import { useCallback, useId, useLayoutEffect, useRef, useState, type KeyboardEvent, type SyntheticEvent } from 'react'
import { html } from '../../lib/html'
import { isDismissEscape, isUnmodifiedKeyDown } from '../../lib/keyboard'
import { DEFAULT_ACCOUNT } from '../../lib/oauth-account'
import { loginApp, type OAuthAppRequirement, type OAuthProviderApp } from '../../lib/oauth-provider-apps'
import type { OAuthClientSetup, OAuthSetupStep } from '../../lib/oauth-client-setup'
import { copyToClipboard } from './copyable-code'
import { GoogleOAuthImport } from './google-oauth-import'
import type { GoogleWebClient } from '../../lib/google-workspace'
import './oauth-client.css'

interface LoginProps {
  readonly providerLabel: string
  readonly showKeeperLabel?: boolean
  readonly names: readonly string[]
  readonly apps: readonly OAuthProviderApp[]
  readonly onLogin: (name?: string) => void
}

/** Even the first name forces a new registration. Automatic login can use
 * a saved app or MASC's client metadata document without registering. */
export function useRegistrationChoice(options: readonly string[], app: OAuthProviderApp | undefined) {
  const [choice, setChoice] = useState<string>()
  const selected = choice && options.includes(choice) ? choice : undefined
  useLayoutEffect(() => {
    if (selected !== choice) setChoice(undefined)
  }, [choice, selected])
  return { hasApp: app?.state !== 'none', options, selected, setChoice }
}

/** An empty selection lets the server choose the client for this account. */
export function OAuthRegistrationChoice({ providerLabel, registration }: {
  readonly providerLabel: string
  readonly registration: ReturnType<typeof useRegistrationChoice>
}) {
  const { hasApp, options, selected, setChoice } = registration
  if (!options.length) return null
  return html`
    <label className="ap-registration-choice">
      등록 이름
      <select className="ap-input" aria-label=${`${providerLabel} 등록 이름`}
        value=${selected ?? ''}
        onChange=${(e: SyntheticEvent<HTMLSelectElement>) => setChoice(e.currentTarget.value || undefined)}>
        <option value="">${hasApp ? '자동 · 저장된 앱 우선' : '자동'}</option>
        ${options.map(name => html`
          <option key=${name} value=${name}>새 등록 · ${name}</option>
        `)}
      </select>
      ${hasApp && selected && html`<span role="note">이번 연결은 저장된 앱 대신 새 앱으로 권한을 요청합니다.</span>`}
    </label>
  `
}

export function OAuthConnectButton({ providerLabel, showKeeperLabel, names, apps, onLogin }: LoginProps) {
  const registration = useRegistrationChoice(names, loginApp(apps, DEFAULT_ACCOUNT))
  const action = showKeeperLabel ? 'Keeper 연결' : '연결'
  return html`
    <${OAuthRegistrationChoice} providerLabel=${providerLabel} registration=${registration} />
    <button type="button" className="btn-primary" aria-label=${`${providerLabel} ${action}`}
      onClick=${() => onLogin(registration.selected)}>${action}</button>
  `
}

export interface OAuthClientDraft {
  readonly provider: string
  readonly providerLabel: string
  readonly clientGroup?: string
  readonly requirement?: OAuthAppRequirement
  readonly apps: readonly OAuthProviderApp[]
  /**
   * The account name the app is filed under. A Google app in personal mode
   * signs in only the account that made it, so each Google account gets its
   * own; an account without one logs in with the `default` account's app.
   */
  readonly account: string
  /** Account names the screen already knows, offered while typing. */
  readonly accountChoices?: readonly string[]
  /** Why the apps filed under other accounts could not be listed. */
  readonly accountsProblem?: string
  readonly clientId: string
  readonly clientSecret: string
  /** Omit untouched scopes to keep the same app's restrictions.
   * An explicit empty string asks for the published scopes. */
  readonly scopes: string | undefined
  readonly callbackUrl: string | null
  readonly callbackProblem: string | null
  /** The provider's own instructions for making the app, when it declares them. */
  readonly setup: OAuthClientSetup | null
}

export function emptyOAuthClientFields() {
  return { clientId: '', clientSecret: '', scopes: undefined }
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

/** Whether a guide draws the callback address itself, so its form need not show it again. */
function setupShowsCallback(setup: OAuthClientSetup | null): boolean {
  return setup?.steps.some(step => step.look === 'type_in' && step.entry.kind === 'callback_url') ?? false
}

interface SetupGuideProps {
  readonly providerLabel: string
  readonly setup: OAuthClientSetup
  readonly callbackUrl: string | null
  readonly compact?: boolean
}

// Each step carries a small drawing of the control the provider's page shows
// for it, labelled as that page labels it, so the operator can match the two
// by eye. The drawing is text, not an image: it stays right when the address
// changes and a screen reader reads it.
function StepShot({ step, callbackUrl, onCopy }: {
  readonly step: OAuthSetupStep
  readonly callbackUrl: string | null
  readonly onCopy: (url: string) => void
}) {
  switch (step.look) {
    case 'type_in': {
      const value = step.entry.kind === 'text' ? step.entry.text : callbackUrl
      return html`
        <div className="ap-oauth-shot">
          ${step.button && html`<span className="ap-oauth-shot-button">${step.button}</span>`}
          <span className="ap-oauth-shot-label">${step.field}</span>
          <span className="ap-oauth-shot-row">
            <span className="ap-oauth-shot-input" dir="auto">
              ${value ?? 'Callback URL을 아직 알 수 없습니다.'}
            </span>
            ${step.entry.kind === 'callback_url' && callbackUrl && html`
              <button type="button" className="btn-ghost" onClick=${() => onCopy(callbackUrl)}>복사</button>
            `}
          </span>
        </div>
      `
    }
    case 'tick':
      return html`
        <div className="ap-oauth-shot ap-oauth-shot-inline">
          <span className="ap-oauth-shot-check" aria-hidden="true">✓</span>
          <span>${step.field}</span>
        </div>
      `
    case 'press':
      return html`
        <div className="ap-oauth-shot ap-oauth-shot-inline">
          <span className="ap-oauth-shot-button ap-oauth-shot-primary">${step.field}</span>
        </div>
      `
    case 'copy_back':
      return html`
        <div className="ap-oauth-shot">
          ${step.fields.map(field => html`
            <span key=${field} className="ap-oauth-shot-row">
              <span className="ap-oauth-shot-label">${field}</span>
              <span className="ap-oauth-shot-input ap-oauth-shot-muted">복사 ↓</span>
            </span>
          `)}
        </div>
      `
  }
}

/** The steps a provider declares for making its app, each drawn the way the provider's page shows it. */
function OAuthClientSetupGuide({ providerLabel, setup, callbackUrl, compact = false }: SetupGuideProps) {
  const [copyResult, setCopyResult] = useState('')
  const [expanded, setExpanded] = useState(false)
  const detailed = !compact || expanded
  const guideId = useId()
  const copy = async (url: string) => {
    setCopyResult(await copyToClipboard(url) ? 'Callback URL을 복사했습니다.' : 'Callback URL을 복사할 수 없습니다. 직접 선택해 복사하세요.')
  }
  const pastesBack = setup.steps.some(step => step.look === 'copy_back')
  return html`
    <div className="ap-oauth-setup">
      <ol className="ap-oauth-guide" id=${guideId} aria-label=${`${providerLabel} 앱 만드는 순서`}>
        <li>
          <span className="ap-oauth-say">
            <a href=${setup.url} target="_blank" rel="noopener noreferrer">
              ${providerLabel} 앱 만들기 페이지 열기 ↗
            </a>
          </span>
        </li>
        ${setup.steps.map((step, index) => detailed || (step.look === 'type_in' && step.entry.kind === 'callback_url') ? html`
          <li key=${index}>
            <span className="ap-oauth-say">${step.say}</span>
            <${StepShot} step=${step} callbackUrl=${callbackUrl} onCopy=${(url: string) => void copy(url)} />
          </li>
        ` : null)}
        ${detailed && !pastesBack && html`<li><span className="ap-oauth-say">만든 Client ID와 Client Secret을 아래에 붙여 넣고 저장하세요.</span></li>`}
      </ol>
      <span role="status" className="ap-oauth-copy-result">${copyResult}</span>
      ${compact && html`
        <div className="ap-service-actions">
          <button type="button" className="btn-ghost" aria-controls=${guideId} aria-expanded=${expanded}
            onClick=${() => setExpanded(!expanded)}>${expanded ? '단계 접기' : '앱 만들기 전체 단계'}</button>
          ${!expanded && html`<span className="ap-service-note">웹 애플리케이션에서 AI 에이전트 사용을 선택하세요.</span>`}
        </div>
      `}
      ${detailed && setup.limits.length > 0 && html`
        <div className="ap-oauth-limits" role="note" aria-label="이렇게 만든 앱의 한계">
          <strong>알아 둘 것</strong>
          <ul>${setup.limits.map((limit, index) => html`<li key=${index}>${limit}</li>`)}</ul>
        </div>
      `}
    </div>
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

function googleScopeHint({ clientId, scopes }: OAuthClientDraft) {
  if (!clientId.trim()) return '이 계정의 Google 서비스는 권한 설정을 공유합니다.'
  if (scopes === undefined) return '계정과 Client ID가 같으면 기존 권한 제한을 유지합니다. 새 앱은 서비스별로 공개된 권한을 요청합니다.'
  if (!scopes.trim()) return '빈칸으로 저장하면 기존 제한이 해제되고 각 서비스가 공개한 권한을 요청합니다.'
  return '입력한 권한 범위를 이 계정의 모든 Google 서비스에 적용합니다.'
}

export function OAuthClientForm({ draft, busy, focus, onEdit, onSubmit, onClose }: ClientFormProps) {
  const scopeId = useId()
  const googleScopeId = useId()
  const accountHintId = useId()
  const accountListId = useId()
  const [copyResult, setCopyResult] = useState('')
  const google = draft.clientGroup === 'google'
  // Saving a new app cannot borrow another account's secret, even when
  // signing in under that name would have used the default app.
  const filed = draft.apps.find(app => app.account === draft.account.trim())
  const needsSecret = draft.requirement === 'client_id_and_secret'
    && (filed ? filed.state === 'none' || filed.state === 'problem' : !draft.accountsProblem)
  const describedBy = google ? `${scopeId} ${googleScopeId}` : scopeId
  const close = () => {
    if (busy) return
    focus.restoreOnClose()
    onClose()
  }
  const edit = (key: 'account' | 'clientId' | 'clientSecret' | 'scopes') => (event: SyntheticEvent<HTMLInputElement>) => {
    if (busy) return
    const value = event.currentTarget.value
    if (key === 'account' && value !== draft.account) {
      onEdit({ ...draft, account: value, ...emptyOAuthClientFields() })
      return
    }
    onEdit({ ...draft, [key]: value })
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
        ${google
          ? '이 계정의 Google 앱을 모든 Keeper가 공유합니다.'
          : '같은 클라이언트 그룹의 모든 서비스와 Keeper가 이 계정으로 로그인할 때 씁니다. 같은 앱의 Scopes를 수정하지 않으면 기존 권한 범위를 유지합니다. 새 앱에서 비워 두거나 직접 지우면 서비스가 공개한 권한 전체를 요청할 수 있습니다.'}
        ${' '}${needsSecret ? '이 앱은 Client Secret이 필요합니다.' : 'Client ID가 같으면 Client Secret을 비워 두어도 저장된 값을 그대로 씁니다.'}
      </p>
      ${draft.callbackUrl && !setupShowsCallback(draft.setup) && html`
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
      ${draft.setup && html`
        <${OAuthClientSetupGuide} providerLabel=${draft.providerLabel} setup=${draft.setup} callbackUrl=${draft.callbackUrl}
          compact=${google} />
      `}
      <label className="ap-field">
        <span>계정</span>
        <input className="ap-input mono" required readOnly=${busy} list=${accountListId}
          autoComplete="off" spellCheck=${false}
          aria-describedby=${accountHintId} value=${draft.account} onInput=${edit('account')} />
        <datalist id=${accountListId}>
          ${(draft.accountChoices ?? []).map(name => html`<option key=${name} value=${name} />`)}
        </datalist>
      </label>
      <p id=${accountHintId} className="ap-service-note">
        ${google
          ? 'Google 개인용 앱은 계정마다 등록하세요.'
          : '계정마다 앱이 따로 있어야 할 때만 바꾸세요. 자기 앱이 없는 계정은 default 앱으로 로그인합니다.'}
        ${' '}계정을 바꾸면 입력한 앱 정보가 지워집니다.
      </p>
      ${draft.accountsProblem && html`
        <div className="ap-error" role="alert">다른 계정의 앱 목록을 읽지 못했습니다 · ${draft.accountsProblem}</div>
      `}
      ${google && draft.callbackUrl && html`
        <${GoogleOAuthImport} key=${draft.account} callbackUrl=${draft.callbackUrl} busy=${busy}
          onImport=${(client: GoogleWebClient) => onEdit({ ...draft, ...client, scopes: undefined })} />
      `}
      <label className="ap-field">
        <span>OAuth Client ID</span>
        <input className="ap-input mono" ref=${focus.input} required readOnly=${busy}
          value=${draft.clientId} onInput=${edit('clientId')} />
      </label>
      <label className="ap-field">
        <span>OAuth Client Secret</span>
        <input type="password" className="ap-input" autoComplete="new-password" readOnly=${busy} required=${needsSecret}
          aria-describedby=${scopeId} value=${draft.clientSecret} onInput=${edit('clientSecret')} />
      </label>
      <label className="ap-field">
        <span>OAuth Scopes</span>
        <input className="ap-input mono" placeholder="공백으로 구분" readOnly=${busy}
          aria-describedby=${describedBy} value=${draft.scopes ?? ''} onInput=${edit('scopes')} />
      </label>
      ${google && html`
        <p id=${googleScopeId} className="ap-service-note" role="status">${googleScopeHint(draft)}</p>
      `}
      <button type="submit" className="btn-primary" aria-disabled=${busy} aria-describedby=${describedBy}>
        ${busy ? '저장 중…' : '공용 앱 저장'}
      </button>
    </form>
  `
}
