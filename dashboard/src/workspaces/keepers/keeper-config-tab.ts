/**
 * Entity Tab 5: `Config` (`/keepers/:name/config`)
 *
 * - Schema-driven Keeper editor (`/api/v1/config/schema?target=keeper::k`, V2Envelope)
 * - `POST /api/v1/config/patch` `dry_run: true` unified diff preview + CAS `expected_sha256` apply
 *   + plain reload notice after a patch (`reloadScopeNotice`) + `409 conflict_cas` handling
 *   A field shows where its value came from only when the person acts on it,
 *   and says so when a change to it waits for a server restart.
 * - Secrets (`POST /api/v1/keepers/:k/secrets`) & OAuth Identity Providers (`/api/v1/keepers/oauth/attached-tools`)
 * - The Keeper's active schedules (`KeeperSchedulesCard`), which live in the schedule ledger, not the TOML
 */

import { html } from '../../lib/html'
import { useCallback, useEffect, useMemo, useRef, useState, type SyntheticEvent } from 'react'
import { copyToClipboard } from '../../components/common/copyable-code'
import { IdentityMark } from '../../components/common/identity-mark'
import { MarkdownContent } from '../../components/common/markdown-renderer'
import { UnifiedDiffView } from '../../components/common/unified-diff'
import { RefreshButton } from '../../components/primitives/refresh-button'
import { authSession, canAccessMemberWorkspace, currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import {
  disconnectKeeperOAuth,
  refreshKeeperIdentityTools,
  setKeeperIdentitySwitch,
  saveKeeperOAuthClient,
  startKeeperGithubDeviceFlow,
  startKeeperOAuthPopupFlow,
  type ActiveKeeperOAuthFlow,
  type KeeperOAuthFlowHandle,
} from '../../core/keeper-oauth-flow'
import {
  fetchConfigSchemaApi,
  patchOpForField,
  postConfigPatchApi,
  serializeConfigValue,
  type ConfigFieldSpec,
  type ConfigPatchChange,
  type ConfigPatchResult,
  type ConfigProvenance,
  type ConfigReloadScope,
  type ConfigSchemaData,
} from '../../api/config-schema'
import { currentRoute } from '../../routes/router'
import { reloadScopeNotice } from '../settings/types'
import { pushShellToast } from '../../shell/shell-state'
import { canAdminOperatorKeeper, isOperatorKeeper, isPersonKeeper, keeperOwnershipKey } from './keeper-access'
import { KeeperRuntimePicker } from './keeper-runtime-picker'
import { KeeperSchedulesCard } from './keeper-schedules-card'
import {
  fetchKeeperOAuthAttachedToolsApi,
  mutateKeeperSecretApi,
} from './keepers-api'
import type {
  KeeperAttachedProvider,
  KeeperOwnership,
} from './types'

export interface KeeperConfigTabProps {
  readonly keeperName: string
  readonly ownership?: KeeperOwnership
  readonly onMutated: () => void
}

function resolveSectionCategoryId(
  categories: readonly { readonly id: string; readonly title: string }[],
  sectionQuery: string | undefined,
): string | null {
  const raw = sectionQuery?.trim().toLowerCase()
  if (!raw) return null
  const exact = categories.find((c) => c.id.toLowerCase() === raw)
  if (exact) return exact.id
  if (raw === 'sandbox' || raw === 'ssh' || raw === 'docker') {
    const match = categories.find((c) => {
      const hay = `${c.id} ${c.title}`.toLowerCase()
      return hay.includes('sandbox') || hay.includes('ssh') || hay.includes('docker')
    })
    if (match) return match.id
  }
  const partial = categories.find((c) =>
    c.id.toLowerCase().includes(raw) || c.title.toLowerCase().includes(raw),
  )
  return partial?.id ?? null
}

function derivedCapabilityBadge(fullKey: string, currentValue: unknown): { readonly label: string; readonly gen?: boolean } | null {
  if (currentValue !== true) return null
  const normalized = fullKey.trim().toLowerCase()
  if (normalized.endsWith('supports_image_input') || normalized.endsWith('vision_input')) {
    return { label: 'Vision' }
  }
  if (normalized.endsWith('supports_image_output') || normalized.endsWith('image_output')) {
    return { label: 'Image Gen', gen: true }
  }
  return null
}

const TEXT_FIELD_ROWS = 8

// A source is worth a line only when the person acts on it: a value set for
// this Keeper alone, or one an environment variable decides. The rest hold
// what every Keeper gets, and the field already shows that value.
function fieldSourceNote(source: ConfigProvenance): string | null {
  switch (source) {
    case 'unknown': return '이 값이 어디서 왔는지 알 수 없어요'
    case 'keeper': return '기본값 대신 이 Keeper 에 따로 정한 값이에요'
    case 'env_override': return '환경 변수가 이 값을 덮어쓰고 있어요'
    case 'default':
    case 'global':
    case 'project':
      return null
  }
}

// Whether a change takes effect by itself is part of deciding to make it, so a
// field that waits for a restart says so before preview. The other scopes
// apply on their own and stay silent.
function fieldReloadNotice(scope: ConfigReloadScope): ReturnType<typeof reloadScopeNotice> | null {
  switch (scope) {
    case 'restart_required': return reloadScopeNotice(scope)
    case 'hot_reload':
    case 'next_turn':
      return null
  }
}

// The field kind alone picks the editor. A `text` field opens in a
// `<textarea>`: an `<input type="text">` drops line breaks from its value, so
// a multi-line instruction saved from it lost every break (#55490).
function renderFieldEditor(field: ConfigFieldSpec, currentText: string, setDraft: (value: string) => void) {
  const kind = field.kind
  switch (kind.type) {
    case 'boolean':
      return html`
        <select
          className="kp-input"
          aria-label=${field.full_key}
          value=${currentText || 'false'}
          onChange=${(e: SyntheticEvent) => setDraft((e.currentTarget as HTMLSelectElement).value)}
        >
          <option value="true">true</option>
          <option value="false">false</option>
        </select>
      `
    case 'enum':
      return html`
        <select
          className="kp-input"
          aria-label=${field.full_key}
          value=${currentText}
          onChange=${(e: SyntheticEvent) => setDraft((e.currentTarget as HTMLSelectElement).value)}
        >
          ${kind.values.map((v) => html`<option key=${v} value=${v}>${v}</option>`)}
        </select>
      `
    case 'runtime_target':
      return html`
        <${KeeperRuntimePicker}
          fullKey=${field.full_key}
          choices=${kind.values}
          value=${currentText}
          saved=${serializeConfigValue(field.current_value)}
          onPick=${setDraft}
        />
      `
    case 'text':
      return html`
        <textarea
          className="kp-textarea"
          rows=${TEXT_FIELD_ROWS}
          aria-label=${field.full_key}
          value=${currentText}
          onInput=${(e: SyntheticEvent) => setDraft((e.currentTarget as HTMLTextAreaElement).value)}
        />
      `
    case 'integer':
    case 'float':
    case 'string':
    case 'string_list':
    case 'structured':
    case 'secret':
      return html`
        <input
          type=${field.secret ? 'password' : 'text'}
          className="kp-input"
          aria-label=${field.full_key}
          value=${currentText}
          onInput=${(e: SyntheticEvent) => setDraft((e.currentTarget as HTMLInputElement).value)}
        />
      `
    default: {
      const unhandled: never = kind
      return unhandled
    }
  }
}

export function KeeperConfigTab(props: KeeperConfigTabProps) {
  if (isPersonKeeper(props.ownership)) {
    return html`
      <div className="kp-scroll-pane" data-keeper-tab="config">
        <section className="kp-card" data-testid="keeper-config-person-notice" role="status">
          <div className="kp-card-head">
            <h3>Config · ${props.keeperName}</h3>
          </div>
          <p className="kp-roster-sub kp-wrap-text">
            개인 Keeper의 런타임 설정은 소유자가 <strong>My Personal Keepers</strong> 범위에서 관리합니다.
          </p>
        </section>
      </div>
    `
  }
  if (!isOperatorKeeper(props.ownership)) {
    return html`
      <div className="kp-scroll-pane" data-keeper-tab="config">
        <section className="kp-card" data-testid="keeper-config-ownership-unknown" role="status">
          <div className="kp-card-head">
            <h3>Config · ${props.keeperName}</h3>
          </div>
          <p className="kp-roster-sub kp-wrap-text">
            Keeper 소유권을 확인할 수 없어 설정·시크릿·OAuth 조회 및 변경이 차단되었습니다.
          </p>
        </section>
      </div>
    `
  }
  return html`<${OperatorKeeperConfigTab} ...${props} />`
}

// A patch reply and the exact changes the request sent.
interface PatchOutcome {
  readonly result: ConfigPatchResult
  readonly sent: readonly ConfigPatchChange[]
}

function OperatorKeeperConfigTab(props: KeeperConfigTabProps) {
  const { keeperName, ownership } = props
  const ownershipKey = keeperOwnershipKey(ownership)
  const session = authSession.value
  const adminLocked = !canAdminOperatorKeeper(ownership, session)
  const [schema, setSchema] = useState<ConfigSchemaData | null>(null)
  const [activeCategoryId, setActiveCategoryId] = useState<string>('')
  const [drafts, setDrafts] = useState<Record<string, string>>({})
  const [patchOutcome, setPatchOutcome] = useState<PatchOutcome | null>(null)
  const [configError, setConfigError] = useState<string | null>(null)
  const [casConflict, setCasConflict] = useState(false)
  const [busy, setBusy] = useState(false)

  // Secrets & OAuth Identity state
  const [secretScope, setSecretScope] = useState<'keeper' | 'shared'>('keeper')
  const [secretName, setSecretName] = useState('')
  const [secretValue, setSecretValue] = useState('')
  const [secretError, setSecretError] = useState<string | null>(null)
  const [providers, setProviders] = useState<readonly KeeperAttachedProvider[]>([])
  const [oauthCallbackUrl, setOauthCallbackUrl] = useState<string | null>(null)
  const [oauthError, setOauthError] = useState<string | null>(null)
  const [activeOAuthFlow, setActiveOAuthFlow] = useState<ActiveKeeperOAuthFlow | null>(null)
  const [clientDrawer, setClientDrawer] = useState<{
    readonly provider: string
    readonly providerLabel: string
    readonly clientId: string
    readonly clientSecret: string
    readonly scopes: string
    readonly callbackUrl: string | null
    readonly callbackProblem: string | null
  } | null>(null)
  const [clientBusy, setClientBusy] = useState(false)
  const oauthFlowRef = useRef<KeeperOAuthFlowHandle | null>(null)
  const mountedRef = useRef(true)
  const activeKeeperRef = useRef(keeperName)
  const schemaAbortRef = useRef<AbortController | null>(null)
  const providersAbortRef = useRef<AbortController | null>(null)
  const lastAppliedSectionRef = useRef<string | undefined>(undefined)
  activeKeeperRef.current = keeperName

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      oauthFlowRef.current?.cancel()
      schemaAbortRef.current?.abort()
      providersAbortRef.current?.abort()
    }
  }, [])

  const loadSchema = useCallback(async (preservePatchResult = false) => {
    if (adminLocked) return
    schemaAbortRef.current?.abort()
    const ctrl = new AbortController()
    schemaAbortRef.current = ctrl
    const targetKeeper = keeperName
    const startEpoch = currentSessionEpoch()
    setConfigError(null)
    setCasConflict(false)
    const schemaRes = await fetchConfigSchemaApi(`keeper:${targetKeeper}`, ctrl.signal)
    if (!mountedRef.current || activeKeeperRef.current !== targetKeeper || !isEpochCurrent(startEpoch) || ctrl.signal.aborted) {
      return
    }
    if (!schemaRes.ok) {
      if (schemaRes.error.kind !== 'aborted' && schemaRes.error.kind !== 'epoch_stale') {
        setConfigError(schemaRes.error.message)
      }
      return
    }
    setSchema(schemaRes.value)
    setDrafts({})
    if (!preservePatchResult) {
      setPatchOutcome(null)
    }
    const routeSection = currentRoute.peek().query.section
    const requestedCat = resolveSectionCategoryId(schemaRes.value.categories, routeSection)
    const firstCat = schemaRes.value.categories[0]?.id ?? ''
    setActiveCategoryId((cur) => {
      if (cur && schemaRes.value.categories.some((c) => c.id === cur)) {
        return cur
      }
      if (requestedCat) {
        lastAppliedSectionRef.current = routeSection
        return requestedCat
      }
      return firstCat
    })
  }, [keeperName, adminLocked])

  const routeSection = currentRoute.value.query.section
  useEffect(() => {
    if (!routeSection) {
      lastAppliedSectionRef.current = undefined
      return
    }
    if (!schema || routeSection === lastAppliedSectionRef.current) return
    const matched = resolveSectionCategoryId(schema.categories, routeSection)
    lastAppliedSectionRef.current = routeSection
    if (matched) setActiveCategoryId(matched)
  }, [schema, routeSection])

  const loadProviders = useCallback(async () => {
    if (!canAccessMemberWorkspace(authSession.peek()) || !isOperatorKeeper(ownership)) return
    providersAbortRef.current?.abort()
    const ctrl = new AbortController()
    providersAbortRef.current = ctrl
    const targetKeeper = keeperName
    const startEpoch = currentSessionEpoch()
    const provRes = await fetchKeeperOAuthAttachedToolsApi(targetKeeper, ctrl.signal)
    if (!mountedRef.current || activeKeeperRef.current !== targetKeeper || !isEpochCurrent(startEpoch) || ctrl.signal.aborted) {
      return
    }
    if (provRes.ok) {
      setProviders(provRes.value.providers)
      setOauthCallbackUrl(provRes.value.callbackUrl)
      setOauthError(null)
    } else if (provRes.error.kind !== 'aborted' && provRes.error.kind !== 'epoch_stale') {
      setOauthError(`OAuth 연결 조회 실패: ${provRes.error.message}`)
    }
  }, [keeperName, ownershipKey])

  const canReadOAuth = canAccessMemberWorkspace(session) && isOperatorKeeper(ownership)
  const canMutateSecrets = !adminLocked
  const canMutateOAuth = !adminLocked

  useEffect(() => {
    oauthFlowRef.current?.cancel()
    schemaAbortRef.current?.abort()
    providersAbortRef.current?.abort()
    setSchema(null)
    setActiveCategoryId('')
    setDrafts({})
    setPatchOutcome(null)
    setConfigError(null)
    setCasConflict(false)
    setSecretName('')
    setSecretValue('')
    setSecretError(null)
    setProviders([])
    setOauthCallbackUrl(null)
    setOauthError(null)
    setActiveOAuthFlow(null)
    setClientDrawer(null)
    lastAppliedSectionRef.current = undefined
    const tasks: Promise<void>[] = []
    if (!adminLocked) tasks.push(loadSchema())
    if (canReadOAuth) tasks.push(loadProviders())
    if (tasks.length > 0) void Promise.all(tasks)
    return () => {
      schemaAbortRef.current?.abort()
      providersAbortRef.current?.abort()
    }
  }, [loadSchema, loadProviders, adminLocked, canReadOAuth])

  const allFields = useMemo(
    () => (schema ? schema.categories.flatMap((c) => c.fields) : []),
    [schema],
  )

  const activeCategory = useMemo(
    () => schema?.categories.find((c) => c.id === activeCategoryId) ?? schema?.categories[0] ?? null,
    [schema, activeCategoryId],
  )

  const { pendingChanges, invalidFieldKeys } = useMemo(() => {
    const out: ConfigPatchChange[] = []
    const invalid: string[] = []
    for (const field of allFields) {
      if (!field.writable) continue
      const edited = drafts[field.full_key]
      if (edited === undefined) continue
      if (edited === serializeConfigValue(field.current_value)) continue
      const change = patchOpForField(field, edited, false, ',')
      if (change) out.push(change)
      else invalid.push(field.full_key)
    }
    return { pendingChanges: out, invalidFieldKeys: invalid }
  }, [allFields, drafts])

  // A dry-run diff shows only while "설정 적용" would send the same changes
  // it was computed for. An edit or a schema reload makes a new
  // `pendingChanges` array, so the diff goes away even when its reply lands
  // after that change. An applied result records what was written and stays.
  const patchResult =
    patchOutcome && (patchOutcome.result.applied || patchOutcome.sent === pendingChanges)
      ? patchOutcome.result
      : null

  const runPatch = async (dryRun: boolean) => {
    if (adminLocked || !schema) return
    if (invalidFieldKeys.length > 0) {
      setConfigError(`유효하지 않은 숫자/형식 입력이 있습니다: ${invalidFieldKeys.join(', ')}`)
      return
    }
    if (pendingChanges.length === 0) return
    const sent = pendingChanges
    const targetKeeper = keeperName
    const startEpoch = currentSessionEpoch()
    setBusy(true)
    setConfigError(null)
    setCasConflict(false)
    const res = await postConfigPatchApi({
      target: `keeper:${targetKeeper}`,
      expectedSha256: schema.file_sha256,
      dryRun,
      changes: sent,
    })
    if (!mountedRef.current || activeKeeperRef.current !== targetKeeper || !isEpochCurrent(startEpoch)) {
      return
    }
    setBusy(false)
    if (!res.ok) {
      if (res.error.kind === 'conflict_cas' || res.error.status === 409) {
        setCasConflict(true)
      }
      setConfigError(res.error.message)
      return
    }
    setPatchOutcome({ result: res.value, sent })
    if (!dryRun && res.value.applied) {
      await loadSchema(true)
      if (mountedRef.current && activeKeeperRef.current === targetKeeper && isEpochCurrent(startEpoch)) {
        props.onMutated()
      }
    }
  }

  const handleSaveSecret = async () => {
    const cur = authSession.peek()
    if (!canAdminOperatorKeeper(ownership, cur)) return
    const name = secretName.trim()
    if (!name || !secretValue) {
      setSecretError('환경변수 이름과 값을 입력하세요.')
      return
    }
    const targetKeeper = keeperName
    const startEpoch = currentSessionEpoch()
    setSecretError(null)
    const res = await mutateKeeperSecretApi(targetKeeper, {
      action: 'set_env',
      scope: secretScope,
      name,
      value: secretValue,
    })
    if (
      !mountedRef.current
      || activeKeeperRef.current !== targetKeeper
      || !isEpochCurrent(startEpoch)
      || !canAdminOperatorKeeper(ownership, authSession.peek())
    ) return
    if (!res.ok) {
      setSecretError(`저장 실패: ${res.error.message}`)
      return
    }
    setSecretValue('')
    setSecretError(null)
    pushShellToast(`${secretScope}:${name} 시크릿 저장 완료 (값은 재표시되지 않습니다).`, 'success')
  }

  const handleDeleteSecret = async () => {
    const cur = authSession.peek()
    if (!canAdminOperatorKeeper(ownership, cur)) return
    const name = secretName.trim()
    if (!name) return
    const targetKeeper = keeperName
    const startEpoch = currentSessionEpoch()
    const res = await mutateKeeperSecretApi(targetKeeper, {
      action: 'delete_env',
      scope: secretScope,
      name,
    })
    if (
      !mountedRef.current
      || activeKeeperRef.current !== targetKeeper
      || !isEpochCurrent(startEpoch)
      || !canAdminOperatorKeeper(ownership, authSession.peek())
    ) return
    if (!res.ok) {
      setSecretError(`삭제 실패: ${res.error.message}`)
      return
    }
    setSecretError(null)
    pushShellToast(`${secretScope}:${name} 삭제 완료`, 'success')
  }

  const renderDiffLines = (diffText: string) =>
    html`<${UnifiedDiffView} diffText=${diffText} inline=${true} />`

  return html`
    <div className="kp-scroll-pane" data-keeper-tab="config">
      <${KeeperSchedulesCard} key=${keeperName} keeperName=${keeperName} />
      <section className="kp-card" aria-label="Schema-Driven Keeper TOML 설정 편집기">
        <div className="kp-card-head">
          <h3
            title=${schema?.file_sha256 ? `리비전 ${schema.file_sha256.slice(0, 8)} (sha256: ${schema.file_sha256})` : undefined}
            data-revision=${schema?.file_sha256 ? schema.file_sha256.slice(0, 8) : undefined}
          >
            Keeper 설정 (TOML)
          </h3>
          ${!adminLocked && html`
            <div className="kp-pill-row">
              <span className="kp-pill" data-tone=${pendingChanges.length > 0 ? 'brass' : 'default'}>
                변경 ${pendingChanges.length}건
              </span>
              <${RefreshButton} label="스키마 새로고침" onRefresh=${() => loadSchema()} />
            </div>
          `}
        </div>

        ${adminLocked && html`
          <div className="kp-empty" data-testid="keeper-config-admin-locked" role="status">
            Keeper TOML 설정 스키마 조회 및 변경은 관리자 전용입니다.
          </div>
        `}

        ${!adminLocked && casConflict && html`
          <div className="ap-error" role="alert" data-cas-conflict="true">
            CAS 충돌 (409 conflict_cas): 다른 변경이 먼저 적용되었습니다. 스키마를 다시 불러온 뒤 적용하세요.
          </div>
        `}
        ${!adminLocked && invalidFieldKeys.length > 0 && html`
          <div className="ap-error" role="alert">
            유효하지 않은 입력 값: ${invalidFieldKeys.join(', ')}
          </div>
        `}
        ${!adminLocked && configError && !casConflict && html`<div className="ap-error" role="alert">${configError}</div>`}

        ${!adminLocked && schema && html`
          <div className="kp-tabs" role="tablist" aria-label="설정 카테고리">
            ${schema.categories.map((cat) => html`
              <button
                key=${cat.id}
                type="button"
                role="tab"
                className="kp-tab"
                aria-selected=${activeCategory?.id === cat.id ? 'true' : 'false'}
                onClick=${() => setActiveCategoryId(cat.id)}
              >
                ${cat.title} (${cat.field_count})
              </button>
            `)}
          </div>

          ${activeCategory && html`
            <div>
              ${activeCategory.fields.map((field) => {
                const currentText = drafts[field.full_key] ?? serializeConfigValue(field.current_value)
                const capBadge = !field.writable ? derivedCapabilityBadge(field.full_key, field.current_value) : null
                // Both lines help decide a change, so a field this Keeper
                // cannot write shows neither.
                const sourceNote = field.writable ? fieldSourceNote(field.provenance) : null
                const reloadNotice = field.writable ? fieldReloadNotice(field.reload_scope) : null
                return html`
                  <div key=${field.full_key} className="kp-field-row">
                    <div>
                      <div className="kp-roster-name">${field.label ?? field.full_key}</div>
                      ${field.description && html`<${MarkdownContent} class="kp-roster-sub" text=${field.description} />`}
                      ${sourceNote && html`<div className="kp-roster-sub">${sourceNote}</div>`}
                      ${reloadNotice && html`
                        <div><span className="kp-pill" data-tone=${reloadNotice.tone} title=${reloadNotice.detail}>${reloadNotice.label}</span></div>
                      `}
                    </div>
                    ${!field.writable
                      ? capBadge
                        ? html`<span className=${`mono rt-cap-chip${capBadge.gen ? ' rt-cap-chip--gen' : ''}`}>${capBadge.label}</span>`
                        : html`<span className="kp-pill">읽기 전용 (${serializeConfigValue(field.current_value) || '없음'})</span>`
                      : renderFieldEditor(field, currentText, (value) => setDrafts({ ...drafts, [field.full_key]: value }))}
                  </div>
                `
              })}
            </div>
          `}
        `}

        ${!adminLocked && html`
          <div className="kp-lifecycle-bar">
            <button
              type="button"
              className="btn-ghost"
              disabled=${busy || pendingChanges.length === 0}
              onClick=${() => void runPatch(true)}
            >
              변경분 Diff 미리보기
            </button>
            <button
              type="button"
              className="btn-primary"
              disabled=${busy || pendingChanges.length === 0}
              onClick=${() => void runPatch(false)}
            >
              설정 적용
            </button>
          </div>
        `}

        ${!adminLocked && patchResult && html`
          <div>
            <div className="kp-pill-row">
              <span
                className="kp-pill"
                data-tone=${patchResult.applied ? 'ok' : 'info'}
                data-snapshot-id=${patchResult.snapshot_id ?? undefined}
                title=${patchResult.snapshot_id ? `snapshot: ${patchResult.snapshot_id}` : undefined}
              >
                ${patchResult.applied ? '적용 완료' : 'Dry-Run 미리보기'}
              </span>
              ${(() => {
                const notice = reloadScopeNotice(patchResult.reload_scope)
                return html`<span className="kp-pill" data-tone=${notice.tone} title=${notice.detail}>${notice.label}</span>`
              })()}
            </div>
            ${patchResult.validation_warnings.map((w, i) => html`
              <div key=${i} className="ap-error sev-warn">⚠ ${w}</div>
            `)}
            <pre className="kp-diff">${renderDiffLines(patchResult.unified_diff)}</pre>
          </div>
        `}
      </section>

      <!-- Secrets & OAuth Identity Section -->
      <div className="kp-grid-2">
        <section className="kp-card" aria-label="Keeper 시크릿 환경변수">
          <div className="kp-card-head">
            <h3>Secrets (Write-Only Env)</h3>
          </div>
          ${!canMutateSecrets
            ? html`
                <div className="kp-empty" data-testid="keeper-secrets-admin-locked" role="status">
                  Keeper 시크릿 환경변수 관리는 관리자 전용입니다.
                </div>
              `
            : html`
                <select
                  className="kp-input"
                  aria-label="시크릿 범위"
                  value=${secretScope}
                  onChange=${(e: SyntheticEvent) => setSecretScope((e.currentTarget as HTMLSelectElement).value as 'keeper' | 'shared')}
                >
                  <option value="keeper">keeper (${keeperName})</option>
                  <option value="shared">shared (workspace)</option>
                </select>
                <input
                  type="text"
                  className="kp-input"
                  placeholder="ENV_VAR_NAME"
                  aria-label="시크릿 이름"
                  value=${secretName}
                  onInput=${(e: SyntheticEvent) => setSecretName((e.currentTarget as HTMLInputElement).value)}
                />
                <input
                  type="password"
                  className="kp-input"
                  placeholder="시크릿 값 (저장 후 재표시되지 않음)"
                  aria-label="시크릿 값"
                  value=${secretValue}
                  onInput=${(e: SyntheticEvent) => setSecretValue((e.currentTarget as HTMLInputElement).value)}
                />
                <div className="kp-lifecycle-bar">
                  <button type="button" className="btn-primary" onClick=${() => void handleSaveSecret()}>
                    시크릿 저장
                  </button>
                  <button type="button" className="kp-btn-danger" onClick=${() => void handleDeleteSecret()}>
                    시크릿 삭제
                  </button>
                </div>
                ${secretError && html`<div className="ap-error" role="alert">${secretError}</div>`}
              `}
        </section>

        <section className="kp-card" aria-label="OAuth 연결 계정 및 도구">
          <div className="kp-card-head">
            <h3>OAuth Identity & Attached Tools</h3>
          </div>
          ${!canReadOAuth
            ? html`
                <div className="kp-empty" data-testid="keeper-oauth-admin-locked" role="status">
                  OAuth 연결 계정 및 도구 조회는 워크스페이스 멤버 로그인 후 사용할 수 있습니다.
                </div>
              `
            : html`
          ${!canMutateOAuth && html`
            <div className="kp-roster-sub" data-testid="keeper-oauth-admin-locked" role="status">
              OAuth 연결·해제·앱 등록 변경은 관리자 전용입니다 (읽기 전용 보기).
            </div>
          `}
          ${oauthError && html`<div className="ap-error" role="alert">${oauthError}</div>`}
          ${canMutateOAuth && activeOAuthFlow && html`
            <div className="kp-block-card kp-block-card--tool" data-testid="keeper-config-oauth-flow" role="status">
              <div className="kp-card-head">
                <strong>${activeOAuthFlow.providerLabel} · ${activeOAuthFlow.phase}</strong>
                <button
                  type="button"
                  className="btn-ghost"
                  onClick=${() => {
                    oauthFlowRef.current?.cancel()
                    setActiveOAuthFlow(null)
                  }}
                >
                  닫기
                </button>
              </div>
              <div className="kp-roster-sub">${activeOAuthFlow.message}</div>
              <div className="kp-pill-row">
                ${activeOAuthFlow.authorizeUrl && html`
                  <a
                    className="btn-primary"
                    href=${activeOAuthFlow.authorizeUrl}
                    target="_blank"
                    rel="noopener noreferrer"
                  >
                    OAuth 인증 페이지 열기 ↗
                  </a>
                `}
                ${activeOAuthFlow.deviceCode && html`
                  <span className="kp-pill" data-tone="brass">${activeOAuthFlow.deviceCode}</span>
                `}
              </div>
            </div>
          `}
          ${canMutateOAuth && clientDrawer && html`
            <form
              className="kp-block-card kp-block-card--memory"
              data-testid="keeper-config-oauth-client-form"
              onSubmit=${async (ev: SyntheticEvent) => {
                ev.preventDefault()
                const cur = authSession.peek()
                if (!canAdminOperatorKeeper(ownership, cur) || !clientDrawer.clientId.trim()) return
                const targetKeeper = keeperName
                const startEpoch = currentSessionEpoch()
                const submittedLabel = clientDrawer.providerLabel
                setClientBusy(true)
                const res = await saveKeeperOAuthClient({
                  provider: clientDrawer.provider,
                  clientId: clientDrawer.clientId,
                  clientSecret: clientDrawer.clientSecret,
                  scopes: clientDrawer.scopes,
                })
                if (!mountedRef.current || activeKeeperRef.current !== targetKeeper || !isEpochCurrent(startEpoch)) return
                setClientBusy(false)
                if (!res.ok) {
                  setOauthError(`앱 등록 실패: ${res.error.message}`)
                  return
                }
                setOauthError(null)
                pushShellToast(`${submittedLabel} OAuth 앱 등록 완료`, 'success')
                setClientDrawer(null)
                void loadProviders()
              }}
            >
              <div className="kp-card-head">
                <strong>내 OAuth 앱 등록 · ${clientDrawer.providerLabel}</strong>
                <button type="button" className="btn-ghost" onClick=${() => setClientDrawer(null)}>닫기</button>
              </div>
              ${clientDrawer.callbackUrl && html`
                <div className="kp-pill-row" data-testid="keeper-oauth-callback-url" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-2)' }}>
                  <span>Callback URL:</span>
                  <code className="mono" style=${{ overflowWrap: 'anywhere' }}>${clientDrawer.callbackUrl}</code>
                  <button
                    type="button"
                    className="btn-ghost"
                    onClick=${() => {
                      const targetUrl = clientDrawer.callbackUrl
                      if (!targetUrl) return
                      void copyToClipboard(targetUrl).then((copied) => {
                        if (!mountedRef.current) return
                        if (copied) {
                          setOauthError(null)
                          pushShellToast('Callback URL 복사 완료', 'success')
                        } else {
                          setOauthError('Callback URL 복사에 실패했습니다.')
                        }
                      })
                    }}
                  >
                    복사
                  </button>
                </div>
              `}
              ${!clientDrawer.callbackUrl && clientDrawer.callbackProblem && html`
                <div className="kp-err" data-testid="keeper-oauth-callback-problem" style=${{ fontSize: 'var(--fs-11)' }}>
                  Callback 오류: ${clientDrawer.callbackProblem}
                </div>
              `}
              <input
                type="text"
                className="kp-input"
                aria-label="Keeper OAuth Client ID"
                placeholder="Client ID (필수)"
                required
                value=${clientDrawer.clientId}
                onInput=${(e: SyntheticEvent) => {
                  const clientId = (e.currentTarget as HTMLInputElement).value
                  setClientDrawer((cur) => (cur ? { ...cur, clientId } : null))
                }}
              />
              <input
                type="password"
                className="kp-input"
                aria-label="Keeper OAuth Client Secret"
                placeholder="Client Secret (공개 PKCE 앱은 비워두세요)"
                value=${clientDrawer.clientSecret}
                onInput=${(e: SyntheticEvent) => {
                  const clientSecret = (e.currentTarget as HTMLInputElement).value
                  setClientDrawer((cur) => (cur ? { ...cur, clientSecret } : null))
                }}
              />
              <input
                type="text"
                className="kp-input"
                aria-label="Keeper OAuth Scopes"
                placeholder="Scopes (선택)"
                value=${clientDrawer.scopes}
                onInput=${(e: SyntheticEvent) => {
                  const scopes = (e.currentTarget as HTMLInputElement).value
                  setClientDrawer((cur) => (cur ? { ...cur, scopes } : null))
                }}
              />
              <button type="submit" className="btn-primary" disabled=${clientBusy}>
                ${clientBusy ? '저장 중…' : '앱 저장'}
              </button>
            </form>
          `}
          ${providers.length === 0
            ? html`<div className="kp-empty">연결 가능한 OAuth 공급자 없음</div>`
            : providers.map((prov) => html`
                <div key=${prov.provider} className="kp-field-row">
                  <div>
                    <div className="identity-named">
                      <${IdentityMark} providerId=${prov.provider} providerLabel=${prov.provider_label} />
                      <div className="kp-roster-name">${prov.provider_label}</div>
                    </div>
                    <div className="kp-roster-sub">
                      ${prov.problem
                        ? `⚠ ${prov.problem}`
                        : prov.attached
                          ? `연결됨 · 도구 ${prov.tools?.length ?? 0}개`
                          : '미연결'}
                    </div>
                  </div>
                  ${canMutateOAuth && html`
                    <div className="kp-pill-row">
                      ${prov.provider !== 'github' && html`
                        <button
                          type="button"
                          className="btn-ghost"
                          onClick=${() => setClientDrawer({
                            provider: prov.provider,
                            providerLabel: prov.provider_label,
                            clientId: '',
                            clientSecret: '',
                            scopes: '',
                            callbackUrl: prov.callback_problem
                              ? null
                              : (prov.callback_url ?? oauthCallbackUrl),
                            callbackProblem: prov.callback_problem ?? null,
                          })}
                        >
                          앱 설정
                        </button>
                      `}
                      ${prov.attached
                        ? html`
                            <button
                              type="button"
                              className="btn-ghost"
                              disabled=${prov.switch_problem != null}
                              onClick=${async () => {
                                const cur = authSession.peek()
                                if (!canAdminOperatorKeeper(ownership, cur)) return
                                const targetKeeper = keeperName
                                const startEpoch = currentSessionEpoch()
                                const next = !(prov.enabled ?? true)
                                const res = await setKeeperIdentitySwitch(targetKeeper, prov.provider, next)
                                if (!mountedRef.current || activeKeeperRef.current !== targetKeeper || !isEpochCurrent(startEpoch)) return
                                if (res.ok) {
                                  setOauthError(null)
                                  pushShellToast(`${prov.provider_label} ${next ? '활성화' : '비활성화'}`, 'success')
                                } else {
                                  setOauthError(res.error.message)
                                }
                                void loadProviders()
                              }}
                            >
                              ${prov.enabled === false ? '켜기' : '끄기'}
                            </button>
                            <button
                              type="button"
                              className="btn-ghost"
                              onClick=${async () => {
                                const cur = authSession.peek()
                                if (!canAdminOperatorKeeper(ownership, cur)) return
                                const targetKeeper = keeperName
                                const startEpoch = currentSessionEpoch()
                                const res = await refreshKeeperIdentityTools(targetKeeper, prov.provider)
                                if (!mountedRef.current || activeKeeperRef.current !== targetKeeper || !isEpochCurrent(startEpoch)) return
                                if (res.ok) {
                                  setOauthError(null)
                                  pushShellToast(`${prov.provider_label} 도구 목록 갱신`, 'success')
                                } else {
                                  setOauthError(res.error.message)
                                }
                                void loadProviders()
                              }}
                            >
                              갱신
                            </button>
                            <button
                              type="button"
                              className="kp-btn-danger"
                              onClick=${async () => {
                                const cur = authSession.peek()
                                if (!canAdminOperatorKeeper(ownership, cur)) return
                                const targetKeeper = keeperName
                                const startEpoch = currentSessionEpoch()
                                const res = await disconnectKeeperOAuth(targetKeeper, prov.provider)
                                if (!mountedRef.current || activeKeeperRef.current !== targetKeeper || !isEpochCurrent(startEpoch)) return
                                if (res.ok) {
                                  setOauthError(null)
                                  pushShellToast(`${prov.provider_label} 연결 해제됨`, 'success')
                                } else {
                                  setOauthError(res.error.message)
                                }
                                void loadProviders()
                              }}
                            >
                              해제
                            </button>
                          `
                        : html`
                            <button
                              type="button"
                              className="btn-primary"
                              onClick=${() => {
                                const cur = authSession.peek()
                                if (!canAdminOperatorKeeper(ownership, cur)) return
                                oauthFlowRef.current?.cancel()
                                setOauthError(null)
                                if (prov.provider === 'github') {
                                  oauthFlowRef.current = startKeeperGithubDeviceFlow({
                                    keeper: keeperName,
                                    providerLabel: prov.provider_label,
                                    onUpdate: (st) => {
                                      setActiveOAuthFlow(st)
                                    },
                                    onSettled: (ok) => {
                                      if (ok) void loadProviders()
                                    },
                                  })
                                  return
                                }
                                oauthFlowRef.current = startKeeperOAuthPopupFlow({
                                  keeper: keeperName,
                                  provider: prov.provider,
                                  providerLabel: prov.provider_label,
                                  onUpdate: (st) => {
                                    setActiveOAuthFlow(st)
                                  },
                                  onSettled: (ok) => {
                                    if (ok) void loadProviders()
                                  },
                                })
                              }}
                            >
                              연결
                            </button>
                          `}
                    </div>
                  `}
                </div>
              `)}
              `}
        </section>
      </div>
    </div>
  `
}
