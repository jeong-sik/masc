/**
 * Account → 제공자 계정: the provider subscriptions and keys a signed-in
 * member connects for their own Keeper turns.
 *
 * - Reads GET /api/v1/auth/provider-accounts (the person's accounts) and
 *   GET /api/v1/auth/integrations (what each provider takes: a login, a key).
 * - A key goes to POST /api/v1/setup/accounts/key { integration_id, key }; a
 *   login streams /api/v1/setup/accounts/login*. A completed login is checked
 *   against a model at once when the provider names one.
 * - POST /api/v1/setup/accounts/verify { provider_account_id, model } checks
 *   an account; DELETE /api/v1/setup/accounts/key/<ref> removes a key.
 *
 * The host's provider keys are an Admin's, in Settings → 제공자.
 */

import { html } from '../../lib/html'
import { useEffect, useMemo, useRef, useState, type ReactElement, type SyntheticEvent } from 'react'
import {
  apiMutate,
  authSession,
  canAccessMemberWorkspace,
  currentSessionEpoch,
  isEpochCurrent,
  refreshSessionCsrf,
  sessionEpoch,
} from '../../core'
import { RefreshButton } from '../../components/primitives'
import { pushShellToast } from '../../shell/shell-state'
import { checkDeadlineMs, checkPath, readChecked, type Checked } from '../runtime/account-check'
import { addPath, keyAddRefusalNeedsRefresh, readKeyAddAnswer, type Sent } from '../runtime/account-key-add'
import { keyConnectableRows, personConnectRows, PersonConnectList } from '../runtime/person-connect'
import type { MultiAccountProviderAccount } from '../runtime/types'
import { LoginPanel } from '../provider-credentials/login-panel'
import { useProviderLogin } from '../provider-credentials/login-flow'
import { PersonalKeyForm, type PersonalKeyFormValue } from './personal-key-form'
import { loadProviderAccounts, useProviderAccountsRead } from './provider-accounts-read'

type Busy = 'save-key' | `verify:${string}` | `remove:${string}`

function accountStatusLabel(acc: MultiAccountProviderAccount): string {
  if (acc.removal) return `removal:${acc.removal}`
  if (acc.replacement) return `replacement:${acc.replacement}`
  if (acc.key) return `${acc.kind ?? 'key'} (${acc.key})`
  return acc.status ?? (acc.kind === 'login' ? 'login' : acc.verified ? 'verified' : 'active')
}

export function ProviderAccountsTab(): ReactElement {
  const session = authSession.value
  const epoch = sessionEpoch.value
  const { accountsObs, integrationsObs, accounts, integrations } = useProviderAccountsRead()
  const [keyForm, setKeyForm] = useState<PersonalKeyFormValue | null>(null)
  const [verifyModel, setVerifyModel] = useState('')
  const [busy, setBusy] = useState<Busy | null>(null)
  const [banner, setBanner] = useState<string | null>(null)
  const mountedRef = useRef(true)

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

  const modelFor = (integrationId: string): string => {
    const manual = verifyModel.trim()
    if (manual) return manual
    return integrations.find((i) => i.integration_id === integrationId)?.models[0] ?? ''
  }

  const verify = async (providerId: string, providerAccountId: string | undefined) => {
    if (!canAccessMemberWorkspace(authSession.peek())) return
    const acctId = (providerAccountId ?? '').trim()
    const model = modelFor(providerId)
    if (!acctId || !model) {
      setBanner(`계정 검증 실패 (${providerId}): provider_account_id와 검증할 모델명이 필요합니다.`)
      return
    }
    const startEpoch = currentSessionEpoch()
    setBusy(`verify:${acctId}`)
    setBanner(null)
    // Wire shape: lib/server/server_setup_account_login.ml requires
    // { provider_account_id, model } and answers HTTP 200 with
    // { verification: { schema, status, failure, ... }, runtime: ... | null }.
    const res = await apiMutate<Checked>(
      'POST',
      checkPath,
      { provider_account_id: acctId, model },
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
      const msg = `검증 실패 (${acctId} · ${model}): ${res.error.message}`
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
      const msg = `검증 실패 (${acctId} · ${model}): ${detail}`
      setBanner(msg)
      pushShellToast(msg, 'error')
      void loadProviderAccounts('manual')
      return
    }
    setBanner(null)
    pushShellToast(`${acctId} (${model}) 계정 검증 완료.`, 'success')
    void loadProviderAccounts('manual')
  }

  const login = useProviderLogin({
    scope: 'personal',
    allowed: canAccessMemberWorkspace,
    onFailure: setBanner,
    onClearFailure: () => setBanner(null),
    onComplete: (integrationId, accountRef) => {
      void loadProviderAccounts('manual')
      if (accountRef && modelFor(integrationId)) void verify(integrationId, accountRef)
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
        setBanner('세션이 만료됐어요. 다시 로그인한 뒤 키를 등록하세요.')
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
      setBanner('개인 API 키가 등록됐는지 확인하지 못했어요. 다시 등록하기 전에 계정 목록을 확인하세요.')
    } else {
      const { reason, accountId } = sent
      const detail = reason ?? (result.ok ? '응답을 확인하지 못했어요.' : result.error.message)
      setBanner(`키 저장 실패: ${detail}${accountId ? ` (계정 ${accountId})` : ''}`)
    }
    if (refresh) void loadProviderAccounts('manual')
  }

  const removeKey = async (id: string) => {
    if (!canAccessMemberWorkspace(authSession.peek())) return
    const startEpoch = currentSessionEpoch()
    setBusy(`remove:${id}`)
    setBanner(null)
    const res = await apiMutate<unknown>('DELETE', `/api/v1/setup/accounts/key/${encodeURIComponent(id)}`)
    if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
    setBusy(null)
    if (!res.ok) {
      setBanner(`삭제 실패 (${id}): ${res.error.message}`)
      return
    }
    pushShellToast(`${id} 자격 증명을 제거했습니다.`, 'success')
    void loadProviderAccounts('manual')
  }

  const anyBusy = busy !== null || login.busy !== null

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
          loginDisabled=${anyBusy}
          onProvider=${(providerId: string) => setKeyForm((prev) => (prev ? { ...prev, providerId } : prev))}
          onSecret=${(secret: string) => setKeyForm((prev) => (prev ? { ...prev, secret } : prev))}
          onClose=${() => setKeyForm(null)}
          onSubmit=${saveKey}
          onLogin=${(providerId: string) => void login.start(providerId)}
        />
      `}

      ${login.receipt !== null && html`
        <${LoginPanel}
          login=${login}
          receipt=${login.receipt}
          onFailure=${setBanner}
          onVerify=${(integrationId: string, accountRef: string) => void verify(integrationId, accountRef)}
        />
      `}

      <section className="ap-card" data-testid="personal-provider-accounts-section">
        <header className="ap-card-head">
          <div>
            <h2 className="ap-card-title">내 제공자 계정 (${accounts.length})</h2>
            <p className="ap-card-sub">내 Keeper 턴이 쓰는 구독과 API 키예요. 호스트 제공자 키는 Settings → 제공자에서 관리자가 관리해요.</p>
          </div>
          <div style=${{ display: 'flex', gap: 'var(--sp-2)', flexWrap: 'wrap' }}>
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

        <div style=${{ display: 'flex', alignItems: 'center', gap: 'var(--sp-2)', flexWrap: 'wrap' }}>
          <label style=${{ fontSize: 'var(--fs-12)', color: 'var(--fg-2)' }}>검증용 모델 (선택 시 우선 적용):</label>
          <input
            type="text"
            aria-label="검증할 모델 ID"
            placeholder="예: gpt-5-codex (비우면 통합 기본 모델)"
            value=${verifyModel}
            onInput=${(e: SyntheticEvent) => setVerifyModel((e.target as HTMLInputElement).value)}
            className="mono"
            style=${{ flex: '1 1 200px', minWidth: 0, minHeight: 'var(--btn-h, 32px)', padding: 'var(--sp-1) var(--sp-2)', background: 'var(--input-bg)', border: '1px solid var(--input-border)', borderRadius: 'var(--radius-sm)', fontSize: 'var(--fs-12)' }}
          />
        </div>

        ${integrationsObs.kind === 'value' && html`
          <${PersonConnectList}
            rows=${connectRows}
            busy=${anyBusy}
            onLogin=${(id: string) => void login.start(id)}
            onKey=${(id: string) => setKeyForm({ providerId: id, secret: '' })}
          />
        `}

        ${accounts.length === 0
          ? (accountsObs.kind === 'failed'
            ? null
            : html`<div className="dtable-absent">${accountsObs.kind === 'loading'
              ? '불러오는 중…'
              : integrationsObs.kind === 'value'
                ? '연결된 개인 제공자 계정이 없어요. 위 목록에서 구독을 연결해요.'
                : '연결된 개인 제공자 계정이 없어요.'}</div>`)
          : html`
              <div style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)' }}>
                ${accounts.map((acc, i) => {
                  const pid = acc.integration_id ?? acc.provider ?? acc.provider_account_id ?? acc.id ?? `acct-${i}`
                  const ref = acc.provider_account_id ?? acc.account_ref ?? acc.id ?? pid
                  return html`
                    <div key=${ref} style=${{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', gap: 'var(--sp-2)', padding: 'var(--sp-2)', border: '1px solid var(--line-1)', borderRadius: 'var(--radius-sm)', flexWrap: 'wrap' }}>
                      <div>
                        <div style=${{ fontWeight: 600, fontSize: 'var(--fs-13)' }}>${acc.display_name ?? acc.label ?? pid}</div>
                        <div className="mono" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)' }}>
                          ${ref} · ${accountStatusLabel(acc)}
                        </div>
                      </div>
                      <div style=${{ display: 'flex', gap: 'var(--sp-1)', flexWrap: 'wrap' }}>
                        <button type="button" className="btn-ghost" onClick=${() => void verify(pid, acc.provider_account_id ?? acc.account_ref)}>검증</button>
                        <button type="button" className="btn-ghost" onClick=${() => void login.start(pid)}>Re-auth</button>
                        ${acc.kind !== 'login' && html`
                          <button type="button" className="btn-ghost" onClick=${() => void removeKey(ref)} style=${{ color: 'var(--err-fg)' }}>제거</button>
                        `}
                      </div>
                    </div>
                  `
                })}
              </div>
            `}
      </section>
    </div>
  `
}
