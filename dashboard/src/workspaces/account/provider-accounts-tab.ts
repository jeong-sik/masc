/**
 * Account → 제공자 계정: the provider subscriptions and keys a signed-in
 * member connects for their own Keeper turns.
 *
 * - Reads GET /api/v1/auth/provider-accounts (the person's accounts) and
 *   GET /api/v1/auth/integrations (what each provider takes: a login, a key).
 * - A key goes to POST /api/v1/setup/accounts/key { integration_id, key }; a
 *   login streams /api/v1/setup/accounts/login*. A completed login is checked
 *   against a model at once when the provider names one.
 * - POST /api/v1/setup/accounts/verify ({@link CheckRequest}) checks an account;
 *   DELETE /api/v1/setup/accounts/key/<ref> removes a key.
 *
 * The host's provider keys are an Admin's, in Settings → Providers & Models.
 */

import { html } from '../../lib/html'
import { useEffect, useMemo, useRef, useState, type ReactElement, type SyntheticEvent } from 'react'
import {
  apiMutate,
  authSession,
  canAccessAdmin,
  canAccessMemberWorkspace,
  currentSessionEpoch,
  isEpochCurrent,
  refreshSessionCsrf,
  sessionEpoch,
} from '../../core'
import { settingsSectionPath } from '../../routes/paths'
import { RefreshButton } from '../../components/primitives'
import { pushShellToast } from '../../shell/shell-state'
import { checkDeadlineMs, checkPath, readChecked, type Checked, type CheckRequest } from './account-check'
import { addPath, keyAddRefusalNeedsRefresh, readKeyAddAnswer, type Sent } from './account-key-add'
import { keyConnectableRows, personConnectRows, PersonConnectList } from './person-connect'
import { LoginPanel } from '../provider-credentials/login-panel'
import { useProviderLogin } from '../provider-credentials/login-flow'
import { PersonalKeyForm, type PersonalKeyFormValue } from './personal-key-form'
import './account-ux.css'
import {
  AccountFilterBar,
  matchesAccountQuery,
  useAccountListNav,
  useAccountSlashSearchFocus,
} from './account-keyboard'
import { loadProviderAccounts, useProviderAccountsRead } from './provider-accounts-read'
import {
  accountName,
  accountNumbersOf,
  accountPhrase,
  listedModel,
  providerAccountRefOf,
  providerAccountSearchFields,
  ProviderAccountList,
} from './provider-account-list'

type Busy = 'save-key' | `verify:${string}` | `remove:${string}`

export interface ProviderAccountsTabProps {
  readonly onNavigate?: (path: string) => void
}

export function ProviderAccountsTab(props: ProviderAccountsTabProps = {}): ReactElement {
  const session = authSession.value
  const epoch = sessionEpoch.value
  const { accountsObs, integrationsObs, accounts, integrations } = useProviderAccountsRead()
  const [keyForm, setKeyForm] = useState<PersonalKeyFormValue | null>(null)
  const [busy, setBusy] = useState<Busy | null>(null)
  const [banner, setBanner] = useState<string | null>(null)
  const [query, setQuery] = useState('')
  const mountedRef = useRef(true)
  const sectionRef = useRef<HTMLElement | null>(null)
  const searchInputRef = useRef<HTMLInputElement | null>(null)

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
    }
  }, [])

  useEffect(() => {
    setKeyForm(null)
    setBanner(null)
    setBusy(null)
  }, [epoch, session.kind])

  const connectRows = useMemo(() => {
    const connected = new Set<string>()
    for (const acc of accounts) {
      const pid = acc.integration_id ?? acc.provider
      if (pid) connected.add(pid)
    }
    return personConnectRows(integrations, connected)
  }, [integrations, accounts])
  const keyRows = useMemo(() => keyConnectableRows(connectRows), [connectRows])
  const numbers = useMemo(() => accountNumbersOf(accounts), [accounts])
  const phraseOf = (integrationId: string, ref: string) =>
    accountPhrase(accountName(integrationId, integrations), numbers.get(ref))

  const verify = async (providerId: string, providerAccountId: string | undefined, model: string | null) => {
    if (!canAccessMemberWorkspace(authSession.peek())) return
    const acctId = (providerAccountId ?? '').trim()
    const account = phraseOf(providerId, acctId)
    if (!acctId) {
      setBanner(`${account}을 찾지 못해 검증하지 않았습니다.`)
      return
    }
    if (model === null) {
      setBanner(`${account}을 검증할 모델을 지정하세요. 계정 행의 검증에서 모델을 입력합니다.`)
      return
    }
    const startEpoch = currentSessionEpoch()
    setBusy(`verify:${acctId}`)
    setBanner(null)
    const request: CheckRequest = { provider_account_id: acctId, model, effort: null, thinking: null }
    const res = await apiMutate<Checked>(
      'POST',
      checkPath,
      request,
      {
        timeoutMs: checkDeadlineMs,
        decode: (raw) => {
          const checked = readChecked(raw)
          if (checked === null) throw new Error('서버 검증 응답 형식을 읽지 못했습니다.')
          return checked
        },
      },
    )
    if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
    setBusy(null)
    if (!res.ok) {
      if (res.error.kind === 'aborted' || res.error.kind === 'epoch_stale') return
      const msg = `${account}을 ${model} 모델로 검증하지 못했습니다: ${res.error.message}`
      setBanner(msg)
      pushShellToast(msg, 'error')
      if (res.error.kind === 'decode' || res.error.kind === 'timeout' || res.error.kind === 'network') {
        void loadProviderAccounts('manual')
      }
      return
    }
    const checked = res.value
    if (checked.kind === 'failed') {
      const reason = checked.reason?.trim() ?? ''
      const detail = reason.length > 0
        ? reason
        : checked.failure === 'unrecognised'
          ? '모델 검증에 실패했습니다.'
          : `검증 실패 코드: ${checked.failure}`
      const msg = `${account}이 ${model} 모델 검증을 통과하지 못했습니다: ${detail}`
      setBanner(msg)
      pushShellToast(msg, 'error')
      void loadProviderAccounts('manual')
      return
    }
    setBanner(null)
    const identity = checked.selectedModel === checked.observedModel
      ? checked.observedModel
      : `${checked.selectedModel} → ${checked.observedModel}`
    pushShellToast(`${account}에서 ${identity} 모델의 응답과 도구 결과 수신을 확인했습니다.`, 'success')
    void loadProviderAccounts('manual')
  }

  const login = useProviderLogin({
    scope: 'personal',
    allowed: canAccessMemberWorkspace,
    onFailure: setBanner,
    onClearFailure: () => setBanner(null),
    onComplete: (integrationId, accountRef) => {
      void loadProviderAccounts('manual')
      const model = listedModel(integrationId, integrations)
      if (accountRef && model !== null) void verify(integrationId, accountRef, model)
    },
  })

  const saveKey = async (ev: SyntheticEvent) => {
    ev.preventDefault()
    if (!keyForm || !keyForm.providerId.trim() || !keyForm.secret.trim()) return
    if (!canAccessMemberWorkspace(authSession.peek())) return
    const startEpoch = currentSessionEpoch()
    const providerId = keyForm.providerId.trim()
    setBusy('save-key')
    setBanner(null)
    const result = await apiMutate<unknown>('POST', addPath, {
      integration_id: providerId,
      key: keyForm.secret.trim(),
    })
    if (!isEpochCurrent(startEpoch)) return
    const sent: Sent = result.ok
      ? readKeyAddAnswer(200, result.value)
      : result.error.status === null
        ? { kind: 'unreachable' }
        : readKeyAddAnswer(result.error.status, result.error.body)
    if (sent.kind === 'signed_out') {
      if (mountedRef.current) {
        setBusy(null)
        setKeyForm(null)
        setBanner('세션이 만료되었습니다. 다시 로그인한 뒤 키를 등록하세요.')
      }
      void refreshSessionCsrf()
      return
    }
    const uncertain = sent.kind === 'unreachable' || sent.kind === 'unreadable' || sent.kind === 'server_failed'
    const refresh = sent.kind === 'stored' || uncertain
      || (sent.kind === 'refused' && keyAddRefusalNeedsRefresh(sent.code))
    if (!mountedRef.current) {
      if (refresh) void loadProviderAccounts('manual')
      return
    }
    setBusy(null)
    if (sent.kind === 'stored') {
      setKeyForm(null)
      pushShellToast(`${providerId} 개인 API 키가 등록되었습니다.`, 'success')
    } else if (uncertain) {
      setKeyForm((form) => form && { ...form, secret: '' })
      setBanner('개인 API 키가 등록됐는지 확인하지 못했습니다. 다시 등록하기 전에 계정 목록을 확인하세요.')
    } else {
      const { reason, accountId } = sent
      const detail = reason ?? (result.ok ? '응답을 확인하지 못했습니다.' : result.error.message)
      setBanner(`키 저장 실패: ${detail}${accountId ? ` (계정 ${accountId})` : ''}`)
    }
    if (refresh) void loadProviderAccounts('manual')
  }

  const removeKey = async (id: string, integrationId: string) => {
    if (!canAccessMemberWorkspace(authSession.peek())) return
    const account = phraseOf(integrationId, id)
    const startEpoch = currentSessionEpoch()
    setBusy(`remove:${id}`)
    setBanner(null)
    const res = await apiMutate<unknown>('DELETE', `/api/v1/setup/accounts/key/${encodeURIComponent(id)}`)
    if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
    setBusy(null)
    if (!res.ok) {
      setBanner(`${account}을 제거하지 못했습니다: ${res.error.message}`)
      return
    }
    pushShellToast(`${account}을 제거했습니다.`, 'success')
    void loadProviderAccounts('manual')
  }

  const anyBusy = busy !== null || login.busy !== null
  const filteredAccounts = useMemo(
    () => accounts.filter((acc, i) => matchesAccountQuery(query, providerAccountSearchFields(acc, integrations, `acct-${i}`))),
    [accounts, integrations, query],
  )
  const filteredRefs = useMemo(
    () => filteredAccounts.map((acc, i) => {
      const pid = acc.integration_id ?? acc.provider ?? acc.provider_account_id ?? acc.id ?? `acct-${i}`
      return providerAccountRefOf(acc, pid)
    }),
    [filteredAccounts],
  )

  useAccountSlashSearchFocus(searchInputRef, accounts.length > 0)
  const { cursorKey, clearCursor } = useAccountListNav({
    keys: filteredRefs,
    rowAttr: 'data-provider-account-ref',
    containerRef: sectionRef,
    enabled: filteredAccounts.length > 0,
  })

  useEffect(() => {
    setQuery('')
    clearCursor()
  }, [epoch, session.kind, clearCursor])

  return html`
    <div className="ap-acct-stack" data-testid="account-provider-accounts">
      ${banner !== null && html`<div role="alert" className="ap-error">${banner}</div>`}
      ${accountsObs.kind === 'failed' && html`
        <div className="ap-error" role="alert">개인 제공자 계정 조회 실패: ${accountsObs.error.message}</div>
      `}
      ${integrationsObs.kind === 'failed' && html`
        <div className="ap-error" role="alert">제공자 연동 목록 조회 실패: ${integrationsObs.error.message}</div>
      `}

      ${keyForm !== null && html`
        <${PersonalKeyForm}
          value=${keyForm}
          keyRows=${keyRows}
          saving=${busy === 'save-key'}
          onProvider=${(providerId: string) => setKeyForm((prev) => (prev ? { ...prev, providerId } : prev))}
          onSecret=${(secret: string) => setKeyForm((prev) => (prev ? { ...prev, secret } : prev))}
          onClose=${() => setKeyForm(null)}
          onSubmit=${saveKey}
        />
      `}

      ${login.receipt !== null && html`
        <${LoginPanel}
          login=${login}
          receipt=${login.receipt}
          onFailure=${setBanner}
          onVerify=${(integrationId: string, accountRef: string) => void verify(integrationId, accountRef, listedModel(integrationId, integrations))}
        />
      `}

      <section ref=${sectionRef} className="ap-card" data-testid="personal-provider-accounts-section">
        <header className="ap-card-head">
          <div>
            <div style=${{ display: 'flex', alignItems: 'center', gap: 'var(--sp-2)', flexWrap: 'wrap' }}>
              <h2 className="ap-card-title">내 제공자 계정 (${accounts.length})</h2>
              <span className="ap-badge" data-testid="personal-provider-scope-badge">개인 전용 (BYOK) · 내 Person Keeper만 사용</span>
            </div>
            <p className="ap-card-sub">
              내 개인 Keeper 턴에만 쓰는 구독과 API 키입니다. 서버 공용 Keeper·판단 레인이 쓸 새 프로바이더(OpenAI 등)와 모델은 호스트 설정(runtime.toml)에 먼저 선언되어야 이 목록에서도 선택할 수 있습니다.
            </p>
          </div>
          <div style=${{ display: 'flex', gap: 'var(--sp-2)', flexWrap: 'wrap' }}>
            ${canAccessAdmin(session) && props.onNavigate && html`
              <button
                type="button"
                className="btn-ghost"
                data-testid="goto-host-providers-settings"
                onClick=${() => props.onNavigate?.(settingsSectionPath('providers'))}
              >
                호스트 프로바이더 · 모델 설정 →
              </button>
            `}
            <button
              type="button"
              className="btn-primary"
              onClick=${() => setKeyForm({ providerId: keyRows[0]?.integrationId ?? '', secret: '' })}
            >
              + API 키 등록
            </button>
            <${RefreshButton} onRefresh=${() => loadProviderAccounts('manual')} />
          </div>
        </header>

        ${integrationsObs.kind === 'value' && html`
          <${PersonConnectList}
            rows=${connectRows}
            busy=${anyBusy}
            onLogin=${(id: string) => void login.start(id)}
            onKey=${(id: string) => setKeyForm({ providerId: id, secret: '' })}
          />
        `}

        ${accounts.length > 0 && html`
          <${AccountFilterBar}
            inputRef=${searchInputRef}
            value=${query}
            onChange=${setQuery}
            shown=${filteredAccounts.length}
            total=${accounts.length}
            label="제공자 계정 필터"
            placeholder="제공자 계정 필터 (이름, ID, 연결 방식, 상태)"
            testId="provider-accounts-filter-bar"
          />
          <p className="ap-acct-filter-hint">J / K 이동 · / 필터</p>
        `}

        ${accounts.length === 0
          ? (accountsObs.kind === 'failed'
            ? null
            : html`<div className="dtable-absent">${accountsObs.kind === 'loading'
              ? '불러오는 중…'
              : integrationsObs.kind === 'value'
                ? '연결된 개인 제공자 계정이 없습니다. 위 목록에서 구독을 연결하세요.'
                : '연결된 개인 제공자 계정이 없습니다.'}</div>`)
          : filteredAccounts.length === 0
            ? html`<div className="dtable-absent">검색 조건에 맞는 제공자 계정이 없습니다.</div>`
            : html`
              <${ProviderAccountList}
                accounts=${filteredAccounts}
                integrations=${integrations}
                cursorRef=${cursorKey}
                onVerify=${(integrationId: string, ref: string | undefined, model: string) => void verify(integrationId, ref, model)}
                onLogin=${(integrationId: string) => void login.start(integrationId)}
                onRemove=${(ref: string, integrationId: string) => void removeKey(ref, integrationId)}
              />
            `}
      </section>
    </div>
  `
}
