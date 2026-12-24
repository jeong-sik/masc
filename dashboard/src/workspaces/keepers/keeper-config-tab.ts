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
 * - The Keeper's Slack guests (`SlackGuestsCard`), for the person who may change the Keeper: the owner of a
 *   Person Keeper, an Admin for an Operator Keeper
 * - The Keeper's own Slack bot, for an Admin (`KeeperSlackCards`)
 */

import { KEEPER_GROUP_COPY, KEEPER_SEGMENT_COPY, resolveCopy } from '../../lib/copy'
import { html } from '../../lib/html'
import { readFailureMessage } from '../../lib/read-failure'
import { hasOtherAccounts, heldUnderAnyAccount, OAuthServiceList } from '../../components/common/oauth-service-list'
import { DEFAULT_ACCOUNT } from '../../lib/oauth-account'
import { emptyOAuthClientFields, OAuthClientForm, OAuthConnectButton, useOAuthFocus, type OAuthClientDraft } from '../../components/common/oauth-client'
import { useCallback, useEffect, useId, useMemo, useRef, useState, type MouseEvent, type SyntheticEvent } from 'react'
import { UnifiedDiffView } from '../../components/common/unified-diff'
import { RefreshButton } from '../../components/primitives/refresh-button'
import { authSession, canAccessMemberWorkspace, canManageWorkspaceContent, currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import {
  disconnectKeeperOAuth,
  refreshKeeperIdentityTools,
  setKeeperIdentitySwitch,
  saveKeeperOAuthClient,
  startKeeperGithubDeviceFlow,
  startKeeperOAuthPopupFlow,
  whyNotRevoked,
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
import { isConnectionsSection, type ResolvedRoute } from '../../routes/router'
import { connectorTimelinePath } from '../../routes/paths'
import { reloadScopeNotice } from '../settings/types'
import { useConfigActionFocus } from '../settings/use-config-action-focus'
import { pushShellToast } from '../../shell/shell-state'
import { canAccessKeeperPrivateContent, canAdminOperatorKeeper, isOperatorKeeper, isPersonKeeper, keeperOwnershipKey } from './keeper-access'
import { keeperSettingsCategories } from './keeper-config-copy'
import { KeeperConfigSections } from './keeper-config-sections'
import { changedKeeperField, hasHiddenListEdit, keeperBootProblems, type KeeperFieldDraft } from './keeper-config-value'
import { KeeperSchemaRefresh } from './keeper-schema-refresh'
import { KeeperMessengerCard } from './keeper-messenger-card'
import { KeeperOrderCard } from './keeper-order-card'
import { KeeperSchedulesCard } from './keeper-schedules-card'
import { KeeperSlackCards } from './keeper-slack-cards'
import { KeeperWebhooksCard } from './keeper-webhooks-card'
import { GoogleDriveQuotaLines } from './google-drive-quota'
import { AddIdentityAccount, IdentityAccountChips, RevokeChoice, accountChoicesOf, readiedAccountsOf } from './keeper-identity-accounts'
import { SharedLogins, canShareOwnLogin, sharedLoginUsedBy } from './keeper-shared-logins'
import {
  fetchKeeperOAuthAttachedToolsApi,
  mutateKeeperSecretApi,
} from './keepers-api'
import type {
  KeeperAttachedProvider,
  KeeperOwnership,
} from './types'

export interface KeeperConfigTabProps {
  /** The address the Keepers screen is drawn for. */
  readonly route: ResolvedRoute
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
    return html`<${PersonKeeperConfigTab} key=${props.keeperName} ...${props} />`
  }
  if (!isOperatorKeeper(props.ownership)) {
    return html`
      <div className="kp-scroll-pane" data-keeper-tab="config">
        <section className="kp-card" data-testid="keeper-config-ownership-unknown" role="status">
          <div className="kp-card-head">
            <h3>${resolveCopy(KEEPER_GROUP_COPY.settings)}</h3>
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

function PersonKeeperConfigTab(props: KeeperConfigTabProps) {
  const routeSection = props.route.query.section
  const connections = isConnectionsSection(routeSection)
  const canManage = canAccessKeeperPrivateContent(props.ownership, authSession.value)
  return html`
    <div className="kp-scroll-pane" data-keeper-tab="config">
      ${!connections ? html`
        <section className="kp-card" data-testid="keeper-config-person-notice" role="status">
          <div className="kp-card-head">
            <h3>${resolveCopy(KEEPER_GROUP_COPY.settings)}</h3>
          </div>
          <p className="kp-roster-sub kp-wrap-text">
            개인 Keeper의 설정은 소유자가 <strong>My Personal Keepers</strong> 범위에서 관리합니다.
          </p>
        </section>
      ` : html`
        <div className="kp-config-connections">
          <${KeeperSlackCards} keeperName=${props.keeperName} canManagePeople=${canManage} routeSection=${routeSection} />
          ${canManage && html`
            <${KeeperWebhooksCard} key=${props.keeperName} keeperName=${props.keeperName} canManage=${true} />
          `}
        </div>
      `}
    </div>
  `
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
  const [showKeys, setShowKeys] = useState(false)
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
  const [secretAction, setSecretAction] = useState<'set_env' | 'delete_env' | null>(null)
  const secretBusy = secretAction !== null
  const [secretError, setSecretError] = useState<string | null>(null)
  const [providers, setProviders] = useState<readonly KeeperAttachedProvider[] | null>(null)
  const [oauthCallbackUrl, setOauthCallbackUrl] = useState<string | null>(null)
  const [providerReadError, setProviderReadError] = useState<string | null>(null)
  const [oauthError, setOauthError] = useState<string | null>(null)
  const [activeOAuthFlow, setActiveOAuthFlow] = useState<ActiveKeeperOAuthFlow | null>(null)
  const [clientDrawer, setClientDrawer] = useState<OAuthClientDraft | null>(null)
  const [clientBusy, setClientBusy] = useState(false)
  /** The service whose new account is being named, before its login opens. */
  const [addingAccountFor, setAddingAccountFor] = useState<string | null>(null)
  const addAccountOpener = useRef<HTMLButtonElement | null>(null)
  const addAccountFormId = useId()
  const connectId = useId()
  /** The account chip whose refresh or detach is under way. */
  const [accountBusy, setAccountBusy] = useState<string | null>(null)
  /** The own login that is being offered to other Keepers. */
  const [sharingOwn, setSharingOwn] = useState<{ readonly provider: string; readonly account: string } | null>(null)
  /** The services whose detach also asks the service to revoke the login. */
  const [revokeToo, setRevokeToo] = useState<ReadonlySet<string>>(new Set())
  const oauthFocus = useOAuthFocus(providers, clientDrawer)
  const captureProviderFocus = oauthFocus.capture
  const oauthFlowRef = useRef<KeeperOAuthFlowHandle | null>(null)
  const mountedRef = useRef(true)
  const activeKeeperRef = useRef(keeperName)
  const schemaAbortRef = useRef<AbortController | null>(null)
  const providersAbortRef = useRef<AbortController | null>(null)
  const lastAppliedSectionRef = useRef<string | undefined>(undefined)
  activeKeeperRef.current = keeperName
  const routeSection = props.route.query.section
  const connections = isConnectionsSection(routeSection)
  // A schema read picks its category when it answers, by the section of the address the tab is drawn for then.
  const routeSectionRef = useRef(routeSection)
  routeSectionRef.current = routeSection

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
        const message = readFailureMessage(schemaRes.error)
        setFailure({ message: afterApply ? `저장한 설정을 다시 읽지 못했습니다. ${message}` : message })
      }
      return
    }
    // Selection, deep links and drafts use the same set the tab draws.
    const categories = keeperSettingsCategories(schemaRes.value.categories)
    setSchema({ ...schemaRes.value, categories })
    setDrafts({})
    if (!afterApply) {
      setPatchOutcome(null)
    }
    const section = routeSectionRef.current
    const requestedCat = resolveSectionCategoryId(categories, section)
    const firstCat = categories[0]?.id ?? ''
    setActiveCategoryId((cur) => {
      if (cur && categories.some((c) => c.id === cur)) {
        return cur
      }
      if (requestedCat) {
        lastAppliedSectionRef.current = section
        return requestedCat
      }
      return firstCat
    })
  }, [keeperName, adminLocked])

  const preferredProvider = routeSection === 'oauth' ? props.route.query.provider : undefined
  const oauthHeading = oauthFocus.heading
  useEffect(() => {
    if (routeSection !== 'oauth') return
    oauthHeading.current?.focus({ preventScroll: true })
    oauthHeading.current?.scrollIntoView?.({ block: 'start' })
  }, [oauthHeading, routeSection, preferredProvider])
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
      captureProviderFocus()
      setProviders(provRes.value.providers)
      setOauthCallbackUrl(provRes.value.callbackUrl)
      setProviderReadError(null)
    } else if (provRes.error.kind !== 'aborted' && provRes.error.kind !== 'epoch_stale') {
      setProviderReadError(readFailureMessage(provRes.error))
    }
  }, [keeperName, ownershipKey, captureProviderFocus])

  const canReadOAuth = canAccessMemberWorkspace(session) && isOperatorKeeper(ownership)
  const canMutateSecrets = !adminLocked
  const canMutateOAuth = !adminLocked

  // One account of a service, or `default` when none is named. The default's
  // toast keeps the service's name alone, as before accounts.
  const accountLabel = (prov: KeeperAttachedProvider, account?: string) =>
    account === undefined || account === DEFAULT_ACCOUNT ? prov.provider_label : `${prov.provider_label} ${account} 계정`

  // The accounts known to be held: the listed ones, and `default` when the row
  // says it is attached, which holds even when the list did not read.
  const heldAccountsOf = (prov: KeeperAttachedProvider): readonly string[] => [
    ...new Set([...(prov.attached ? [DEFAULT_ACCOUNT] : []), ...prov.accounts.map(entry => entry.account)]),
  ]

  const ownAccountsOf = (prov: KeeperAttachedProvider): readonly string[] =>
    heldAccountsOf(prov).filter(account => sharedLoginUsedBy(prov, keeperName, account) === null)

  const sharedBy = (prov: KeeperAttachedProvider) => (account: string): number | null =>
    sharedLoginUsedBy(prov, keeperName, account)?.keepers.length ?? null

  /** What the button of the account form offers, or null where the service has no use for that form. */
  const accountFormWord = (prov: KeeperAttachedProvider): string | null => {
    if (!prov.several_accounts) return null
    if (heldUnderAnyAccount(prov)) return '계정 추가'
    if (prov.login_kept_here) return '여러 Keeper로 로그인'
    return readiedAccountsOf(heldAccountsOf(prov), prov.apps).length > 0 ? '계정 추가' : null
  }

  const offerSharing = (prov: KeeperAttachedProvider, account: string): (() => void) | null =>
    canShareOwnLogin(prov, account) ? () => setSharingOwn({ provider: prov.provider, account }) : null

  // A chip's failure names its account: with several chips the alert alone does not say which one failed.
  const failureOf = (prov: KeeperAttachedProvider, account: string | undefined, message: string) =>
    account === undefined ? message : `${accountLabel(prov, account)}: ${message}`

  const refreshIdentity = async (prov: KeeperAttachedProvider, account?: string) => {
    const cur = authSession.peek()
    if (!canAdminOperatorKeeper(ownership, cur)) return
    const targetKeeper = keeperName
    const startEpoch = currentSessionEpoch()
    if (account !== undefined) setAccountBusy(account)
    const res = await refreshKeeperIdentityTools(targetKeeper, prov.provider, account)
    // Another Keeper's request finishing is not this one's to clear.
    if (!mountedRef.current || activeKeeperRef.current !== targetKeeper) return
    if (account !== undefined) setAccountBusy(null)
    if (!isEpochCurrent(startEpoch)) return
    if (res.ok) {
      setOauthError(null)
      pushShellToast(`${accountLabel(prov, account)} 도구 목록 갱신`, 'success')
    } else {
      setOauthError(failureOf(prov, account, res.error.message))
    }
    void loadProviders()
  }

  const detachIdentity = async (prov: KeeperAttachedProvider, account?: string) => {
    const cur = authSession.peek()
    if (!canAdminOperatorKeeper(ownership, cur)) return
    const targetKeeper = keeperName
    const startEpoch = currentSessionEpoch()
    if (account !== undefined) setAccountBusy(account)
    // A revocation would end a shared login for the others, so the choice is not about it; the card says so.
    const chosen = revokeToo.has(prov.provider)
    const revoke = chosen && sharedLoginUsedBy(prov, targetKeeper, account ?? DEFAULT_ACCOUNT) === null
    const res = await disconnectKeeperOAuth(targetKeeper, prov.provider, account, revoke)
    if (!mountedRef.current || activeKeeperRef.current !== targetKeeper) return
    if (account !== undefined) setAccountBusy(null)
    if (!isEpochCurrent(startEpoch)) return
    if (res.ok) {
      // The screen may be behind: a login it took for a shared one can be this Keeper's own by now.
      const stillGood = revoke || (chosen && res.value.ownLogin === true) ? whyNotRevoked(res.value.revocation) : null
      if (stillGood === null) {
        setOauthError(null)
        pushShellToast(`${accountLabel(prov, account)} ${revoke ? '연결 해제하고 폐기함' : '연결 해제됨'}`, 'success')
      } else {
        // masc has no token left to ask again with, so this stays on the screen.
        setOauthError(
          `${accountLabel(prov, account)} 연결은 해제했지만 서비스에서 폐기되지 않았습니다. `
          + `서비스의 계정 설정에서 끊으세요. (${stillGood})`,
        )
      }
    } else {
      setOauthError(failureOf(prov, account, res.error.message))
    }
    void loadProviders()
  }

  // Opens the login window, so it runs inside the click that asked for it.
  const startLogin = (
    prov: KeeperAttachedProvider,
    account?: string,
    registrationClientName?: string,
    shareWith?: readonly string[],
  ) => {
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
      account,
      registrationClientName,
      shareWith,
      providerLabel: accountLabel(prov, account),
      onUpdate: (st) => {
        setActiveOAuthFlow(st)
      },
      // A login that failed for this Keeper may still be there for others, and then this Keeper can be added to it.
      onSettled: () => { void loadProviders() },
    })
  }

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
    setAddingAccountFor(null)
    setSharingOwn(null)
    setAccountBusy(null)
    setOauthCallbackUrl(null)
    setProviderReadError(null)
    setOauthError(null)
    setActiveOAuthFlow(null)
    setClientDrawer(null)
    lastAppliedSectionRef.current = undefined
    if (!adminLocked) void loadSchema()
    return () => {
      schemaAbortRef.current?.abort()
    }
  }, [loadSchema, adminLocked])

  useEffect(() => {
    if (!connections || !canReadOAuth) return
    void loadProviders()
    return () => {
      providersAbortRef.current?.abort()
    }
  }, [connections, canReadOAuth, loadProviders])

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

  // A dry-run diff shows only while 「저장」 would send the same changes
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

  const changeSecret = async (action: 'set_env' | 'delete_env') => {
    if (secretBusy || !canAdminOperatorKeeper(ownership, authSession.peek())) return
    const name = secretName.trim()
    const saving = action === 'set_env'
    if (!name || (saving && !secretValue)) {
      setSecretError(saving ? '환경변수 이름과 값을 입력하세요.' : '삭제할 환경변수 이름을 입력하세요.')
      return
    }
    const targetKeeper = keeperName
    const startEpoch = currentSessionEpoch()
    setSecretAction(action)
    setSecretError(null)
    try {
      const res = await mutateKeeperSecretApi(targetKeeper, saving
        ? { action, scope: secretScope, name, value: secretValue }
        : { action, scope: secretScope, name })
      if (
        !mountedRef.current
        || activeKeeperRef.current !== targetKeeper
        || !isEpochCurrent(startEpoch)
        || !canAdminOperatorKeeper(ownership, authSession.peek())
      ) return
      if (!res.ok) {
        setSecretError(`${saving ? '저장' : '삭제'} 실패: ${res.error.message}`)
        return
      }
      if (saving) setSecretValue('')
      pushShellToast(`${secretScope}:${name} ${saving ? '저장' : '삭제'} 완료`, 'success')
    } finally {
      if (mountedRef.current) setSecretAction(null)
    }
  }

  const renderDiffLines = (diffText: string) =>
    html`<${UnifiedDiffView} diffText=${diffText} inline=${true} />`

  return html`
    <div className="kp-scroll-pane" data-keeper-tab="config">
      ${!connections && html`
      <section className="kp-card kp-config-card" aria-label=${resolveCopy(KEEPER_SEGMENT_COPY.config)}>
        <div className="kp-card-head">
          <h3
            title=${schema?.file_sha256 ? `리비전 ${schema.file_sha256.slice(0, 8)} (sha256: ${schema.file_sha256})` : undefined}
            data-revision=${schema?.file_sha256 ? schema.file_sha256.slice(0, 8) : undefined}
          >
            ${resolveCopy(KEEPER_SEGMENT_COPY.config)}
          </h3>
          ${!adminLocked && html`
            <fieldset className="kp-pill-row" disabled=${activity === 'apply' || activity === 'preview'}>
              ${editedCount > 0 && html`<span className="kp-pill" data-tone="brass">저장하지 않은 변경 ${editedCount}개</span>`}
              <button type="button" className="btn-ghost btn-compact" aria-pressed=${showKeys ? 'true' : 'false'}
                title="각 설정의 키를 함께 보여 줍니다." onClick=${() => setShowKeys((on) => !on)}>TOML 키 보기</button>
              <${KeeperSchemaRefresh}
                hasEdits=${editedCount > 0 || allFields.some(field => hasHiddenListEdit(field, drafts[field.full_key]))}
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
            그 사이 설정 파일이 바뀌었습니다. 새로고침한 뒤 저장하세요.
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
            showKeys=${showKeys}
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
              바뀌는 것 보기
            </button>
            <button
              type="button"
              className="btn-primary"
              disabled=${!canSubmit}
              onClick=${(event: MouseEvent<HTMLButtonElement>) => void runPatch(false, event)}
            >
              저장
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
                ${patchResult.applied ? '저장했습니다' : '저장하면 바뀌는 것'}
              </span>
              ${(() => {
                const notice = reloadScopeNotice(patchResult.reload_scope)
                return html`<span className="kp-pill" data-tone=${notice.tone} title=${notice.detail}>${notice.label}</span>`
              })()}
            </div>
            ${patchResult.validation_warnings.map((w, i) => html`
              <div key=${i} className="ap-error sev-warn">⚠ ${w}</div>
            `)}
            <pre className="kp-diff" tabIndex=${0} role="region" aria-label="파일에서 바뀌는 줄">${renderDiffLines(patchResult.unified_diff)}</pre>
          </div>
        `}
      </section>
      ${!adminLocked && html`<${KeeperOrderCard} key=${`order-${keeperName}`} keeperName=${keeperName} />`}
      <${KeeperSchedulesCard} key=${keeperName} keeperName=${keeperName} />
      `}

      ${connections && html`
      <div className="kp-grid-2 kp-config-connections">
        <section className="kp-connect-side" aria-labelledby=${`${connectId}-in`}>
          <h3 id=${`${connectId}-in`}>이 Keeper를 부르는 곳</h3>
          ${canReadOAuth && html`<${KeeperMessengerCard} keeperName=${keeperName} />`}
          <${KeeperSlackCards} keeperName=${keeperName} canManagePeople=${canAccessKeeperPrivateContent(ownership, session)} routeSection=${routeSection} />
          <${KeeperWebhooksCard}
            key=${keeperName}
            keeperName=${keeperName}
            canManage=${canAccessKeeperPrivateContent(ownership, session)}
          />
        </section>

        <section className="kp-connect-side" aria-labelledby=${`${connectId}-out`}>
          <h3 id=${`${connectId}-out`}>이 Keeper가 쓰는 서비스</h3>
          <section className="kp-card" aria-label="OAuth 연결 계정 및 도구">
            <div className="kp-card-head">
              <h3 ref=${oauthFocus.heading} tabIndex=${-1}>OAuth 연결</h3>
              <div className="kp-pill-row">
                ${!adminLocked && html`<a className="btn-ghost btn-sm"
                  href=${'#' + connectorTimelinePath({ kind: 'tools', keeper: keeperName })}>도구 호출 기록</a>`}
                ${canReadOAuth && providers?.some(heldUnderAnyAccount) && html`
                  <span className="kp-pill">연결됨 ${providers.filter(heldUnderAnyAccount).length}</span>
                `}
              </div>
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
            ${providerReadError && html`
              <div className="kp-lifecycle-bar">
                <span className="ap-error" role="alert">
                  ${providers ? '마지막 연결 목록 · 갱신 실패' : '연결 조회 실패'} · ${providerReadError}
                </span>
                <${RefreshButton} label="연결 다시 읽기" onRefresh=${loadProviders} />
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
                  ${activeOAuthFlow.phase === 'awaiting_user' && activeOAuthFlow.registerInstead && html`
                    <button
                      type="button"
                      className="btn-ghost"
                      data-testid="keeper-config-oauth-register-instead"
                      onClick=${() => {
                        const registerInstead = activeOAuthFlow.registerInstead
                        if (!registerInstead) return
                        oauthFlowRef.current?.cancel()
                        oauthFlowRef.current = registerInstead()
                      }}
                    >
                      앱을 등록해 다시 로그인
                    </button>
                  `}
                  ${activeOAuthFlow.deviceCode && html`
                    <span className="kp-pill" data-tone="brass">${activeOAuthFlow.deviceCode}</span>
                  `}
                </div>
              </div>
            `}
            ${canMutateOAuth && clientDrawer && html`
              <${OAuthClientForm}
                draft=${clientDrawer}
                busy=${clientBusy}
                focus=${oauthFocus}
                onClose=${() => setClientDrawer(null)}
                onEdit=${setClientDrawer}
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
                    account: clientDrawer.account,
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
                  oauthFocus.restoreAfterSave()
                  setClientDrawer(null)
                  void loadProviders()
                }}
              />
            `}
            ${providers === null
              ? !providerReadError && html`<div className="kp-empty" role="status">연결 확인 중…</div>`
              : providers.length === 0
                ? html`<div className="kp-empty">연결 가능한 서비스가 없습니다.</div>`
                : html`
                  <${OAuthServiceList}
                    providers=${providers}
                    preferredProvider=${preferredProvider}
                    renderActions=${canMutateOAuth ? (prov: KeeperAttachedProvider) => html`
                      <div className="ap-service-actions">
                        ${prov.provider !== 'github' && html`
                          <button
                            type="button"
                            className="btn-ghost"
                            disabled=${clientDrawer !== null}
                            aria-label=${`${prov.provider_label} 앱 설정`}
                            onClick=${(event: MouseEvent<HTMLButtonElement>) => {
                              oauthFocus.opener.current = event.currentTarget
                              setClientDrawer({
                                provider: prov.provider,
                                providerLabel: prov.provider_label,
                                clientGroup: prov.client_group,
                                account: DEFAULT_ACCOUNT,
                                accountChoices: accountChoicesOf(prov),
                                accountsProblem: prov.apps_problem,
                                ...emptyOAuthClientFields(prov.client_group),
                                callbackUrl: prov.callback_problem
                                  ? null
                                  : (prov.callback_url ?? oauthCallbackUrl),
                                callbackProblem: prov.callback_problem ?? null,
                                setup: prov.client_setup ?? null,
                              })
                            }}
                          >
                            앱 설정
                          </button>
                        `}
                        ${heldUnderAnyAccount(prov)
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
                              ${!hasOtherAccounts(prov) && html`
                                ${prov.accounts.some(entry => entry.loginEndedAt !== undefined) && html`
                                  <button
                                    type="button"
                                    className="btn-primary"
                                    aria-label=${`${prov.provider_label} 다시 로그인`}
                                    onClick=${() => startLogin(prov)}
                                  >
                                    다시 로그인
                                  </button>
                                `}
                                <button
                                  type="button"
                                  className="btn-ghost"
                                  aria-label=${`${prov.provider_label} 도구 갱신`}
                                  onClick=${() => void refreshIdentity(prov)}
                                >
                                  갱신
                                </button>
                                ${canShareOwnLogin(prov, DEFAULT_ACCOUNT) && html`
                                  <button
                                    type="button"
                                    className="btn-ghost"
                                    aria-label=${`${prov.provider_label} 로그인 같이 쓰기`}
                                    onClick=${() => setSharingOwn({ provider: prov.provider, account: DEFAULT_ACCOUNT })}
                                  >
                                    같이 쓰기
                                  </button>
                                `}
                                <button
                                  type="button"
                                  className="kp-btn-danger"
                                  aria-label=${`${prov.provider_label} 연결 해제`}
                                  onClick=${() => void detachIdentity(prov)}
                                >
                                  해제
                                </button>
                              `}
                            `
                          : html`
                              <${OAuthConnectButton} providerLabel=${prov.provider_label} showKeeperLabel=${!!prov.mcp_url}
                                names=${prov.registration_client_names ?? []} apps=${prov.apps}
                                onLogin=${(name?: string) => startLogin(prov, undefined, name)} />
                            `}
                        ${accountFormWord(prov) !== null && html`
                          <button
                            type="button"
                            className="btn-ghost"
                            aria-label=${`${prov.provider_label} ${accountFormWord(prov)}`}
                            aria-expanded=${addingAccountFor === prov.provider}
                            aria-controls=${addingAccountFor === prov.provider ? addAccountFormId : undefined}
                            onClick=${(event: MouseEvent<HTMLButtonElement>) => {
                              addAccountOpener.current = event.currentTarget
                              setAddingAccountFor(addingAccountFor === prov.provider ? null : prov.provider)
                            }}
                          >
                            ${accountFormWord(prov)}
                          </button>
                        `}
                      </div>
                    ` : undefined}
                    renderDetail=${(prov: KeeperAttachedProvider) => html`
                      ${hasOtherAccounts(prov) && html`
                        <${IdentityAccountChips}
                          providerLabel=${prov.provider_label}
                          accounts=${prov.accounts}
                          apps=${prov.apps}
                          appsProblem=${prov.apps_problem}
                          sharedBy=${sharedBy(prov)}
                          actions=${canMutateOAuth
                            ? {
                                busy: accountBusy,
                                onRefresh: (account: string) => void refreshIdentity(prov, account),
                                onDetach: (account: string) => void detachIdentity(prov, account),
                                onLogin: (account: string) => startLogin(prov, account),
                                onShare: (account: string) => offerSharing(prov, account),
                              }
                            : undefined}
                        />
                      `}
                      <${SharedLogins}
                        key=${`${keeperName}:${prov.provider}`}
                        prov=${prov}
                        keeper=${keeperName}
                        canChange=${canMutateOAuth}
                        mayChange=${() => canAdminOperatorKeeper(ownership, authSession.peek())}
                        sharingOwn=${sharingOwn?.provider === prov.provider ? sharingOwn.account : null}
                        onCloseSharingOwn=${() => setSharingOwn(null)}
                        onProblem=${setOauthError}
                        onChanged=${() => void loadProviders()}
                      />
                      ${canMutateOAuth && prov.login_kept_here && ownAccountsOf(prov).length > 0 && html`
                        <${RevokeChoice}
                          providerLabel=${prov.provider_label}
                          limit=${ownAccountsOf(prov).length < heldAccountsOf(prov).length
                            ? '같이 쓰는 로그인에는 적용되지 않습니다. 그 로그인을 지울 때 고르세요.'
                            : undefined}
                          checked=${revokeToo.has(prov.provider)}
                          onChange=${(checked: boolean) => setRevokeToo(current => {
                            const next = new Set(current)
                            if (checked) next.add(prov.provider)
                            else next.delete(prov.provider)
                            return next
                          })}
                        />
                      `}
                      ${canMutateOAuth && canManageWorkspaceContent(session) && prov.provider === 'googledrive' && html`
                        <${GoogleDriveQuotaLines} keeper=${keeperName} accounts=${prov.accounts} />
                      `}
                      ${canMutateOAuth && addingAccountFor === prov.provider && html`
                        <${AddIdentityAccount}
                          id=${addAccountFormId}
                          providerLabel=${prov.provider_label}
                          held=${heldAccountsOf(prov)}
                          heldProblem=${prov.accounts_problem}
                          apps=${prov.apps}
                          appsProblem=${prov.apps_problem}
                          registrationNames=${prov.registration_client_names}
                          sharedBy=${sharedBy(prov)}
                          sharing=${prov.login_kept_here
                            ? { provider: prov.provider, keeper: keeperName, startWith: heldUnderAnyAccount(prov) ? undefined : DEFAULT_ACCOUNT }
                            : undefined}
                          onLogin=${(account: string, name?: string, shareWith?: readonly string[]) => {
                            setAddingAccountFor(null)
                            // The form goes; its button is where the operator was.
                            addAccountOpener.current?.focus()
                            startLogin(prov, account, name, shareWith)
                          }}
                          onCancel=${() => {
                            setAddingAccountFor(null)
                            addAccountOpener.current?.focus()
                          }}
                        />
                      `}
                    `}
                  />
                `}
                `}
          </section>

          <section className="kp-card" aria-label="Keeper 시크릿 환경변수">
            ${!canMutateSecrets
              ? html`
                  <div className="kp-empty" data-testid="keeper-secrets-admin-locked" role="status">
                    Keeper 시크릿 환경변수 관리는 관리자 전용입니다.
                  </div>
                `
              : html`
                  <div className="kp-card-head"><h3>시크릿</h3></div>
                  <p className="kp-roster-sub kp-wrap-text">환경변수로 넣어 줍니다. 저장한 값은 다시 표시되지 않습니다.</p>
                  <div className="kp-secret-fields">
                    <label className="ap-field">
                      <span>이름</span>
                      <input
                        type="text"
                        className="kp-input mono"
                        placeholder="ENV_VAR_NAME"
                        readOnly=${secretBusy}
                        aria-label="시크릿 이름"
                        value=${secretName}
                        onInput=${(e: SyntheticEvent) => setSecretName((e.currentTarget as HTMLInputElement).value)}
                      />
                    </label>
                    <label className="ap-field">
                      <span>값</span>
                      <input
                        type="password"
                        className="kp-input"
                        autoComplete="new-password"
                        readOnly=${secretBusy}
                        aria-label="시크릿 값"
                        value=${secretValue}
                        onInput=${(e: SyntheticEvent) => setSecretValue((e.currentTarget as HTMLInputElement).value)}
                      />
                    </label>
                    <label className="ap-field">
                      <span>쓸 Keeper</span>
                      <select
                        className="kp-input"
                        disabled=${secretBusy}
                        aria-label="시크릿 범위"
                        value=${secretScope}
                        onChange=${(e: SyntheticEvent) => setSecretScope((e.currentTarget as HTMLSelectElement).value as 'keeper' | 'shared')}
                      >
                        <option value="keeper">이 Keeper만</option>
                        <option value="shared">모든 Keeper</option>
                      </select>
                    </label>
                  </div>
                  <div className="kp-lifecycle-bar">
                    <button type="button" className="btn-primary" aria-disabled=${secretBusy} onClick=${() => void changeSecret('set_env')}>
                      ${secretAction === 'set_env' ? '저장 중…' : '시크릿 저장'}
                    </button>
                    <button type="button" className="kp-btn-danger" aria-disabled=${secretBusy} onClick=${() => void changeSecret('delete_env')}>
                      ${secretAction === 'delete_env' ? '삭제 중…' : '시크릿 삭제'}
                    </button>
                  </div>
                  ${secretError && html`<div className="ap-error" role="alert">${secretError}</div>`}
                `}
          </section>
        </section>
      </div>
      `}
    </div>
  `
}
