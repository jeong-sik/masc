/**
 * Settings → Providers & Models: the host's provider keys and CLI logins,
 * which every Keeper lane on this server may use. Admin only: any other
 * session sees nothing here.
 *
 * - Reads `Query.setupInventory` (shared with Quotas and Keepers through
 *   one cache key), again when the observer stream names the inventory or
 *   config, and after a reconnect or resync.
 * - Rotating an existing HTTP provider key posts to POST /api/v1/setup/credential
 *   with the runtime.toml source_revision read from `Query.runtimeConfigRaw`.
 * - Connecting a new catalog HTTP provider loads /api/v1/setup/host-providers/models/<id>
 *   and posts to POST /api/v1/setup/host-providers/add; adding models to a declared
 *   HTTP provider posts to POST /api/v1/setup/host-providers/models.
 * - A CLI login streams /api/v1/setup/host-accounts/login*. A login through
 *   the Codex or Claude Code client row makes a new account; once it signs
 *   in, the operator picks its models and /api/v1/setup/host-accounts/add
 *   declares it in runtime.toml.
 *
 * A member's own subscriptions and BYOK keys are in Account → 제공자 계정.
 */

import { html } from '../../lib/html'
import { useEffect, useLayoutEffect, useRef, useState, type ReactElement, type SyntheticEvent } from 'react'
import { graphql } from 'relay-runtime'
import type { HostProvidersPanelRuntimeConfigRawQuery } from '../../__generated__/HostProvidersPanelRuntimeConfigRawQuery.graphql'
import {
  authSession,
  canAccessAdmin,
  currentSessionEpoch,
  isEpochCurrent,
  sessionEpoch,
} from '../../core'
import { fetchRelayQuery } from '../../core/relay-environment'
import { saveRuntimeSetupCredential } from '../../api/dashboard-runtime'
import {
  addHostHttpProvider,
  addHostHttpProviderModels,
  loadHostProviderModels,
} from '../../api/host-account-add'
import { runtimeTomlSourceGeneration } from '../../lib/runtime-toml-source-generation'
import { ROUTE } from '../../routes/paths'
import { pushShellToast } from '../../shell/shell-state'
import { loadSetupInventory, readSetupInventory } from '../runtime/setup-inventory-read'
import type { SetupAccountEmail, SetupIntegration } from '../runtime/types'
import { LoginPanel } from '../provider-credentials/login-panel'
import { useProviderLogin } from '../provider-credentials/login-flow'
import { useStreamRefresh } from '../provider-credentials/stream-refresh'
import { HostKeyForm, type HostKeyFormMode, type HostKeyFormValue } from './host-key-form'
import { HostAccountModels, toggled } from './host-account-models'
import {
  addsAccount,
  addsHttpKeyProvider,
  canAddHttpCatalogModels,
  sortNewHttpProviders,
  useAccountAddition,
} from './host-account-addition'
import { UnusedAccountHomes } from './unused-account-homes'
import { HostProviderRows } from './host-provider-rows'

const hostProvidersPanelRuntimeConfigRawQuery = graphql`
  query HostProvidersPanelRuntimeConfigRawQuery {
    runtimeConfigRaw {
      sourceRevision
    }
  }
`
const WATCHED_TOPICS: ReadonlySet<string> = new Set(['setup_inventory', 'config', 'dataset_invalidation'])

function integrationsOf(observed: ReturnType<typeof readSetupInventory>): readonly SetupIntegration[] {
  return observed.kind === 'value' && Array.isArray(observed.data.integrations) ? observed.data.integrations : []
}

interface SourceRevision {
  readonly revision: string
  readonly generation: number
}

function revisionOf(value: { readonly sourceRevision?: string | null } | null | undefined): string | null {
  const revision = typeof value?.sourceRevision === 'string' ? value.sourceRevision.trim() : ''
  return revision.length > 0 ? revision : null
}

function emptyKeyForm(providerId: string, mode: HostKeyFormMode): HostKeyFormValue {
  return {
    providerId,
    mode,
    secret: '',
    models: { kind: 'reading' },
    declaredModels: new Set(),
    chosen: new Set(),
  }
}

export interface HostProvidersPanelProps {
  readonly onNavigate: (path: string) => void
  /** A saved key or added provider changed runtime.toml: the surface around reads it again. */
  readonly onSaved: () => void
}

export function HostProvidersPanel({ onNavigate, onSaved }: HostProvidersPanelProps): ReactElement | null {
  const session = authSession.value
  const epoch = sessionEpoch.value
  const inventoryObs = readSetupInventory()
  const sourceGeneration = runtimeTomlSourceGeneration.value
  const [keyForm, setKeyForm] = useState<HostKeyFormValue | null>(null)
  const [sourceRevision, setSourceRevision] = useState<SourceRevision | null>(null)
  const [saving, setSaving] = useState(false)
  const [banner, setBanner] = useState<string | null>(null)
  const mountedRef = useRef(true)
  const rawConfigAbortRef = useRef<AbortController | null>(null)
  const providerModelsAbortRef = useRef<AbortController | null>(null)

  const register = useRef<HTMLButtonElement>(null)
  const keyTrigger = useRef<HTMLButtonElement | null>(null)
  const submittedForm = useRef<HTMLFormElement | null>(null)
  const failure = useRef<HTMLDivElement>(null)

  const abortProviderModels = () => {
    providerModelsAbortRef.current?.abort()
    providerModelsAbortRef.current = null
  }

  const fetchProviderModels = (providerId: string, mode: 'connect_new' | 'add_models') => {
    abortProviderModels()
    const ctrl = new AbortController()
    providerModelsAbortRef.current = ctrl
    const readEpoch = currentSessionEpoch()
    void loadHostProviderModels(providerId, ctrl.signal).then((res) => {
      if (!mountedRef.current || !isEpochCurrent(readEpoch) || ctrl.signal.aborted) return
      setKeyForm((prev) => {
        if (!prev || prev.providerId !== providerId || prev.mode !== mode) return prev
        if (!res.ok) {
          return {
            ...prev,
            models: { kind: 'failed', message: res.error.message },
            declaredModels: new Set(),
            chosen: new Set(),
          }
        }
        return {
          ...prev,
          models: { kind: 'read', models: res.value.models },
          declaredModels: new Set(res.value.declaredModels),
          chosen: new Set(),
        }
      })
    })
  }

  const openKeyForm = (button: HTMLButtonElement, providerId: string, mode: HostKeyFormMode) => {
    if (saving) return
    keyTrigger.current = button
    setBanner(null)
    setKeyForm(emptyKeyForm(providerId, mode))
    if (mode === 'connect_new' || mode === 'add_models') fetchProviderModels(providerId, mode)
    else abortProviderModels()
  }

  // The opener sits inside a provider line. A refresh or a cleared search may
  // remove that line, and the user may have closed it; focus() on a button
  // in a closed <details> does nothing, so the register button takes it.
  const focusTrigger = () => {
    const opener = keyTrigger.current
    const reachable = opener?.isConnected === true && opener.closest('details:not([open])') === null
    const target = reachable ? opener : register.current
    target?.focus()
    keyTrigger.current = null
  }
  const closeKeyForm = () => {
    if (saving) return
    abortProviderModels()
    setKeyForm(null)
    focusTrigger()
  }

  // Wait for the original button to be enabled again. An inventory refresh
  // may have removed it, or the user may already be in another control.
  useLayoutEffect(() => {
    const form = submittedForm.current
    if (!form || saving) return
    submittedForm.current = null
    const doc = form.ownerDocument
    if (doc.activeElement !== form && doc.activeElement !== doc.body) return
    if (!keyForm) focusTrigger()
    else failure.current?.focus()
  }, [saving, keyForm, banner])

  const reloadSourceRevision = () => {
    rawConfigAbortRef.current?.abort()
    const ctrl = new AbortController()
    rawConfigAbortRef.current = ctrl
    const readEpoch = currentSessionEpoch()
    const generation = runtimeTomlSourceGeneration.peek()
    void fetchRelayQuery<HostProvidersPanelRuntimeConfigRawQuery>(
      hostProvidersPanelRuntimeConfigRawQuery,
      {},
      { signal: ctrl.signal },
    ).then((res) => {
      if (!mountedRef.current || !isEpochCurrent(readEpoch) || ctrl.signal.aborted
        || generation !== runtimeTomlSourceGeneration.peek()) return
      const revision = res.ok ? revisionOf(res.value.runtimeConfigRaw) : null
      if (revision !== null) setSourceRevision({ revision, generation })
    })
  }

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      rawConfigAbortRef.current?.abort()
      abortProviderModels()
    }
  }, [])

  useEffect(() => {
    submittedForm.current = null
    keyTrigger.current = null
    abortProviderModels()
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

  const [unusedRevision, setUnusedRevision] = useState(0)
  const rereadUnused = () => setUnusedRevision((n) => n + 1)

  useStreamRefresh(WATCHED_TOPICS, () => {
    if (!canAccessAdmin(authSession.peek())) return
    void loadSetupInventory('sse')
    reloadSourceRevision()
    rereadUnused()
  })

  const configChanged = () => {
    void loadSetupInventory('manual')
    reloadSourceRevision()
    onSaved()
  }

  const addition = useAccountAddition({
    onFailure: setBanner,
    onClearFailure: () => setBanner(null),
    onChanged: () => {
      configChanged()
      rereadUnused()
    },
  })

  const login = useProviderLogin({
    scope: 'host',
    allowed: canAccessAdmin,
    onFailure: setBanner,
    onClearFailure: () => setBanner(null),
    onComplete: (integrationId, _accountRef, loginId) => {
      void loadSetupInventory('manual')
      rereadUnused()
      const row = integrationsOf(inventoryObs).find((integ) => integ.id === integrationId)
      if (row !== undefined && addsAccount(row) && loginId !== '') void addition.offer(row, loginId)
    },
  })

  const selectProvider = (providerId: string) => {
    if (saving || !keyForm || providerId === keyForm.providerId) return
    const currentIntegrations = integrationsOf(inventoryObs)
    const row = currentIntegrations.find((integ) => integ.id === providerId)
    const nextMode: HostKeyFormMode = !row?.api_key_writable
      ? 'connect_new'
      : keyForm.mode === 'add_models' && canAddHttpCatalogModels(row)
        ? 'add_models'
        : 'rotate_key'
    setBanner(null)
    setKeyForm(emptyKeyForm(providerId, nextMode))
    if (nextMode === 'connect_new' || nextMode === 'add_models') fetchProviderModels(providerId, nextMode)
    else abortProviderModels()
  }

  const switchMode = (nextMode: 'rotate_key' | 'add_models') => {
    if (saving || !keyForm) return
    setBanner(null)
    setKeyForm((prev) => {
      if (!prev) return prev
      return {
        ...prev,
        mode: nextMode,
        models: { kind: 'reading' },
        declaredModels: new Set(),
        chosen: new Set(),
      }
    })
    if (nextMode === 'add_models') fetchProviderModels(keyForm.providerId, 'add_models')
    else abortProviderModels()
  }

  const saveKey = async (ev: SyntheticEvent<HTMLFormElement>) => {
    ev.preventDefault()
    if (saving || !keyForm || !keyForm.providerId.trim()) return
    if (!canAccessAdmin(authSession.peek())) return

    const providerId = keyForm.providerId.trim()
    const secret = keyForm.secret.trim()
    if (keyForm.mode !== 'add_models' && secret === '') return
    if (keyForm.mode !== 'rotate_key' && (keyForm.models.kind !== 'read' || keyForm.chosen.size === 0)) return

    const startEpoch = currentSessionEpoch()
    const form = ev.currentTarget
    if (form.contains(form.ownerDocument.activeElement)) {
      submittedForm.current = form
      form.focus()
    }
    setSaving(true)
    setBanner(null)

    if (keyForm.mode === 'connect_new' || keyForm.mode === 'add_models') {
      const models = keyForm.models.kind === 'read'
        ? keyForm.models.models
          .map((model) => model.id)
          .filter((id) => keyForm.chosen.has(id) && !keyForm.declaredModels.has(id))
        : []
      const res = keyForm.mode === 'connect_new'
        ? await addHostHttpProvider(providerId, secret, models)
        : await addHostHttpProviderModels(providerId, models)
      if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
      setSaving(false)
      if (!res.ok) {
        setBanner(res.outcomeUncertain
          ? '설정이 반영됐는지 확인하지 못했습니다. 다시 시도하기 전에 현재 목록을 확인하세요.'
          : keyForm.mode === 'connect_new'
            ? `키 연결 실패: ${res.error.message}`
            : `모델 추가 실패: ${res.error.message}`)
        if (res.outcomeUncertain) configChanged()
        return
      }
      pushShellToast(
        keyForm.mode === 'connect_new'
          ? `${res.value.providerId} 제공자를 연결했습니다. 모델 ${res.value.runtimeIds.length}개`
          : `${res.value.providerId} 모델 ${res.value.runtimeIds.length}개를 추가했습니다.`,
        'success',
      )
      abortProviderModels()
      setKeyForm(null)
      configChanged()
      return
    }

    // CAS precondition for existing key rotation: the real source_revision, never 'latest'.
    const generation = runtimeTomlSourceGeneration.peek()
    let revision = sourceRevision?.generation === generation ? sourceRevision.revision : null
    if (revision === null) {
      const raw = await fetchRelayQuery<HostProvidersPanelRuntimeConfigRawQuery>(
        hostProvidersPanelRuntimeConfigRawQuery,
        {},
      )
      if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
      revision = raw.ok ? revisionOf(raw.value.runtimeConfigRaw) : null
    }
    if (revision === null || generation !== runtimeTomlSourceGeneration.peek()) {
      setSaving(false)
      setBanner('runtime.toml의 source_revision을 확인할 수 없어 자격 증명을 저장할 수 없습니다. 새로고침 후 다시 시도하세요.')
      return
    }

    const res = await saveRuntimeSetupCredential(providerId, secret, revision)
    if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
    setSaving(false)
    if (!res.ok) {
      setBanner(res.outcomeUncertain
        ? '자격 증명이 저장됐는지 확인하지 못했습니다. 다시 저장하기 전에 현재 설정을 확인하세요.'
        : `키 저장 실패: ${res.error.message}`)
      reloadSourceRevision()
      if (res.outcomeUncertain) {
        void loadSetupInventory('manual')
        onSaved()
      }
      return
    }
    pushShellToast(`${providerId} 자격 증명이 저장되었습니다.`, 'success')
    abortProviderModels()
    setKeyForm(null)
    void loadSetupInventory('manual')
    reloadSourceRevision()
    onSaved()
  }

  if (!canAccessAdmin(session)) return null

  const integrations = integrationsOf(inventoryObs)
  const addRows = integrations.filter(addsAccount)
  const writableRows = integrations.filter((row) => row.api_key_writable)
  const newHttpRows = sortNewHttpProviders(integrations.filter(addsHttpKeyProvider))
  const firstWritable = writableRows[0]
  const firstNewHttp = newHttpRows[0]
  const canOpenKeyForm = firstWritable !== undefined || firstNewHttp !== undefined
  const selectedRow = keyForm === null ? undefined : integrations.find((row) => row.id === keyForm.providerId)
  const canAddModelsToSelected = selectedRow !== undefined && canAddHttpCatalogModels(selectedRow)
  const accountEmails = new Map<string, SetupAccountEmail>(
    inventoryObs.kind === 'value' && Array.isArray(inventoryObs.data.account_emails)
      ? inventoryObs.data.account_emails.map((row) => [row.integration_id, row] as const)
      : [],
  )
  const anyBusy = saving || login.busy !== null
  const addingAccount = addition.value !== null
  const startLogin = (integrationId: string) => {
    if (addingAccount) return
    void login.start(integrationId)
  }

  return html`
    <section className="wka-card" data-testid="host-provider-inventory-section" aria-label="호스트 제공자" style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)' }}>
      <div className="wka-h">
        <div style=${{ display: 'flex', alignItems: 'center', gap: 'var(--sp-2)', flexWrap: 'wrap' }}>
          <h3>호스트 제공자</h3>
          <span className="ap-badge" data-testid="host-provider-scope-badge">서버 공용 런타임 · runtime.toml</span>
        </div>
        <div style=${{ display: 'flex', gap: 'var(--sp-1)', flexWrap: 'wrap' }}>
          ${addRows.map((row) => html`
            <button type="button" className="btn-ghost" key=${row.id} data-testid=${`host-account-new-${row.id}`}
              disabled=${anyBusy || addingAccount} onClick=${() => startLogin(row.id)}>
              + ${row.display_name} 계정
            </button>
          `)}
          <button
            type="button"
            className="btn-primary"
            ref=${register}
            disabled=${saving || !canOpenKeyForm}
            onClick=${(e: SyntheticEvent<HTMLButtonElement>) => {
              if (firstWritable !== undefined) openKeyForm(e.currentTarget, firstWritable.id, 'rotate_key')
              else if (firstNewHttp !== undefined) openKeyForm(e.currentTarget, firstNewHttp.id, 'connect_new')
            }}
          >
            + API 키 등록
          </button>
        </div>
      </div>
      <p style=${{ margin: 0, fontSize: 'var(--fs-12)', color: 'var(--fg-2)' }}>
        이 서버의 모든 공용 Keeper lane 과 판단 레인이 쓰는 키와 CLI 로그인입니다. 내 개인 구독·BYOK 는 Account → 제공자 계정에서 따로 연결합니다.
      </p>
      <nav className="set-provider-links" aria-label="런타임 관련 화면">
        <button type="button" className="btn-ghost" onClick=${() => onNavigate(ROUTE.runtimeLanes)}>모델 레인 배정 →</button>
        <button type="button" className="btn-ghost" onClick=${() => onNavigate(ROUTE.runtimeQuotas)}>한도 · 잔액 (Quotas) →</button>
        <button type="button" className="btn-ghost" onClick=${() => onNavigate(ROUTE.runtimeEfficiency)}>비용 (Efficiency) →</button>
        <button type="button" className="btn-ghost" onClick=${() => onNavigate(ROUTE.accountProviders)}>내 개인 Keeper 계정 (BYOK) →</button>
      </nav>

      ${banner !== null && html`<div role="alert" ref=${failure} tabIndex=${-1} className="ap-error">${banner}</div>`}

      ${keyForm !== null && html`
        <${HostKeyForm}
          value=${keyForm}
          writableRows=${writableRows}
          newHttpRows=${newHttpRows}
          canAddModelsToSelected=${canAddModelsToSelected}
          saving=${saving}
          onProvider=${selectProvider}
          onMode=${switchMode}
          onSecret=${(secret: string) => setKeyForm((prev) => (prev ? { ...prev, secret } : prev))}
          onToggleModel=${(modelId: string) => setKeyForm((prev) => (prev && !prev.declaredModels.has(modelId)
            ? { ...prev, chosen: toggled(prev.chosen, modelId) }
            : prev))}
          onSelectAllModels=${() => setKeyForm((prev) => {
            if (!prev || prev.models.kind !== 'read') return prev
            return {
              ...prev,
              chosen: new Set(prev.models.models
                .map((model) => model.id)
                .filter((id) => !prev.declaredModels.has(id))),
            }
          })}
          onClearModels=${() => setKeyForm((prev) => (prev ? { ...prev, chosen: new Set() } : prev))}
          onRetryModels=${() => {
            if (!keyForm || (keyForm.mode !== 'connect_new' && keyForm.mode !== 'add_models')) return
            setKeyForm((prev) => (prev ? { ...prev, models: { kind: 'reading' } } : prev))
            fetchProviderModels(keyForm.providerId, keyForm.mode)
          }}
          onClose=${closeKeyForm}
          onSubmit=${saveKey}
        />
      `}

      ${login.receipt !== null && html`
        <${LoginPanel} login=${login} receipt=${login.receipt} onFailure=${setBanner} onVerify=${null} />
      `}

      ${addition.value !== null && html`
        <${HostAccountModels} value=${addition.value} onToggle=${addition.toggle} onAdd=${() => void addition.add()} onRetry=${() => void addition.retry()} onClose=${addition.close} />
      `}

      ${inventoryObs.kind === 'failed' && html`
        <div className="ap-error" role="alert">제공자 자격 증명 조회 실패: ${inventoryObs.error.message}</div>
      `}
      ${integrations.length === 0
        ? (inventoryObs.kind === 'failed'
          ? null
          : html`<div className="dtable-absent">${inventoryObs.kind === 'loading' ? '불러오는 중…' : '등록된 제공자 인벤토리가 없습니다.'}</div>`)
        : html`
            <${HostProviderRows}
              integrations=${integrations}
              accountEmails=${accountEmails}
              saving=${saving}
              addingAccount=${addingAccount}
              onKey=${openKeyForm}
              onLogin=${startLogin}
              onNavigate=${onNavigate}
            />
          `}
    </section>
    <${UnusedAccountHomes}
      revision=${unusedRevision}
      pendingLoginId=${addition.value?.loginId ?? null}
      onChanged=${configChanged}
    />
  `
}
