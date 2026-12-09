/**
 * Settings → 제공자: the host's provider keys and CLI logins, which every
 * Keeper lane on this server may use. Admin only.
 *
 * - Reads GET /api/v1/setup/inventory (shared with Quotas and Keepers through
 *   one cache key).
 * - A key goes to POST /api/v1/setup/credential with the runtime.toml
 *   source_revision read from GET /api/v1/runtime/config/raw: a save without
 *   that revision is refused here, never sent with a made-up one.
 * - A CLI login streams /api/v1/setup/host-accounts/login*.
 *
 * A member's own subscriptions are in Account → 제공자 계정.
 */

import { html } from '../../lib/html'
import { useEffect, useRef, useState, type ReactElement, type SyntheticEvent } from 'react'
import {
  apiGet,
  authSession,
  canAccessAdmin,
  currentSessionEpoch,
  isEpochCurrent,
  sessionEpoch,
} from '../../core'
import { saveRuntimeSetupCredential } from '../../api/dashboard-runtime'
import { runtimeTomlSourceGeneration } from '../../lib/runtime-toml-source-generation'
import { ROUTE } from '../../routes/paths'
import { pushShellToast } from '../../shell/shell-state'
import { formatAccountEmailEntry } from '../runtime/quota-rest-groups'
import { loadSetupInventory, readSetupInventory } from '../runtime/setup-inventory-read'
import type { SetupAccountEmail, SetupIntegration } from '../runtime/types'
import { LoginPanel } from '../provider-credentials/login-panel'
import { useProviderLogin } from '../provider-credentials/login-flow'

const RAW_CONFIG_PATH = '/api/v1/runtime/config/raw'

/** The account line under a provider: its login email and the plan labels
 *  the client reports, or why the login file was not read. */
export function accountLine(row: SetupAccountEmail | undefined): string | null {
  return formatAccountEmailEntry(row)
}

interface KeyForm {
  readonly providerId: string
  readonly secret: string
}

interface SourceRevision {
  readonly revision: string
  readonly generation: number
}

function revisionOf(value: { readonly source_revision?: string }): string | null {
  const revision = typeof value.source_revision === 'string' ? value.source_revision.trim() : ''
  return revision.length > 0 ? revision : null
}

export function HostProvidersPanel({ onNavigate }: { readonly onNavigate: (path: string) => void }): ReactElement {
  const session = authSession.value
  const epoch = sessionEpoch.value
  const inventoryObs = readSetupInventory()
  const sourceGeneration = runtimeTomlSourceGeneration.value
  const [keyForm, setKeyForm] = useState<KeyForm | null>(null)
  const [sourceRevision, setSourceRevision] = useState<SourceRevision | null>(null)
  const [saving, setSaving] = useState(false)
  const [banner, setBanner] = useState<string | null>(null)
  const mountedRef = useRef(true)
  const rawConfigAbortRef = useRef<AbortController | null>(null)

  const reloadSourceRevision = () => {
    rawConfigAbortRef.current?.abort()
    const ctrl = new AbortController()
    rawConfigAbortRef.current = ctrl
    const readEpoch = currentSessionEpoch()
    const generation = runtimeTomlSourceGeneration.peek()
    void apiGet<{ readonly source_revision?: string }>(RAW_CONFIG_PATH, { signal: ctrl.signal }).then((res) => {
      if (!mountedRef.current || !isEpochCurrent(readEpoch) || ctrl.signal.aborted
        || generation !== runtimeTomlSourceGeneration.peek()) return
      const revision = res.ok ? revisionOf(res.value) : null
      if (revision !== null) setSourceRevision({ revision, generation })
    })
  }

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      rawConfigAbortRef.current?.abort()
    }
  }, [])

  useEffect(() => {
    setKeyForm(null)
    setBanner(null)
    setSourceRevision(null)
    setSaving(false)
    if (!canAccessAdmin(authSession.peek())) {
      rawConfigAbortRef.current?.abort()
      return
    }
    void loadSetupInventory('mount')
    reloadSourceRevision()
  }, [epoch, session.kind])

  // runtime.toml changed on the server: the revision this panel holds is old.
  const observedGeneration = useRef(sourceGeneration)
  useEffect(() => {
    if (sourceGeneration === observedGeneration.current) return
    observedGeneration.current = sourceGeneration
    if (canAccessAdmin(authSession.peek())) reloadSourceRevision()
  }, [sourceGeneration])

  const login = useProviderLogin({
    scope: 'host',
    allowed: canAccessAdmin,
    onFailure: setBanner,
    onClearFailure: () => setBanner(null),
    onComplete: () => {
      void loadSetupInventory('manual')
    },
  })

  const saveKey = async (ev: SyntheticEvent) => {
    ev.preventDefault()
    if (!keyForm || !keyForm.providerId.trim() || !keyForm.secret.trim()) return
    if (!canAccessAdmin(authSession.peek())) return
    const startEpoch = currentSessionEpoch()
    const providerId = keyForm.providerId.trim()
    setSaving(true)
    setBanner(null)

    // CAS precondition: the real source_revision, never 'latest'.
    const generation = runtimeTomlSourceGeneration.peek()
    let revision = sourceRevision?.generation === generation ? sourceRevision.revision : null
    if (revision === null) {
      const raw = await apiGet<{ readonly source_revision?: string }>(RAW_CONFIG_PATH)
      if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
      revision = raw.ok ? revisionOf(raw.value) : null
    }
    if (revision === null || generation !== runtimeTomlSourceGeneration.peek()) {
      setSaving(false)
      setBanner('runtime.toml의 source_revision을 확인할 수 없어 자격 증명을 저장할 수 없습니다. 새로고침 후 다시 시도하세요.')
      return
    }

    const res = await saveRuntimeSetupCredential(providerId, keyForm.secret.trim(), revision)
    if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
    setSaving(false)
    if (!res.ok) {
      setBanner(res.outcomeUncertain
        ? '자격 증명이 저장됐는지 확인하지 못했어요. 다시 저장하기 전에 현재 설정을 확인하세요.'
        : `키 저장 실패: ${res.error.message}`)
      if (res.outcomeUncertain) {
        void loadSetupInventory('manual')
        reloadSourceRevision()
      }
      return
    }
    pushShellToast(`${providerId} 자격 증명이 저장되었습니다.`, 'success')
    setKeyForm(null)
    void loadSetupInventory('manual')
    reloadSourceRevision()
  }

  const integrations: readonly SetupIntegration[] =
    inventoryObs.kind === 'value' && Array.isArray(inventoryObs.data.integrations) ? inventoryObs.data.integrations : []
  const accountEmails = new Map<string, SetupAccountEmail>(
    inventoryObs.kind === 'value' && Array.isArray(inventoryObs.data.account_emails)
      ? inventoryObs.data.account_emails.map((row) => [row.integration_id, row] as const)
      : [],
  )
  const enabledCount = integrations.filter((i) => i.enabled !== false).length
  const anyBusy = saving || login.busy !== null
  const inputStyle = { padding: 'var(--sp-1) var(--sp-2)', background: 'var(--input-bg)', border: '1px solid var(--input-border)', borderRadius: 'var(--radius-sm)' }

  return html`
    <section className="wka-card" data-testid="host-provider-inventory-section" aria-label="호스트 제공자" style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)' }}>
      <div className="wka-h">
        <h3>호스트 제공자 (${integrations.length}개 · 활성 ${enabledCount})</h3>
        <button
          type="button"
          className="btn-primary"
          onClick=${() => setKeyForm({ providerId: integrations[0]?.id ?? 'openai', secret: '' })}
        >
          + API 키 등록
        </button>
      </div>
      <p style=${{ margin: 0, fontSize: 'var(--fs-12)', color: 'var(--fg-2)' }}>
        이 서버의 모든 Keeper lane 이 쓰는 키와 CLI 로그인이에요. 내 구독은 Account → 제공자 계정에서 이어요.
      </p>

      ${banner !== null && html`<div role="alert" className="ap-error">${banner}</div>`}

      ${keyForm !== null && html`
        <form className="wka-card" data-testid="host-key-form" onSubmit=${saveKey} style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-3)', borderColor: 'var(--line-2)' }}>
          <div className="wka-h">
            <h3>제공자 API 키 등록 / 갱신 (호스트)</h3>
            <button type="button" className="btn-ghost" onClick=${() => setKeyForm(null)}>닫기</button>
          </div>
          <div style=${{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(200px, 1fr))', gap: 'var(--sp-2)' }}>
            <label style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)', fontSize: 'var(--fs-12)' }}>
              <span>제공자</span>
              <input
                type="text"
                value=${keyForm.providerId}
                onInput=${(e: SyntheticEvent) => {
                  const val = (e.target as HTMLInputElement).value
                  setKeyForm((prev) => (prev ? { ...prev, providerId: val } : prev))
                }}
                style=${inputStyle}
                required
              />
            </label>
            <label style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)', fontSize: 'var(--fs-12)' }}>
              <span>API 키 / 시크릿</span>
              <input
                type="password"
                autoComplete="off"
                placeholder="sk-..."
                value=${keyForm.secret}
                onInput=${(e: SyntheticEvent) => {
                  const val = (e.target as HTMLInputElement).value
                  setKeyForm((prev) => (prev ? { ...prev, secret: val } : prev))
                }}
                style=${inputStyle}
                required
              />
            </label>
          </div>
          <div style=${{ display: 'flex', gap: 'var(--sp-2)' }}>
            <button type="submit" className="btn-primary" disabled=${saving}>
              ${saving ? '저장 중…' : '저장'}
            </button>
            <button
              type="button"
              className="btn-ghost"
              onClick=${() => void login.start(keyForm.providerId)}
              disabled=${anyBusy}
            >
              CLI OAuth 로그인 시작
            </button>
          </div>
        </form>
      `}

      ${login.receipt !== null && html`
        <${LoginPanel} login=${login} receipt=${login.receipt} onFailure=${setBanner} onVerify=${null} />
      `}

      ${inventoryObs.kind === 'failed' && html`
        <div className="ap-error" role="alert">제공자 자격 증명 조회 실패: ${inventoryObs.error.message}</div>
      `}
      ${integrations.length === 0
        ? (inventoryObs.kind === 'failed'
          ? null
          : html`<div className="dtable-absent">${inventoryObs.kind === 'loading' ? '불러오는 중…' : '등록된 제공자 인벤토리가 없습니다.'}</div>`)
        : html`
            <div style=${{ display: 'grid', gridTemplateColumns: 'repeat(auto-fill, minmax(290px, 1fr))', gap: 'var(--sp-2)' }}>
              ${integrations.map((integ) => html`
                <div key=${integ.id} style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)', padding: 'var(--sp-2)', border: '1px solid var(--line-1)', borderRadius: 'var(--radius-sm)', background: 'var(--bg-2)' }}>
                  <div style=${{ display: 'flex', justifyContent: 'space-between', gap: 'var(--sp-2)' }}>
                    <div>
                      <div style=${{ fontWeight: 600, fontSize: 'var(--fs-13)' }}>${integ.display_name}</div>
                      <div className="mono" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)' }}>
                        ${integ.id} · ${integ.credential_kind ?? integ.protocol ?? '없음'}
                      </div>
                      ${accountLine(accountEmails.get(integ.id)) !== null && html`
                        <div data-testid="provider-account-line" className="mono" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-2)' }}>
                          ${accountLine(accountEmails.get(integ.id))}
                        </div>
                      `}
                    </div>
                    <span className="mono" style=${{ fontSize: 'var(--fs-11)', color: integ.enabled === false ? 'var(--fg-3)' : 'var(--ok-fg)' }}>
                      ${integ.enabled === false ? '비활성' : '활성'}
                    </span>
                  </div>
                  <div style=${{ display: 'flex', gap: 'var(--sp-1)', flexWrap: 'wrap' }}>
                    <button type="button" className="btn-ghost" onClick=${() => setKeyForm({ providerId: integ.id, secret: '' })}>
                      API 키
                    </button>
                    <button type="button" className="btn-ghost" data-testid=${`host-cli-oauth-${integ.id}`} onClick=${() => void login.start(integ.id)}>
                      CLI OAuth
                    </button>
                    <button type="button" className="btn-ghost" onClick=${() => onNavigate(`${ROUTE.settings}?key=providers.${encodeURIComponent(integ.id)}`)}>
                      Open Config Key
                    </button>
                  </div>
                </div>
              `)}
            </div>
          `}
    </section>
  `
}
