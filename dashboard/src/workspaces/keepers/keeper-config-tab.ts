/**
 * Keeper Config (`/keepers/:name/config`)
 *
 * - Schema-driven Keeper editor (`/api/v1/config/schema?target=keeper:<name>`, V2Envelope)
 * - `POST /api/v1/config/patch` `dry_run: true` unified diff preview + CAS `expected_sha256` apply
 *   + `409 conflict_cas` handling, in the save bar that the shared settings use too
 *   A field shows where its value came from only when the person acts on it,
 *   and says so when a change to it waits for a server restart.
 * - Secrets (`POST /api/v1/keepers/:k/secrets`) & OAuth Identity Providers (`/api/v1/keepers/oauth/attached-tools`)
 * - The Keeper's active schedules (`KeeperSchedulesCard`), which live in the schedule ledger, not the TOML
 * - The Keeper's Slack guests (`SlackGuestsCard`), for the person who may change the Keeper: the owner of a
 *   Person Keeper, an Admin for an Operator Keeper
 * - The Keeper's own Slack bot, for an Admin (`KeeperSlackBot`)
 */

import { KEEPER_GROUP_COPY, resolveCopy } from '../../lib/copy'
import { canRestoreFocus, deepestActiveElement } from '../../lib/focus-scope'
import { html } from '../../lib/html'
import { preventRepeatedEnter } from '../../lib/keyboard'
import { readFailureMessage } from '../../lib/read-failure'
import { hasOtherAccounts, heldUnderAnyAccount, OAuthServiceList } from '../../components/common/oauth-service-list'
import { DEFAULT_ACCOUNT } from '../../lib/oauth-account'
import { appSetupNeeded } from '../../lib/oauth-provider-apps'
import { emptyOAuthClientFields, OAuthClientForm, OAuthConnectButton, isSameApp, useOAuthFocus, type OAuthClientDraft } from '../../components/common/oauth-client'
import { useCallback, useEffect, useId, useLayoutEffect, useMemo, useRef, useState, type MouseEvent, type SyntheticEvent } from 'react'
import { RefreshButton } from '../../components/primitives/refresh-button'
import { authSession, canAccessMemberWorkspace, canManageWorkspaceContent, currentSessionEpoch, isEpochCurrent, sessionEpoch } from '../../core/auth'
import {
  disconnectKeeperOAuth,
  refreshKeeperIdentityTools,
  setKeeperIdentitySwitch,
  saveKeeperOAuthClient,
  startKeeperGithubFlow,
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
  type ConfigFieldSpec,
  type ConfigPatchChange,
  type ConfigPatchResult,
  type ConfigSchemaData,
} from '../../api/config-schema'
import { keeperSettingsSectionOf, type ResolvedRoute } from '../../routes/router'
import { connectorTimelinePath, keeperToolsPath } from '../../routes/paths'
import { SettingsLink } from '../settings/settings-link'
import { SettingsSaveBar, type EditNotice } from '../settings/settings-save-bar'
import { SaveDock, SavePreview } from '../settings/settings-save-dock'
import { useConfigActionFocus } from '../settings/use-config-action-focus'
import { isMobileViewport, pushShellToast } from '../../shell/shell-state'
import { canAccessKeeperPrivateContent, canAdminOperatorKeeper, isOperatorKeeper, isPersonKeeper, keeperOwnershipKey } from './keeper-access'
import {
  keeperFieldCopy, keeperSettingsCategories, NATIVE_TOOLS_FIELD, NATIVE_WITHOUT_LIMITS, SETTINGS_CARD_TITLE,
} from './keeper-config-copy'
import {
  editKeeperField, followLateSaves, forgetKeeperEdits, keeperEdits, putBackKeeperEdits, settleKeeperEdits, settleLateSave,
  type KeeperEdits,
} from './keeper-config-edits'
import { KeeperConfigSections } from './keeper-config-sections'
import { changedKeeperField, heldToAList, keeperBootProblems, keeperNumberProblem, keeperValue, type KeeperFieldDraft } from './keeper-config-value'
import { KeeperSchemaRefresh } from './keeper-schema-refresh'
import { KeeperMessengerCard } from './keeper-messenger-card'
import { KeeperAllowedHostsCard } from './keeper-allowed-hosts-card'
import { KeeperChatApprovalCard } from './keeper-chat-approval-card'
import { KeeperOrderCard } from './keeper-order-card'
import { toolApprovalModeOf } from './keeper-tool-approval-modes'
import { KeeperSchedulesCard } from './keeper-schedules-card'
import { KeeperSecretsCard } from './keeper-secrets-card'
import { KeeperSlackBot, KeeperSlackCards, KeeperSlackPeople } from './keeper-slack-cards'
import { KeeperWebhooksCard } from './keeper-webhooks-card'
import { GoogleDriveQuotaLines } from './google-drive-quota'
import { AddIdentityAccount, IdentityAccountChips, RevokeChoice, accountChoicesOf, keeperLoginOptions, type AccountDraft } from './keeper-identity-accounts'
import { SharedLogins, canShareOwnLogin, sharedLoginUsedBy, type SharedLoginOutcome } from './keeper-shared-logins'
import { fetchKeeperOAuthAttachedToolsApi } from './keeper-attached-tools-api'
import type {
  KeeperAttachedProvider,
  KeeperOwnership,
} from './types'

// A field used at another time says so on its own row.
const WHEN_A_SAVE_APPLIES = '저장하면 다음 턴부터 적용됩니다'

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
  const canManage = canAccessKeeperPrivateContent(props.ownership, authSession.value)
  return html`
    <div className="kp-scroll-pane" data-keeper-tab="config">
      ${keeperSettingsSectionOf(routeSection) !== 'connections' ? html`
        <section className="kp-card" data-testid="keeper-config-person-notice" role="status">
          <div className="kp-card-head">
            <h3>${resolveCopy(KEEPER_GROUP_COPY.settings)}</h3>
          </div>
          <p className="kp-roster-sub kp-wrap-text">
            개인 Keeper의 설정은 소유자가 <strong>개인 Keeper</strong> 범위에서 관리합니다.
          </p>
        </section>
      ` : html`
        <div className="kp-config-connections">
          <${KeeperSlackCards} route=${props.route} keeperName=${props.keeperName} ownership=${props.ownership}
            canManagePeople=${canManage} routeSection=${routeSection} />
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
  const epoch = sessionEpoch.value
  const ownershipKey = keeperOwnershipKey(ownership)
  const session = authSession.value
  const adminLocked = !canAdminOperatorKeeper(ownership, session)
  const [schema, setSchema] = useState<ConfigSchemaData | null>(null)
  const [showKeys, setShowKeys] = useState(false)
  const drafts = keeperEdits(keeperName)
  // What the save bar took out. One press puts it back until the next save.
  const [dropped, setDropped] = useState<KeeperEdits | null>(null)
  const [patchOutcome, setPatchOutcome] = useState<PatchOutcome | null>(null)
  const [failure, setFailure] = useState<ConfigFailure | null>(null)
  const [casConflict, setCasConflict] = useState(false)
  const [activity, setActivity] = useState<'read' | 'preview' | 'apply' | 'readback' | null>(null)
  const reading = activity === 'read' || activity === 'readback'
  const editLocked = reading || activity === 'apply'

  // Secrets & OAuth Identity state
  const [providers, setProviders] = useState<readonly KeeperAttachedProvider[] | null>(null)
  const [oauthCallbackUrl, setOauthCallbackUrl] = useState<string | null>(null)
  const [providerReadError, setProviderReadError] = useState<string | null>(null)
  const [oauthError, setOauthError] = useState<string | null>(null)
  const [activeOAuthFlow, setActiveOAuthFlow] = useState<ActiveKeeperOAuthFlow | null>(null)
  /** The open app forms by service. One service is shown at a time, and another one's form keeps what was typed. */
  const [clientDrafts, setClientDrafts] = useState<ReadonlyMap<string, OAuthClientDraft>>(new Map())
  const setClientDraft = (provider: string, draft: OAuthClientDraft | null) => setClientDrafts(current => {
    const next = new Map(current)
    if (draft === null) next.delete(provider)
    else next.set(provider, draft)
    return next
  })
  const [clientBusy, setClientBusy] = useState(false)
  const nextBusyTokenRef = useRef(0)
  const clientBusyTokenRef = useRef<number | null>(null)
  /** The open forms of new accounts by service, with what was typed once there is something. */
  const [accountForms, setAccountForms] = useState<ReadonlyMap<string, AccountDraft | null>>(new Map())
  const openAccountForm = (provider: string, draft: AccountDraft | null = null) =>
    setAccountForms(current => new Map(current).set(provider, draft))
  const closeAccountForm = (provider: string) => setAccountForms(current => {
    const next = new Map(current)
    next.delete(provider)
    return next
  })
  /** The service shown last, for when the person comes back from another tab. */
  const lastService = useRef<string | undefined>(undefined)
  const addAccountOpener = useRef<HTMLButtonElement | null>(null)
  const addAccountFormId = useId()
  /** The account chip whose refresh or detach is under way. */
  const [accountBusy, setAccountBusy] = useState<string | null>(null)
  const accountBusyTokenRef = useRef<number | null>(null)
  /** Providers with an in-flight default-account or shared-login change. */
  const [providerBusy, setProviderBusy] = useState<ReadonlySet<string>>(() => new Set())
  const providerBusyRef = useRef<Map<string, number>>(new Map())
  const beginProviderBusy = (provider: string): number | null => {
    if (providerBusyRef.current.has(provider)) return null
    const token = ++nextBusyTokenRef.current
    providerBusyRef.current.set(provider, token)
    setProviderBusy(new Set(providerBusyRef.current.keys()))
    return token
  }
  const isProviderTokenCurrent = (provider: string, token: number, targetKeeper: string, startEpoch: number): boolean =>
    mountedRef.current
    && activeKeeperRef.current === targetKeeper
    && isEpochCurrent(startEpoch)
    && canAdminOperatorKeeper(ownership, authSession.peek())
    && providerBusyRef.current.get(provider) === token
  const endProviderBusy = (provider: string, token: number, targetKeeper: string, startEpoch: number) => {
    if (activeKeeperRef.current !== targetKeeper || !isEpochCurrent(startEpoch) || providerBusyRef.current.get(provider) !== token) return
    providerBusyRef.current.delete(provider)
    if (mountedRef.current) setProviderBusy(new Set(providerBusyRef.current.keys()))
  }
  const restoreAddAccountFocus = () => {
    const opener = addAccountOpener.current
    if (!opener?.isConnected) return
    const active = deepestActiveElement()
    const formEl = document.getElementById(addAccountFormId)
    if ((formEl !== null && active !== null && formEl.contains(active))
        || active?.contains(opener) || canRestoreFocus(opener)) {
      opener.focus()
    }
  }
  /** The own login that is being offered to other Keepers. */
  const [sharingOwn, setSharingOwn] = useState<{ readonly provider: string; readonly account: string } | null>(null)
  /** The services whose detach also asks the service to revoke the login. */
  const [revokeToo, setRevokeToo] = useState<ReadonlySet<string>>(new Set())
  const oauthFocus = useOAuthFocus(providers, [...clientDrafts.keys()].join(' '))
  const captureProviderFocus = oauthFocus.capture
  const oauthFlowRef = useRef<KeeperOAuthFlowHandle | null>(null)
  const mountedRef = useRef(true)
  const activeKeeperRef = useRef(keeperName)
  const schemaAbortRef = useRef<AbortController | null>(null)
  const providersAbortRef = useRef<AbortController | null>(null)
  activeKeeperRef.current = keeperName
  const routeSection = props.route.query.section
  const screen = keeperSettingsSectionOf(routeSection)
  // What a save answers is drawn under the settings, so not while another screen of the tab is shown.
  const isDockShown = useRef(screen === null)
  useLayoutEffect(() => { isDockShown.current = screen === null }, [screen])
  // The messengers link to the Slack service when the Keeper is offered it.
  const readsServices = screen === 'services' || screen === 'connections'
  const broughtTo = useRef<string | null>(null)
  // Another address, or the same one after another screen, is asked for anew. The cleanup runs before the groups look.
  useEffect(() => () => { broughtTo.current = null }, [keeperName, routeSection])
  useEffect(() => {
    providerBusyRef.current.clear()
    setProviderBusy(new Set())
    accountBusyTokenRef.current = null
    setAccountBusy(null)
    clientBusyTokenRef.current = null
    setClientBusy(false)
    // What was typed belongs to the session that typed it. An app form holds a secret.
    setClientDrafts(new Map())
    setAccountForms(new Map())
  }, [keeperName, epoch])

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      oauthFlowRef.current?.cancel()
      schemaAbortRef.current?.abort()
      providersAbortRef.current?.abort()
    }
  }, [])

  // The edits stay while the file is read, unless the read was asked for to
  // be rid of them.
  const loadSchema = useCallback(async (purpose: 'read' | 'discard' | 'after-apply' = 'read') => {
    if (adminLocked) return
    const afterApply = purpose === 'after-apply'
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
      if (afterApply) setSchema(null)
      if (schemaRes.error.kind !== 'aborted' && schemaRes.error.kind !== 'epoch_stale') {
        const message = readFailureMessage(schemaRes.error)
        setFailure({ message: afterApply ? `저장한 설정을 다시 읽지 못했습니다. ${message}` : message })
      }
      return
    }
    // Deep links and drafts use the same set the tab draws.
    const categories = keeperSettingsCategories(schemaRes.value.categories)
    setSchema({ ...schemaRes.value, categories })
    settleKeeperEdits(targetKeeper, purpose === 'discard' ? [] : categories.flatMap(({ fields }) => fields))
    if (!afterApply) {
      setPatchOutcome(null)
    }
  }, [keeperName, adminLocked])

  useEffect(() => followLateSaves(keeperName, () => loadSchema('after-apply')), [keeperName, loadSchema])

  const preferredProvider = routeSection === 'oauth' ? props.route.query.provider : undefined
  const oauthHeading = oauthFocus.heading
  useEffect(() => {
    if (routeSection !== 'oauth') return
    if (preferredProvider !== undefined) lastService.current = preferredProvider
    oauthHeading.current?.focus({ preventScroll: true })
    oauthHeading.current?.scrollIntoView?.({ block: 'start' })
  }, [oauthHeading, routeSection, preferredProvider])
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
  const canManagePeople = canAccessKeeperPrivateContent(ownership, session)
  const slackService = canMutateOAuth && canManageWorkspaceContent(session)
    ? providers?.find(p => p.provider === 'slack' && p.login_kept_here)
    : undefined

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

  const offerSharing = (prov: KeeperAttachedProvider, account: string): (() => void) | null =>
    canShareOwnLogin(prov, account) ? () => setSharingOwn({ provider: prov.provider, account }) : null

  const runSharedLoginChange = async (provider: string, send: () => Promise<SharedLoginOutcome>) => {
    if (!canAdminOperatorKeeper(ownership, authSession.peek())) return
    const startEpoch = currentSessionEpoch()
    const token = beginProviderBusy(provider)
    if (token === null) return
    const submittedOwn = sharingOwn
    try {
      const outcome = await send()
      if (!isProviderTokenCurrent(provider, token, keeperName, startEpoch)) return
      if (outcome.close === 'own') {
        setSharingOwn(current => current === submittedOwn ? null : current)
      }
      if (outcome.toast !== undefined) pushShellToast(outcome.toast, 'success')
      setOauthError(outcome.problem)
      void loadProviders()
      return outcome
    } finally {
      endProviderBusy(provider, token, keeperName, startEpoch)
    }
  }

  // A failure stays while another service is opened, so it names what failed.
  const failureOf = (prov: KeeperAttachedProvider, account: string | undefined, message: string) =>
    `${accountLabel(prov, account)}: ${message}`

  const refreshIdentity = async (prov: KeeperAttachedProvider, account?: string) => {
    const cur = authSession.peek()
    if (!canAdminOperatorKeeper(ownership, cur)) return
    const targetKeeper = keeperName
    let token: number
    if (account === undefined) {
      const started = beginProviderBusy(prov.provider)
      if (started === null) return
      token = started
    } else {
      if (accountBusyTokenRef.current !== null) return
      token = ++nextBusyTokenRef.current
      accountBusyTokenRef.current = token
      setAccountBusy(account)
    }
    const startEpoch = currentSessionEpoch()
    try {
      const res = await refreshKeeperIdentityTools(targetKeeper, prov.provider, account)
      // Another Keeper's request (or an earlier A→B→A visit) finishing is not this one's to clear.
      const stillCurrent = account === undefined
        ? isProviderTokenCurrent(prov.provider, token, targetKeeper, startEpoch)
        : mountedRef.current
          && activeKeeperRef.current === targetKeeper
          && isEpochCurrent(startEpoch)
          && canAdminOperatorKeeper(ownership, authSession.peek())
          && accountBusyTokenRef.current === token
      if (!stillCurrent) return
      if (res.ok) {
        setOauthError(null)
        pushShellToast(`${accountLabel(prov, account)} 도구 목록 갱신`, 'success')
      } else {
        setOauthError(failureOf(prov, account, res.error.message))
      }
      void loadProviders()
    } finally {
      if (account === undefined) endProviderBusy(prov.provider, token, targetKeeper, startEpoch)
      else if (activeKeeperRef.current === targetKeeper && isEpochCurrent(startEpoch) && accountBusyTokenRef.current === token) {
        accountBusyTokenRef.current = null
        if (mountedRef.current) setAccountBusy(null)
      }
    }
  }

  const detachIdentity = async (prov: KeeperAttachedProvider, account?: string) => {
    const cur = authSession.peek()
    if (!canAdminOperatorKeeper(ownership, cur)) return
    const targetKeeper = keeperName
    let token: number
    if (account === undefined) {
      const started = beginProviderBusy(prov.provider)
      if (started === null) return
      token = started
    } else {
      if (accountBusyTokenRef.current !== null) return
      token = ++nextBusyTokenRef.current
      accountBusyTokenRef.current = token
      setAccountBusy(account)
    }
    const startEpoch = currentSessionEpoch()
    try {
      // A revocation would end a shared login for the others, so the choice is not about it; the card says so.
      const chosen = revokeToo.has(prov.provider)
      const revoke = chosen && sharedLoginUsedBy(prov, targetKeeper, account ?? DEFAULT_ACCOUNT) === null
      const res = await disconnectKeeperOAuth(targetKeeper, prov.provider, account, revoke)
      const stillCurrent = account === undefined
        ? isProviderTokenCurrent(prov.provider, token, targetKeeper, startEpoch)
        : mountedRef.current
          && activeKeeperRef.current === targetKeeper
          && isEpochCurrent(startEpoch)
          && canAdminOperatorKeeper(ownership, authSession.peek())
          && accountBusyTokenRef.current === token
      if (!stillCurrent) return
      if (res.ok) {
        // The screen may be behind: a login it took for a shared one can be this Keeper's own by now.
        const { revocation, leftSharedLogin, receiptRecorded, registrationReset } = res.value
        const stillGood = revoke || (chosen && !leftSharedLogin) ? whyNotRevoked(revocation) : null
        const issues: string[] = []
        if (stillGood !== null) {
          issues.push(`서비스에서 폐기되지 않았습니다. 서비스의 계정 설정에서 끊으세요. (${stillGood})`)
        } else if (!revoke && revocation.kind !== 'not_asked') {
          issues.push('서비스에 폐기를 요청하지 않았습니다. 서비스의 로그인 상태를 확인하세요.')
        } else if (revoke && leftSharedLogin) {
          issues.push('공유 로그인에 대한 폐기 결과가 일치하지 않습니다. 서비스의 로그인 상태를 확인하세요.')
        }
        if (!receiptRecorded) issues.push('해제 기록 저장을 확인하지 못했습니다.')
        if (!registrationReset) issues.push('서비스 등록 정보 초기화를 확인하지 못했습니다.')
        if (issues.length === 0) {
          setOauthError(null)
          pushShellToast(`${accountLabel(prov, account)} ${revoke ? '연결 해제하고 폐기함' : '연결 해제됨'}`, 'success')
        } else {
          setOauthError(`${accountLabel(prov, account)} 연결은 해제했습니다. ${issues.join(' ')}`)
        }
      } else {
        setOauthError(failureOf(prov, account, res.error.message))
      }
      void loadProviders()
    } finally {
      if (account === undefined) endProviderBusy(prov.provider, token, targetKeeper, startEpoch)
      else if (activeKeeperRef.current === targetKeeper && isEpochCurrent(startEpoch) && accountBusyTokenRef.current === token) {
        accountBusyTokenRef.current = null
        if (mountedRef.current) setAccountBusy(null)
      }
    }
  }

  const openClient = (prov: KeeperAttachedProvider, opener: HTMLButtonElement | null, account = DEFAULT_ACCOUNT) => {
    if (clientBusy || clientDrafts.has(prov.provider)) return
    oauthFocus.enter(opener)
    setClientDraft(prov.provider, {
      provider: prov.provider,
      providerLabel: prov.provider_label,
      clientGroup: prov.client_group,
      requirement: prov.app_requirement,
      apps: prov.apps,
      account,
      accountChoices: accountChoicesOf(prov),
      accountsProblem: prov.apps_problem,
      ...emptyOAuthClientFields(),
      callbackUrl: prov.callback_problem ? null : (prov.callback_url ?? oauthCallbackUrl),
      callbackProblem: prov.callback_problem ?? null,
      setup: prov.client_setup ?? null,
    })
  }

  const connectGithub = (prov: KeeperAttachedProvider, source: 'existing' | 'device') => {
    if (prov.gh_hostname === undefined || !canAdminOperatorKeeper(ownership, authSession.peek())) return
    oauthFlowRef.current?.cancel()
    setOauthError(null)
    oauthFlowRef.current = startKeeperGithubFlow({
      source, keeper: keeperName, provider: prov.provider, hostname: prov.gh_hostname,
      providerLabel: prov.provider_label,
      onUpdate: setActiveOAuthFlow,
      onSettled: (ok) => { if (ok) void loadProviders() },
    })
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
    // Named accounts and expired logins can reach this point without the default connect button.
    const setup = appSetupNeeded(prov, account)
    if (setup) {
      setOauthError(`${accountLabel(prov, account)} 로그인에 쓰는 ${setup.account} 앱 설정을 확인하세요.`)
      openClient(prov, document.activeElement instanceof HTMLButtonElement ? document.activeElement : null, setup.account)
      return
    }
    if (prov.gh_hostname !== undefined) return connectGithub(prov, 'device')
    oauthFlowRef.current?.cancel()
    setOauthError(null)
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
    setPatchOutcome(null)
    setFailure(null)
    setCasConflict(false)
    setProviders(null)
    providerBusyRef.current.clear()
    setProviderBusy(new Set())
    clientBusyTokenRef.current = null
    setClientBusy(false)
    setAccountForms(new Map())
    setSharingOwn(null)
    accountBusyTokenRef.current = null
    setAccountBusy(null)
    setOauthCallbackUrl(null)
    setProviderReadError(null)
    setOauthError(null)
    setActiveOAuthFlow(null)
    setClientDrafts(new Map())
    if (!adminLocked) void loadSchema()
    return () => {
      schemaAbortRef.current?.abort()
    }
  }, [loadSchema, adminLocked])

  useEffect(() => {
    if (!readsServices || !canReadOAuth) return
    void loadProviders()
    return () => {
      providersAbortRef.current?.abort()
    }
  }, [readsServices, canReadOAuth, loadProviders])

  const allFields = useMemo(
    () => (schema ? schema.categories.flatMap((c) => c.fields) : []),
    [schema],
  )

  const { editedCount, pendingChanges, problems, overwritten } = useMemo(() => {
    const out: ConfigPatchChange[] = []
    let editedCount = 0
    // The settings that hold another value now than when their edit began.
    const overwritten: EditNotice[] = []
    const problems = keeperBootProblems(allFields, drafts)
    for (const field of allFields) {
      const draft = drafts[field.full_key]
      if (!draft || !changedKeeperField(field, draft)) continue
      editedCount += 1
      if (draft.from !== keeperValue(field)) overwritten.push({
        key: field.full_key,
        name: keeperFieldCopy(field).label,
        text: '고치는 사이 파일의 값이 바뀌었습니다. 저장하면 여기 적은 값으로 바뀝니다.',
      })
      const change = patchOpForField(field, draft.text, draft.remove, ',')
      if (!change) {
        problems.push({ field, message: field.kind.type === 'integer' ? '정수를 입력하세요.' : '입력한 값을 확인하세요.' })
        continue
      }
      const message = typeof change.value === 'number' ? keeperNumberProblem(field.kind, change.value) : null
      if (message) problems.push({ field, message })
      else out.push(change)
    }
    return { editedCount, pendingChanges: out, problems, overwritten }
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

  const preview = patchResult?.applied === false ? patchResult : null

  const configError = !failure?.sent || failure.sent === pendingChanges ? failure?.message ?? null : null

  const { rememberSubmitter, resultRef, errorRef } = useConfigActionFocus(activity !== null)
  const previewId = useId()

  const runPatch = async (dryRun: boolean, event: MouseEvent<HTMLButtonElement>) => {
    if (adminLocked || !schema || !canSubmit) return
    rememberSubmitter(event)
    const sent = pendingChanges
    const written = drafts
    const targetKeeper = keeperName
    const startEpoch = currentSessionEpoch()
    setActivity(dryRun ? 'preview' : 'apply')
    if (!dryRun) setDropped(null)
    // The receipt of the save before this one would read as the answer to it.
    setPatchOutcome((last) => last?.result.applied ? null : last)
    setFailure(null)
    setCasConflict(false)
    const res = await postConfigPatchApi({
      target: `keeper:${targetKeeper}`,
      expectedSha256: schema.file_sha256,
      dryRun,
      changes: sent,
    })
    const latestSession = authSession.peek()
    if (!isEpochCurrent(startEpoch)) return
    if (!canAdminOperatorKeeper(ownership, latestSession)) {
      // A transient CSRF/session read failure sets `unavailable` without bumping
      // `sessionEpoch` (`core/auth.ts`), hiding `SaveDock` via `adminLocked`. Keep
      // the save-failed toast visible while still suppressing genuine permission loss.
      if (latestSession.kind === 'unavailable' && !dryRun && !res.ok) {
        pushShellToast(`${targetKeeper} 설정을 저장하지 못했습니다: ${res.error.message}`, 'error')
      }
      return
    }
    const isStillHere = mountedRef.current && activeKeeperRef.current === targetKeeper
    if (!dryRun && !res.ok && !(isStillHere && isDockShown.current)) {
      pushShellToast(`${targetKeeper} 설정을 저장하지 못했습니다: ${res.error.message}`, 'error')
    }
    if (!isStillHere) {
      if (!dryRun && res.ok) void settleLateSave(targetKeeper, written)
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
      await loadSchema('after-apply')
      // Until the file is read again, they are what it says.
      forgetKeeperEdits(targetKeeper, written)
      if (mountedRef.current && activeKeeperRef.current === targetKeeper && isEpochCurrent(startEpoch)) {
        props.onMutated()
      }
    }
  }

  const dropEdits = (edits: KeeperEdits) => {
    setDropped((before) => ({ ...before, ...edits }))
    forgetKeeperEdits(keeperName, edits)
  }

  return html`
    <div className="kp-scroll-pane" data-keeper-tab="config">
      ${screen === null && html`
      ${!adminLocked && html`<${KeeperOrderCard} key=${`order-${keeperName}`} keeperName=${keeperName} />`}
      <section className="kp-card kp-config-card" aria-label=${resolveCopy(SETTINGS_CARD_TITLE)}>
        <div className="kp-card-head">
          <h3
            title=${schema?.file_sha256 ? `리비전 ${schema.file_sha256.slice(0, 8)} (sha256: ${schema.file_sha256})` : undefined}
            data-revision=${schema?.file_sha256 ? schema.file_sha256.slice(0, 8) : undefined}
          >
            ${resolveCopy(SETTINGS_CARD_TITLE)}
          </h3>
          ${!adminLocked && html`
            <fieldset className="kp-pill-row" disabled=${activity === 'apply' || activity === 'preview'}>
              <button type="button" className="btn-ghost btn-compact" data-testid="keeper-config-show-keys" aria-pressed=${showKeys ? 'true' : 'false'}
                title="각 설정이 이 Keeper의 설정 파일에 적히는 이름을 함께 보여 줍니다." onClick=${() => setShowKeys((on) => !on)}>설정 파일의 키 이름 보기</button>
              ${isMobileViewport.value && html`<${SettingsLink} page="keepers" className="btn-ghost btn-compact" />`}
              <${KeeperSchemaRefresh}
                hasEdits=${/* Without the file there is no editor on screen, and a read brings the edits back. */ schema !== null && Object.keys(drafts).length > 0}
                reading=${reading}
                onRead=${() => loadSchema(activity === 'readback' || (schema === null && patchResult?.applied === true) ? 'after-apply' : 'read')}
                onDiscard=${() => loadSchema('discard')}
              />
            </fieldset>
          `}
        </div>

        ${adminLocked && html`
          <div className="kp-empty" data-testid="keeper-config-admin-locked" role="status">
            관리자만 Keeper 설정을 보고 변경할 수 있습니다.
          </div>
        `}

        ${!adminLocked && schema && html`
          <${KeeperConfigSections}
            categories=${schema.categories}
            askedFor=${resolveSectionCategoryId(schema.categories, routeSection)}
            broughtTo=${broughtTo}
            drafts=${drafts}
            problems=${problems}
            showKeys=${showKeys}
            asksInChat=${toolApprovalModeOf(keeperName) === 'auto'}
            disabled=${editLocked}
            onEdit=${(field: ConfigFieldSpec, value: KeeperFieldDraft) => {
              if (!editLocked) editKeeperField(keeperName, field, value)
            }}
          />
        `}

        ${!adminLocked && html`
          <${SaveDock}
            isStale=${casConflict}
            onReadAgain=${() => void loadSchema()}
            error=${casConflict ? null : configError}
            saved=${patchResult?.applied ? patchResult : null}
            previewWarnings=${preview?.validation_warnings ?? []}
            onCloseSaved=${() => setPatchOutcome(null)}
            errorRef=${errorRef}
            resultRef=${resultRef}
          >
            ${preview && html`<${SavePreview} id=${previewId} result=${preview} resultRef=${resultRef} />`}
            <${SettingsSaveBar}
              count=${/* Saved already, while the file is read again. */ activity === 'readback' ? 0 : editedCount}
              resting=${allFields.some((field) => field.writable) ? `${WHEN_A_SAVE_APPLIES}.` : null}
              applies=${problems.length > 0 ? null : WHEN_A_SAVE_APPLIES}
              notices=${overwritten}
              onDrop=${(key: string) => dropEdits({ [key]: drafts[key]! })}
              busy=${activity === 'preview' ? 'preview' : activity === 'apply' || activity === 'readback' ? 'apply' : null}
              blocked=${!canSubmit}
              previewId=${preview ? previewId : null}
              onDiscard=${() => dropEdits(drafts)}
              onPutBack=${dropped && (() => {
                putBackKeeperEdits(keeperName, dropped)
                if (schema) settleKeeperEdits(keeperName, allFields)
                setDropped(null)
              })}
              onPreview=${(event: MouseEvent<HTMLButtonElement>) => {
                if (preview) setPatchOutcome(null)
                else void runPatch(true, event)
              }}
              onSave=${(event: MouseEvent<HTMLButtonElement>) => void runPatch(false, event)}
            />
          <//>
        `}
      </section>
      ${!adminLocked && (heldToAList(allFields, drafts) || heldToAList(allFields, {})) && html`
        <${KeeperAllowedHostsCard} key=${`hosts-${keeperName}`} keeperName=${keeperName} />
      `}
      ${!adminLocked && schema && html`
        <${KeeperChatApprovalCard}
          key=${`approval-${keeperName}`} keeperName=${keeperName}
          clientToolsUnlimited=${allFields.some((field) => field.full_key === NATIVE_TOOLS_FIELD && field.current_value === NATIVE_WITHOUT_LIMITS)}
        />
      `}
      <${KeeperSchedulesCard} key=${keeperName} keeperName=${keeperName} />
      `}

      ${screen === 'connections' && html`
        <div className=${canManagePeople ? 'kp-grid-2 kp-config-connections' : 'kp-config-connections'}>
          <div className="kp-connect-side">
            ${canReadOAuth && html`
              <${KeeperMessengerCard}
                keeperName=${keeperName}
                slackBot=${adminLocked ? null : html`
                  <${KeeperSlackBot} keeperName=${keeperName} canManagePeople=${canManagePeople} routeSection=${routeSection}
                    servicePath=${slackService && keeperToolsPath(keeperName, slackService.provider)} />
                `}
              />
            `}
            <${KeeperWebhooksCard} key=${keeperName} keeperName=${keeperName} canManage=${canManagePeople} />
          </div>
          ${canManagePeople && html`<${KeeperSlackPeople} route=${props.route} keeperName=${keeperName} ownership=${ownership} />`}
        </div>
      `}

      ${screen === 'services' && html`
        <section className="kp-config-connections kp-services" aria-label="서비스 로그인" data-testid="keeper-service-logins">
          <div className="kp-card-head">
            <h3 ref=${oauthFocus.heading} tabIndex=${-1}>서비스 로그인</h3>
            ${!adminLocked && html`
              <div className="kp-pill-row">
                ${providers?.some(heldUnderAnyAccount) && html`<a className="btn-ghost"
                  href=${'#' + connectorTimelinePath({ kind: 'services', keeper: keeperName })}>서비스 활동</a>`}
                <a className="btn-ghost"
                  href=${'#' + connectorTimelinePath({ kind: 'tools', keeper: keeperName })}>도구 호출 기록</a>
              </div>
            `}
          </div>
          ${!canReadOAuth
            ? html`
                <div className="kp-empty" data-testid="keeper-oauth-admin-locked" role="status">
                  로그인한 구성원만 연결을 볼 수 있습니다.
                </div>
              `
            : html`
            ${providers && !providers.some(heldUnderAnyAccount) && html`
              <div className="kp-roster-sub">로그인하면 다음 턴부터 이 Keeper가 그 서비스를 도구로 씁니다.</div>
            `}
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
                <${RefreshButton} label="연결 다시 불러오기" onRefresh=${loadProviders} />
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
            ${providers === null
              ? !providerReadError && html`<div className="kp-empty" role="status">연결 확인 중…</div>`
              : providers.length === 0
                ? html`<div className="kp-empty">연결 가능한 서비스가 없습니다.</div>`
                : html`
                  <${OAuthServiceList}
                    providers=${providers}
                    preferredProvider=${preferredProvider}
                    linkRequest=${props.route}
                    lastProvider=${lastService.current}
                    onPick=${(provider: string) => { lastService.current = provider }}
                    renderSwitch=${(prov: KeeperAttachedProvider) => {
                      // Without an answer of whether it is on, the line beside the name says why.
                      const enabled = prov.enabled
                      if (!canMutateOAuth || !heldUnderAnyAccount(prov) || prov.switch_problem !== undefined
                        || typeof enabled !== 'boolean') return null
                      const isProvBusy = providerBusy.has(prov.provider)
                      return html`
                        <button
                          type="button"
                          role="switch"
                          className="ap-switch"
                          aria-checked=${enabled}
                          aria-disabled=${isProvBusy}
                          aria-busy=${isProvBusy}
                          aria-label=${`${prov.provider_label} 사용`}
                          onClick=${async () => {
                            const cur = authSession.peek()
                            if (!canAdminOperatorKeeper(ownership, cur)) return
                            const targetKeeper = keeperName
                            const token = beginProviderBusy(prov.provider)
                            if (token === null) return
                            const startEpoch = currentSessionEpoch()
                            const next = !enabled
                            try {
                              const res = await setKeeperIdentitySwitch(targetKeeper, prov.provider, next)
                              if (!isProviderTokenCurrent(prov.provider, token, targetKeeper, startEpoch)) return
                              if (res.ok) {
                                setOauthError(null)
                                pushShellToast(`${prov.provider_label} ${next ? '활성화' : '비활성화'}`, 'success')
                              } else {
                                setOauthError(failureOf(prov, undefined, res.error.message))
                              }
                              void loadProviders()
                            } finally {
                              endProviderBusy(prov.provider, token, targetKeeper, startEpoch)
                            }
                          }}
                        >
                          ${enabled ? '켜짐' : '꺼짐'}
                        </button>
                      `
                    }}
                    renderActions=${canMutateOAuth ? (prov: KeeperAttachedProvider) => {
                      const { held, setup, readied, editAccount, promptSetup, consentNeeded, form } = keeperLoginOptions(prov)
                      const accountAction = form?.label
                      const loginInProgress = activeOAuthFlow?.provider === prov.provider
                        && activeOAuthFlow.phase !== 'completed' && activeOAuthFlow.phase !== 'failed'
                      const isProvBusy = providerBusy.has(prov.provider)
                      // A login that is alone needs no row of its own: what is done with it stands here.
                      const soleLogin = held && !hasOtherAccounts(prov)
                      const clientLocked = clientBusy || clientDrafts.has(prov.provider)
                      return html`
                      <div className="ap-service-actions">
                        ${soleLogin && prov.accounts.some(entry => entry.loginEndedAt !== undefined) && html`
                          <button
                            type="button"
                            className="btn-primary"
                            aria-label=${`${prov.provider_label} 다시 로그인`}
                            onClick=${() => startLogin(prov)}
                          >
                            다시 로그인
                          </button>
                        `}
                        ${prov.login_kept_here && html`
                          ${consentNeeded && html`
                            <span className="ap-service-note">기본 앱 저장됨 · 사용자 동의 필요</span>
                          `}
                          ${readied.map(account => html`
                            <button key=${account} type="button" className="btn-primary"
                              aria-label=${`${prov.provider_label} ${account} 계정으로 Keeper 연결`}
                              disabled=${clientLocked}
                              onClick=${() => startLogin(prov, account)}>
                              ${account} 계정으로 Keeper 연결
                            </button>
                          `)}
                          ${promptSetup && html`<span className="ap-service-note">
                            ${setup?.state === 'problem' ? '기본 앱 설정을 확인하세요.' : '기본 계정으로 연결하려면 먼저 앱을 등록하세요.'}
                          </span>`}
                        `}
                        ${!held && (prov.gh_hostname !== undefined ? html`
                          <button type="button" className="btn-primary"
                            aria-label=${`${prov.provider_label} 기존 로그인으로 연결`}
                            disabled=${loginInProgress}
                            onClick=${() => connectGithub(prov, 'existing')}>
                            기존 로그인으로 연결
                          </button>
                          <button type="button" className="btn-ghost"
                            aria-label=${`${prov.provider_label} 새 기기 로그인`}
                            disabled=${loginInProgress}
                            onClick=${() => connectGithub(prov, 'device')}>
                            새 기기 로그인
                          </button>
                          <span className="ap-service-note">
                            같은 계정으로 기기 승인을 반복하면 다른 Keeper의 로그인이 취소될 수 있습니다.
                            전용 토큰은 터미널에서 <code>masc keeper-github set-token --keeper ${keeperName}</code>으로 등록하세요.
                          </span>
                        ` : !setup && html`
                          <${OAuthConnectButton} providerLabel=${prov.provider_label} showKeeperLabel=${!!prov.mcp_url}
                            names=${prov.registration_client_names ?? []} apps=${prov.apps}
                            onLogin=${(name?: string) => startLogin(prov, undefined, name)} />
                        `)}
                        ${accountAction && html`
                          <button
                            ref=${addAccountOpener}
                            type="button"
                            className="btn-ghost"
                            aria-label=${`${prov.provider_label} ${accountAction}`}
                            aria-expanded=${accountForms.has(prov.provider)}
                            aria-controls=${accountForms.has(prov.provider) ? addAccountFormId : undefined}
                            onClick=${() => {
                              if (accountForms.has(prov.provider)) closeAccountForm(prov.provider)
                              else openAccountForm(prov.provider)
                            }}
                          >
                            ${accountAction}
                          </button>
                        `}
                        ${soleLogin && canShareOwnLogin(prov, DEFAULT_ACCOUNT) && html`
                          <button
                            type="button"
                            className="btn-ghost"
                            aria-label=${`${prov.provider_label} 로그인 같이 쓰기`}
                            onClick=${() => setSharingOwn({ provider: prov.provider, account: DEFAULT_ACCOUNT })}
                          >
                            같이 쓰기
                          </button>
                        `}
                        ${soleLogin && html`
                          <button
                            type="button"
                            className="btn-ghost"
                            aria-disabled=${isProvBusy}
                            aria-busy=${isProvBusy}
                            aria-label=${`${prov.provider_label} 도구 갱신`}
                            onClick=${() => void refreshIdentity(prov)}
                          >
                            갱신
                          </button>
                        `}
                        ${prov.login_kept_here && html`
                          <button
                            ref=${oauthFocus.formButton}
                            type="button"
                            className=${promptSetup ? 'btn-primary' : 'btn-ghost'}
                            disabled=${clientLocked}
                            aria-label=${`${prov.provider_label} 앱 설정`}
                            onClick=${(event: MouseEvent<HTMLButtonElement>) => openClient(prov, event.currentTarget, editAccount)}
                          >
                            앱 설정
                          </button>
                        `}
                        ${held && html`
                          <a className="btn-ghost"
                            href=${'#' + connectorTimelinePath({ kind: 'service', service: prov.provider, keeper: keeperName })}
                            aria-label=${`${prov.provider_label} 활동 보기`}>활동 보기</a>
                        `}
                        ${soleLogin && html`
                          <button
                            type="button"
                            className="kp-btn-danger"
                            aria-disabled=${isProvBusy}
                            aria-busy=${isProvBusy}
                            aria-label=${`${prov.provider_label} 연결 해제`}
                            onKeyDown=${preventRepeatedEnter}
                            onClick=${() => void detachIdentity(prov)}
                          >
                            해제
                          </button>
                        `}
                      </div>
                    `
                    } : undefined}
                    renderDetail=${(prov: KeeperAttachedProvider) => {
                      const clientDraft = clientDrafts.get(prov.provider)
                      return html`
                      ${canMutateOAuth && clientDraft && html`
                        <${OAuthClientForm}
                          draft=${clientDraft}
                          busy=${clientBusy}
                          focus=${oauthFocus}
                          onClose=${() => setClientDraft(prov.provider, null)}
                          onEdit=${(draft: OAuthClientDraft) => setClientDraft(prov.provider, draft)}
                          onSubmit=${async (ev: SyntheticEvent) => {
                            ev.preventDefault()
                            const cur = authSession.peek()
                            if (!canAdminOperatorKeeper(ownership, cur) || clientBusyTokenRef.current !== null || !clientDraft.clientId.trim()) return
                            const targetKeeper = keeperName
                            const startEpoch = currentSessionEpoch()
                            const submittedLabel = clientDraft.providerLabel
                            const token = ++nextBusyTokenRef.current
                            clientBusyTokenRef.current = token
                            setClientBusy(true)
                            try {
                              const res = await saveKeeperOAuthClient({
                                provider: clientDraft.provider,
                                account: clientDraft.account,
                                clientId: clientDraft.clientId,
                                clientSecret: clientDraft.clientSecret,
                                scopes: clientDraft.scopes,
                              })
                              if (
                                !mountedRef.current
                                || activeKeeperRef.current !== targetKeeper
                                || !isEpochCurrent(startEpoch)
                                || !canAdminOperatorKeeper(ownership, authSession.peek())
                                || clientBusyTokenRef.current !== token
                              ) return
                              if (!res.ok) {
                                setOauthError(`${submittedLabel} 앱 등록 실패: ${res.error.message}`)
                                return
                              }
                              setOauthError(null)
                              pushShellToast(`${submittedLabel} OAuth 앱 등록 완료`, 'success')
                              oauthFocus.restoreAfterSave()
                              // Services of a group share the app. Another one's form would put back what was there before.
                              setClientDrafts(current => new Map([...current].filter(([, open]) => !isSameApp(open, clientDraft))))
                              void loadProviders()
                            } finally {
                              if (activeKeeperRef.current === targetKeeper && isEpochCurrent(startEpoch) && clientBusyTokenRef.current === token) {
                                clientBusyTokenRef.current = null
                                if (mountedRef.current) setClientBusy(false)
                              }
                            }
                          }}
                        />
                      `}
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
                        busy=${providerBusy.has(prov.provider)}
                        runChange=${(send: () => Promise<SharedLoginOutcome>) => runSharedLoginChange(prov.provider, send)}
                        sharingOwn=${sharingOwn?.provider === prov.provider ? sharingOwn.account : null}
                        onCloseSharingOwn=${() => setSharingOwn(null)}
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
                      ${canMutateOAuth && accountForms.has(prov.provider) && html`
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
                            ? { provider: prov.provider, keeper: keeperName, startWith: keeperLoginOptions(prov).form?.startWith }
                            : undefined}
                          draft=${accountForms.get(prov.provider) ?? undefined}
                          onDraft=${(draft: AccountDraft) => openAccountForm(prov.provider, draft)}
                          onLogin=${(account: string, name?: string, shareWith?: readonly string[]) => {
                            closeAccountForm(prov.provider)
                            // The form goes; its button is where the operator was.
                            restoreAddAccountFocus()
                            startLogin(prov, account, name, shareWith)
                          }}
                          onCancel=${() => {
                            closeAccountForm(prov.provider)
                            restoreAddAccountFocus()
                          }}
                        />
                      `}
                    `
                    }}
                  />
                `}
          `}
        </section>
      `}

      ${screen === 'secrets' && html`
        <div className="kp-config-connections">
          <section className="kp-card" aria-label="Keeper 시크릿 환경변수">
            ${!canMutateSecrets
              ? html`
                  <div className="kp-empty" data-testid="keeper-secrets-admin-locked" role="status">
                    Keeper 시크릿 환경변수 관리는 관리자 전용입니다.
                  </div>
                `
              : html`<${KeeperSecretsCard} key=${keeperName} keeperName=${keeperName} mayChange=${() => canAdminOperatorKeeper(ownership, authSession.peek())} />`}
          </section>
        </div>
      `}
    </div>
  `
}
