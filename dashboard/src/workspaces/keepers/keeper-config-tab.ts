/**
 * Keeper Config (`/keepers/:name/config`)
 *
 * - Schema-driven Keeper editor (`/api/v1/config/schema?target=keeper:<name>`, V2Envelope)
 * - `POST /api/v1/config/patch` `dry_run: true` unified diff preview + CAS `expected_sha256` apply
 *   + plain reload notice after a patch (`reloadScopeNotice`) + `409 conflict_cas` handling
 *   A field shows where its value came from only when the person acts on it,
 *   and says so when a change to it waits for a server restart.
 * - Secrets (`POST /api/v1/keepers/:k/secrets`) & OAuth Identity Providers (`/api/v1/keepers/oauth/attached-tools`)
 * - The Keeper's active schedules (`KeeperSchedulesCard`), which live in the schedule ledger, not the TOML
 */

import { html } from '../../lib/html'
import { isDismissEscape, isUnmodifiedKeyDown } from '../../lib/keyboard'
import { ShellIcon } from '../../shell/icons'
import { KeeperProviderList } from './keeper-provider-list'
import { useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState, type KeyboardEvent, type MouseEvent, type SyntheticEvent } from 'react'
import { copyToClipboard } from '../../components/common/copyable-code'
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
  isConfigDraftRejection,
  patchOpForField,
  postConfigPatchApi,
  type ConfigPatchChange,
  type ConfigPatchResult,
  type ConfigSchemaData,
} from '../../api/config-schema'
import { currentRoute } from '../../routes/router'
import { reloadScopeNotice } from '../settings/types'
import { useConfigActionFocus } from '../settings/use-config-action-focus'
import { pushShellToast } from '../../shell/shell-state'
import { canAdminOperatorKeeper, isOperatorKeeper, isPersonKeeper, keeperOwnershipKey } from './keeper-access'
import { KeeperConfigSections } from './keeper-config-sections'
import { changedKeeperField, keeperBootProblems, type KeeperFieldDraft } from './keeper-config-value'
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
  return html`<${OperatorKeeperConfigTab} key=${props.keeperName} ...${props} />`
}

// A patch reply and the exact changes the request sent.
interface PatchOutcome {
  readonly result: ConfigPatchResult
  readonly sent: readonly ConfigPatchChange[]
}

interface ConfigFailure {
  readonly message: string
  // Only a rejected preview can refer to a draft edited while it was in flight.
  readonly sent?: readonly ConfigPatchChange[]
}

function OperatorKeeperConfigTab(props: KeeperConfigTabProps) {
  const { keeperName, ownership } = props
  const ownershipKey = keeperOwnershipKey(ownership)
  const session = authSession.value
  const adminLocked = !canAdminOperatorKeeper(ownership, session)
  const [schema, setSchema] = useState<ConfigSchemaData | null>(null)
  const [activeCategoryId, setActiveCategoryId] = useState<string>('')
  const [drafts, setDrafts] = useState<Record<string, KeeperFieldDraft>>({})
  const [patchOutcome, setPatchOutcome] = useState<PatchOutcome | null>(null)
  const [failure, setFailure] = useState<ConfigFailure | null>(null)
  const [casConflict, setCasConflict] = useState(false)
  const [activity, setActivity] = useState<'read' | 'preview' | 'apply' | 'readback' | null>(null)
  const reading = activity === 'read' || activity === 'readback'
  const editLocked = reading || activity === 'apply'

  // Secrets & OAuth Identity state
  const [secretScope, setSecretScope] = useState<'keeper' | 'shared'>('keeper')
  const [secretName, setSecretName] = useState('')
  const [secretValue, setSecretValue] = useState('')
  const [secretError, setSecretError] = useState<string | null>(null)
  const [providers, setProviders] = useState<readonly KeeperAttachedProvider[] | null>(null)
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
  const clientOpener = useRef<HTMLButtonElement>(null)
  const clientInput = useRef<HTMLInputElement>(null)
  const oauthHeading = useRef<HTMLHeadingElement>(null)
  const restoreClientFocus = useRef(false)
  useLayoutEffect(() => {
    if (clientInput.current) clientInput.current.focus()
    else if (restoreClientFocus.current) {
      // The search can change while the form is open. After committing
      // the render, use the section heading if its opener has disappeared.
      restoreClientFocus.current = false
      const opener = clientOpener.current
      const target = opener?.isConnected && !opener.disabled ? opener : oauthHeading.current
      target?.focus()
    }
  }, [clientDrawer?.provider])

  const closeClient = () => {
    restoreClientFocus.current = true
    setClientDrawer(null)
  }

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

  const loadSchema = useCallback(async (afterApply = false) => {
    if (adminLocked) return
    schemaAbortRef.current?.abort()
    const ctrl = new AbortController()
    schemaAbortRef.current = ctrl
    setActivity(afterApply ? 'readback' : 'read')
    const targetKeeper = keeperName
    const startEpoch = currentSessionEpoch()
    setFailure(null)
    setCasConflict(false)
    const schemaRes = await fetchConfigSchemaApi(`keeper:${targetKeeper}`, ctrl.signal)
    if (!mountedRef.current || activeKeeperRef.current !== targetKeeper || !isEpochCurrent(startEpoch) || ctrl.signal.aborted) {
      return
    }
    setActivity(null)
    if (!schemaRes.ok) {
      // A successful write invalidated the old revision. Leave the receipt
      // and retry button available without offering the old patch again.
      if (afterApply) {
        setSchema(null)
        setDrafts({})
      }
      if (schemaRes.error.kind !== 'aborted' && schemaRes.error.kind !== 'epoch_stale') {
        setFailure({ message: afterApply ? `저장한 설정을 다시 읽지 못했어요. ${schemaRes.error.message}` : schemaRes.error.message })
      }
      return
    }
    // The server also sends workspace categories that have no fields for
    // this Keeper. Selection, deep links and drafts use the same visible set.
    const categories = schemaRes.value.categories.filter((category) => category.fields.length > 0)
    setSchema({ ...schemaRes.value, categories })
    setDrafts({})
    if (!afterApply) {
      setPatchOutcome(null)
    }
    const routeSection = currentRoute.peek().query.section
    const requestedCat = resolveSectionCategoryId(categories, routeSection)
    const firstCat = categories[0]?.id ?? ''
    setActiveCategoryId((cur) => {
      if (cur && categories.some((c) => c.id === cur)) {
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
    setActivity(null)
    setSchema(null)
    setActiveCategoryId('')
    setDrafts({})
    setPatchOutcome(null)
    setFailure(null)
    setCasConflict(false)
    setSecretName('')
    setSecretValue('')
    setSecretError(null)
    setProviders(null)
    setClientBusy(false)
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

  const { editedCount, pendingChanges, problems } = useMemo(() => {
    const out: ConfigPatchChange[] = []
    let editedCount = 0
    const problems = keeperBootProblems(allFields, drafts)
    for (const field of allFields) {
      const draft = drafts[field.full_key]
      if (!draft || !changedKeeperField(field, draft)) continue
      editedCount += 1
      const change = patchOpForField(field, draft.text, draft.remove, ',')
      if (change) out.push(change)
      else problems.push({
        field,
        message: field.kind.type === 'integer' ? '정수를 입력하세요.' : '입력한 값을 확인하세요.',
      })
    }
    return { editedCount, pendingChanges: out, problems }
  }, [allFields, drafts])

  const canSubmit = activity === null && pendingChanges.length > 0 && problems.length === 0

  // A dry-run diff shows only while "설정 적용" would send the same changes
  // it was computed for. An edit or a schema reload makes a new
  // `pendingChanges` array, so the diff goes away even when its reply lands
  // after that change. An applied result records what was written and stays.
  const patchResult =
    patchOutcome && (patchOutcome.result.applied || patchOutcome.sent === pendingChanges)
      ? patchOutcome.result
      : null

  const configError = !failure?.sent || failure.sent === pendingChanges ? failure?.message : null

  const { rememberSubmitter, resultRef, errorRef } = useConfigActionFocus(activity !== null)

  const runPatch = async (dryRun: boolean, event: MouseEvent<HTMLButtonElement>) => {
    if (adminLocked || !schema || !canSubmit) return
    rememberSubmitter(event)
    const sent = pendingChanges
    const targetKeeper = keeperName
    const startEpoch = currentSessionEpoch()
    setActivity(dryRun ? 'preview' : 'apply')
    setFailure(null)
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
    setActivity(null)
    if (!res.ok) {
      if (res.error.kind === 'conflict_cas' || res.error.status === 409) {
        setCasConflict(true)
      }
      const { message } = res.error
      const rejectedDraft = dryRun && isConfigDraftRejection(res.error)
      setFailure(rejectedDraft ? { message, sent } : { message })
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
      <section className="kp-card kp-config-card" aria-label="Keeper 설정 (TOML)">
        <div className="kp-card-head">
          <h3
            title=${schema?.file_sha256 ? `리비전 ${schema.file_sha256.slice(0, 8)} (sha256: ${schema.file_sha256})` : undefined}
            data-revision=${schema?.file_sha256 ? schema.file_sha256.slice(0, 8) : undefined}
          >
            Keeper 설정 (TOML)
          </h3>
          ${!adminLocked && html`
            <fieldset className="kp-pill-row" disabled=${activity === 'apply' || activity === 'preview'}>
              <span className="kp-pill" data-tone=${editedCount > 0 ? 'brass' : 'default'}>
                변경 ${editedCount}건
              </span>
              <${RefreshButton}
                label="스키마 새로고침"
                reading=${reading}
                onRefresh=${() => loadSchema(activity === 'readback' || (schema === null && patchResult?.applied === true))}
              />
            </fieldset>
          `}
        </div>

        ${adminLocked && html`
          <div className="kp-empty" data-testid="keeper-config-admin-locked" role="status">
            관리자만 Keeper 설정을 보고 변경할 수 있습니다.
          </div>
        `}

        ${!adminLocked && casConflict && html`
          <div className="ap-error" role="alert" ref=${errorRef} tabIndex=${-1} data-cas-conflict="true">
            CAS 충돌 (409 conflict_cas): 다른 변경이 먼저 적용되었습니다. 스키마를 다시 불러온 뒤 적용하세요.
          </div>
        `}
        ${!adminLocked && configError && !casConflict && html`<div className="ap-error" role="alert" ref=${errorRef} tabIndex=${-1}>${configError}</div>`}

        ${!adminLocked && schema && html`
          <${KeeperConfigSections}
            categories=${schema.categories}
            activeId=${activeCategoryId}
            onSelect=${setActiveCategoryId}
            drafts=${drafts}
            problems=${problems}
            disabled=${editLocked}
            onEdit=${(key: string, value: KeeperFieldDraft) => {
              if (!editLocked) setDrafts((cur) => ({ ...cur, [key]: value }))
            }}
          />
        `}

        ${!adminLocked && allFields.some((field) => field.writable) && html`
          <div className="kp-lifecycle-bar">
            <span className="sr-only" role="status">
              ${activity === 'preview' ? '변경분 확인 중' : activity === 'apply' ? '설정 저장 중' : activity === 'readback' ? '저장한 설정 확인 중' : ''}
            </span>
            <button
              type="button"
              className="btn-ghost"
              disabled=${!canSubmit}
              onClick=${(event: MouseEvent<HTMLButtonElement>) => void runPatch(true, event)}
            >
              변경 미리보기
            </button>
            <button
              type="button"
              className="btn-primary"
              disabled=${!canSubmit}
              onClick=${(event: MouseEvent<HTMLButtonElement>) => void runPatch(false, event)}
            >
              설정 적용
            </button>
          </div>
        `}

        ${!adminLocked && patchResult && html`
          <div>
            <div className="kp-pill-row" role="status" ref=${resultRef} tabIndex=${-1}>
              <span
                className="kp-pill"
                data-tone=${patchResult.applied ? 'ok' : 'info'}
                data-snapshot-id=${patchResult.snapshot_id ?? undefined}
                title=${patchResult.snapshot_id ? `snapshot: ${patchResult.snapshot_id}` : undefined}
              >
                ${patchResult.applied ? '적용 완료' : '변경 내용'}
              </span>
              ${(() => {
                const notice = reloadScopeNotice(patchResult.reload_scope)
                return html`<span className="kp-pill" data-tone=${notice.tone} title=${notice.detail}>${notice.label}</span>`
              })()}
            </div>
            ${patchResult.validation_warnings.map((w, i) => html`
              <div key=${i} className="ap-error sev-warn">⚠ ${w}</div>
            `)}
            <pre className="kp-diff" tabIndex=${0} role="region" aria-label="설정 변경 내역">${renderDiffLines(patchResult.unified_diff)}</pre>
          </div>
        `}
      </section>

      <!-- Secrets & OAuth Identity Section -->
      <div className="kp-grid-2 kp-config-connections">
        <section className="kp-card" aria-label="Keeper 시크릿 환경변수">
          ${!canMutateSecrets
            ? html`
                <div className="kp-empty" data-testid="keeper-secrets-admin-locked" role="status">
                  Keeper 시크릿 환경변수 관리는 관리자 전용입니다.
                </div>
              `
            : html`
                <div className="kp-card-head">
                  <h3>시크릿</h3>
                  <span className="kp-pill">쓰기 전용</span>
                </div>
                <details className="ap-disclosure">
                  <summary className="ap-disclosure-trigger">
                    환경변수 관리
                    <${ShellIcon} name="chevron" />
                  </summary>
                  <div className="ap-disclosure-body">
                    <p className="ap-card-sub">저장한 값은 다시 표시되지 않습니다.</p>
                    <select
                      className="kp-input"
                      aria-label="시크릿 범위"
                      value=${secretScope}
                      onChange=${(e: SyntheticEvent) => setSecretScope((e.currentTarget as HTMLSelectElement).value as 'keeper' | 'shared')}
                    >
                      <option value="keeper">이 Keeper (${keeperName})</option>
                      <option value="shared">워크스페이스 공용</option>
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
                      placeholder="시크릿 값" autoComplete="new-password"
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
                  </div>
                </details>
                ${secretError && html`<div className="ap-error" role="alert">${secretError}</div>`}
              `}
        </section>

        <section className="kp-card" aria-label="OAuth 연결 계정 및 도구">
          <div className="kp-card-head">
            <h3 ref=${oauthHeading} tabIndex=${-1}>OAuth 연결</h3>
            ${canReadOAuth && providers && html`
              <span className="kp-pill">연결됨 ${providers.filter(p => p.attached).length}</span>
            `}
          </div>
          ${!canReadOAuth
            ? html`
                <div className="kp-empty" data-testid="keeper-oauth-admin-locked" role="status">
                  로그인한 멤버만 연결을 볼 수 있습니다.
                </div>
              `
            : html`
          ${!canMutateOAuth && html`
            <div className="kp-roster-sub" data-testid="keeper-oauth-admin-locked" role="status">
              관리자만 연결을 변경할 수 있습니다.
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
              aria-label=${`${clientDrawer.providerLabel} 앱 설정`}
              onKeyDown=${(e: KeyboardEvent) => {
                if (clientBusy || !isDismissEscape(e) || !isUnmodifiedKeyDown(e) || e.repeat) return
                e.preventDefault()
                e.stopPropagation()
                closeClient()
              }}
              onSubmit=${async (ev: SyntheticEvent) => {
                ev.preventDefault()
                const cur = authSession.peek()
                if (!canAdminOperatorKeeper(ownership, cur) || clientBusy || !clientDrawer.clientId.trim()) return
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
                if (document.activeElement === document.body || clientInput.current?.form?.contains(document.activeElement)) closeClient()
                else setClientDrawer(null)
                void loadProviders()
              }}
            >
              <div className="kp-card-head">
                <strong>내 OAuth 앱 등록 · ${clientDrawer.providerLabel}</strong>
                <button type="button" className="btn-ghost" onClick=${closeClient} disabled=${clientBusy}>닫기</button>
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
                ref=${clientInput}
                readOnly=${clientBusy}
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
                readOnly=${clientBusy}
                aria-label="Keeper OAuth Client Secret"
                autoComplete="new-password"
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
                readOnly=${clientBusy}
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
          ${providers === null
            ? !oauthError && html`<div className="kp-empty" role="status">연결 확인 중…</div>`
            : providers.length === 0
              ? html`<div className="kp-empty">연결 가능한 서비스가 없습니다.</div>`
              : html`
                <${KeeperProviderList}
                  providers=${providers}
                  renderActions=${canMutateOAuth ? (prov: KeeperAttachedProvider) => html`
                    <div className="kp-pill-row">
                      ${prov.provider !== 'github' && html`
                        <button
                          type="button"
                          className="btn-ghost"
                          disabled=${clientDrawer !== null}
                          aria-label=${`${prov.provider_label} 앱 설정`}
                          onClick=${(event: MouseEvent<HTMLButtonElement>) => {
                            clientOpener.current = event.currentTarget
                            setClientDrawer({
                              provider: prov.provider,
                              providerLabel: prov.provider_label,
                              clientId: '',
                              clientSecret: '',
                              scopes: '',
                              callbackUrl: prov.callback_problem
                                ? null
                                : (prov.callback_url ?? oauthCallbackUrl),
                              callbackProblem: prov.callback_problem ?? null,
                            })
                          }}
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
                              aria-label=${`${prov.provider_label} ${prov.enabled === false ? '켜기' : '끄기'}`}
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
                              aria-label=${`${prov.provider_label} 도구 갱신`}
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
                              aria-label=${`${prov.provider_label} 연결 해제`}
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
                              aria-label=${`${prov.provider_label} 연결`}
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
                  ` : undefined}
                />
              `}
              `}
        </section>
      </div>
    </div>
  `
}
