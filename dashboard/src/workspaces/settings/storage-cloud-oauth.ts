import { useCallback, useEffect, useMemo, useRef, useState, type ChangeEvent, type FormEvent } from 'react'
import { Cloud, ExternalLink, KeyRound, Link2, Plus } from 'lucide-react'
import { copyToClipboard } from '../../components/common/copyable-code'
import { OAuthClientSetupGuide, setupShowsCallback } from '../../components/common/oauth-client'
import { DEFAULT_GET_TIMEOUT_MS } from '../../config/constants'
import {
  apiGet,
  authSession,
  canManageWorkspaceContent,
  currentSessionEpoch,
  disconnectKeeperOAuth,
  isEpochCurrent,
  keeperIdentityChanges,
  saveKeeperOAuthClient,
  sessionEpoch,
  setKeeperIdentitySwitch,
  startKeeperOAuthPopupFlow,
  type ActiveKeeperOAuthFlow,
  type KeeperOAuthFlowHandle,
} from '../../core'
import { html } from '../../lib/html'
import { decodeOAuthClientSetup, type OAuthClientSetup } from '../../lib/oauth-client-setup'
import { isRecord } from '../../lib/type-guards'
import { GoogleDriveRoutes, type GoogleDriveFolder } from './storage-google-drive-routes'
import {
  decodeGoogleDriveQuota,
  decodeGoogleWorkspaceSuiteRows,
  GoogleDriveQuotaMeter,
  GoogleWorkspaceSuiteStrip,
  validateSecondaryAccountName,
  type GoogleDriveQuotaState,
  type GoogleWorkspaceServiceRow,
} from './storage-google-drive-quota'
import { keeperToolsPath } from '../../routes/paths'
import { DEFAULT_ACCOUNT } from '../../lib/oauth-account'

const CLOUD_DRIVE_ORDER = ['googledrive', 'dropbox', 'box'] as const
type CloudDriveProviderId = (typeof CLOUD_DRIVE_ORDER)[number]

const CLOUD_DRIVE_META: Readonly<Record<CloudDriveProviderId, {
  readonly requiresApp: boolean
  readonly hint: string
}>> = {
  googledrive: {
    requiresApp: true,
    hint: 'Google Drive MCP 도구입니다. 같은 OAuth 앱을 Google 서비스 8개가 같이 쓰고, 로그인은 서비스마다 따로 합니다.',
  },
  dropbox: {
    requiresApp: false,
    hint: '데스크톱 동기화 앱 없이 버튼 한 번으로 브라우저 OAuth 로그인 후 Dropbox 파일에 접근합니다.',
  },
  box: {
    requiresApp: true,
    hint: 'Box 공식 원격 MCP · 최초 1회 OAuth 앱을 등록한 뒤 브라우저 로그인으로 연결합니다.',
  },
}

type AppState =
  | { readonly kind: 'on_file' }
  | { readonly kind: 'none' }
  | { readonly kind: 'problem'; readonly problem: string }
  | { readonly kind: 'unknown' }

interface FiledAppEntry {
  readonly account: string
  readonly appState: AppState
}

interface CloudOAuthRow {
  readonly id: CloudDriveProviderId
  readonly label: string
  readonly attached: boolean
  readonly enabled: boolean | null
  readonly toolCount: number
  readonly alsoOn: readonly string[]
  readonly appState: AppState
  readonly filedApps: readonly FiledAppEntry[]
  readonly appsProblem: string | null
  /** Where to make the app and what that page will not say, when the provider declares it. */
  readonly clientSetup: OAuthClientSetup | null
  readonly callbackUrl: string | null
  readonly callbackProblem: string | null
  readonly problem: string | null
  readonly switchProblem: string | null
  /**
   * The Keeper's accounts of this service other than `default`. Non-Google cards manage `default` alone;
   * Google Drive supports multi-account quota observation, app filing, and OAuth connect/disconnect here.
   */
  readonly otherAccounts: readonly string[]
  readonly otherAccountProblems: Readonly<Record<string, string>>
  readonly accountsProblem: string | null
}

function isCloudDriveId(id: string): id is CloudDriveProviderId {
  return (CLOUD_DRIVE_ORDER as readonly string[]).includes(id)
}

function asStr(v: unknown): string | null {
  return typeof v === 'string' && v.trim().length > 0 ? v.trim() : null
}

function decodeAppState(raw: unknown): AppState {
  if (!isRecord(raw)) return { kind: 'unknown' }
  if (raw.kind === 'on_file') return { kind: 'on_file' }
  if (raw.kind === 'none') return { kind: 'none' }
  if (raw.kind === 'problem') {
    return { kind: 'problem', problem: asStr(raw.problem) ?? 'OAuth 앱 설정 파일을 읽을 수 없습니다.' }
  }
  return { kind: 'unknown' }
}

function decodeCallback(raw: unknown): { readonly url: string | null; readonly problem: string | null } {
  if (!isRecord(raw)) return { url: null, problem: null }
  return { url: asStr(raw.url), problem: asStr(raw.problem) }
}

function resolveRowCallback(
  item: Record<string, unknown>,
  topCb: { readonly url: string | null; readonly problem: string | null },
): { readonly callbackUrl: string | null; readonly callbackProblem: string | null } {
  // When a row declares its own loopback/https callback object, never fall back
  // to the top-level server callback URL if that row callback has a problem.
  if (isRecord(item.callback)) {
    const rowCb = decodeCallback(item.callback)
    return { callbackUrl: rowCb.url, callbackProblem: rowCb.problem }
  }
  return { callbackUrl: topCb.url, callbackProblem: topCb.problem }
}

function decodeFiledApps(raw: unknown): readonly FiledAppEntry[] {
  if (!Array.isArray(raw)) return []
  const seen = new Set<string>()
  const out: FiledAppEntry[] = []
  for (const entry of raw) {
    if (!isRecord(entry)) continue
    const account = asStr(entry.account)
    if (!account || seen.has(account)) continue
    seen.add(account)
    out.push({ account, appState: decodeAppState(entry.app_state) })
  }
  return out
}

function decodeDeclarationRows(raw: unknown): readonly CloudOAuthRow[] {
  if (!isRecord(raw) || !Array.isArray(raw.providers)) return []
  const topCb = decodeCallback(raw.callback)
  const byId = new Map<CloudDriveProviderId, CloudOAuthRow>()
  for (const item of raw.providers) {
    if (!isRecord(item)) continue
    const id = asStr(item.id)
    if (!id || !isCloudDriveId(id)) continue
    const { callbackUrl, callbackProblem } = resolveRowCallback(item, topCb)
    byId.set(id, {
      id,
      label: asStr(item.label) ?? id,
      attached: false,
      enabled: null,
      toolCount: 0,
      alsoOn: [],
      appState: decodeAppState(item.app_state),
      filedApps: decodeFiledApps(item.apps),
      appsProblem: asStr(item.apps_problem),
      clientSetup: decodeOAuthClientSetup(item.client_setup) ?? null,
      callbackUrl,
      callbackProblem,
      problem: asStr(item.problem),
      switchProblem: null,
      otherAccounts: [],
      otherAccountProblems: {},
      accountsProblem: null,
    })
  }
  return CLOUD_DRIVE_ORDER.map(id => byId.get(id)).filter((r): r is CloudOAuthRow => r !== undefined)
}

function decodeAttachedRows(raw: unknown): readonly CloudOAuthRow[] {
  if (!isRecord(raw) || !Array.isArray(raw.providers)) return []
  const topCb = decodeCallback(raw.callback)
  const byId = new Map<CloudDriveProviderId, CloudOAuthRow>()
  for (const item of raw.providers) {
    if (!isRecord(item)) continue
    const id = asStr(item.provider)
    if (!id || !isCloudDriveId(id)) continue
    const { callbackUrl, callbackProblem } = resolveRowCallback(item, topCb)
    const tools = Array.isArray(item.tools) ? item.tools.filter(x => typeof x === 'string') : []
    const alsoOn = Array.isArray(item.also_on)
      ? item.also_on.filter((x): x is string => typeof x === 'string' && x.trim().length > 0)
      : []
    const otherAccounts: string[] = []
    const otherAccountProblems: Record<string, string> = {}
    if (Array.isArray(item.accounts)) {
      for (const entry of item.accounts) {
        if (!isRecord(entry)) continue
        const name = asStr(entry.account)
        if (!name || name === DEFAULT_ACCOUNT) continue
        if (!otherAccounts.includes(name)) otherAccounts.push(name)
        const entryProblem = asStr(entry.problem)
        if (entryProblem) otherAccountProblems[name] = entryProblem
      }
    }
    byId.set(id, {
      id,
      label: asStr(item.provider_label) ?? id,
      attached: item.attached === true,
      enabled: typeof item.enabled === 'boolean' ? item.enabled : null,
      toolCount: tools.length,
      alsoOn,
      appState: decodeAppState(item.app_state),
      filedApps: decodeFiledApps(item.apps),
      appsProblem: asStr(item.apps_problem),
      clientSetup: decodeOAuthClientSetup(item.client_setup) ?? null,
      callbackUrl,
      callbackProblem,
      problem: asStr(item.problem),
      switchProblem: asStr(item.switch_problem),
      otherAccounts,
      otherAccountProblems,
      accountsProblem: asStr(item.accounts_problem),
    })
  }
  return CLOUD_DRIVE_ORDER.map(id => byId.get(id)).filter((r): r is CloudOAuthRow => r !== undefined)
}

function decodeKeeperNames(raw: unknown): readonly string[] {
  if (!isRecord(raw) || !Array.isArray(raw.keepers)) return []
  const seen = new Set<string>()
  const names: string[] = []
  for (const item of raw.keepers) {
    if (!isRecord(item)) continue
    const name = asStr(item.name)
    if (name && !seen.has(name)) {
      seen.add(name)
      names.push(name)
    }
  }
  return names
}

function canEditApp(row: CloudOAuthRow): boolean {
  return !row.problem && (row.appState.kind === 'none' || row.appState.kind === 'on_file')
}

function canEditSecondaryApp(row: CloudOAuthRow, entry: FiledAppEntry | undefined): boolean {
  if (row.problem || row.appsProblem) return false
  if (entry === undefined) return true
  return entry.appState.kind === 'none' || entry.appState.kind === 'on_file'
}

interface CloudOAuthNotice {
  readonly ok: boolean
  readonly text: string
}

export function StorageCloudOAuth({ googleDriveFolder }: { readonly googleDriveFolder: GoogleDriveFolder }) {
  const allowed = canManageWorkspaceContent(authSession.value)
  const epoch = sessionEpoch.value
  const identitySeq = keeperIdentityChanges.value

  const [keepers, setKeepers] = useState<readonly string[]>([])
  const [selectedKeeper, setSelectedKeeper] = useState<string>('')
  const [rows, setRows] = useState<readonly CloudOAuthRow[] | null>(null)
  const [googleSuite, setGoogleSuite] = useState<readonly GoogleWorkspaceServiceRow[]>([])
  const [driveQuotas, setDriveQuotas] = useState<Readonly<Record<string, GoogleDriveQuotaState>>>({})
  const [quotaRefreshingAccount, setQuotaRefreshingAccount] = useState<string | null>(null)
  const [activeGoogleAccount, setActiveGoogleAccount] = useState<string>(DEFAULT_ACCOUNT)
  const [snapshotSeq, setSnapshotSeq] = useState(0)
  const [loading, setLoading] = useState(false)
  const [notice, setNotice] = useState<CloudOAuthNotice | null>(null)

  const [appEditorId, setAppEditorId] = useState<CloudDriveProviderId | null>(null)
  const [clientId, setClientId] = useState('')
  const [clientSecret, setClientSecret] = useState('')
  const [copyFeedback, setCopyFeedback] = useState<string | null>(null)
  const [addAccountOpen, setAddAccountOpen] = useState(false)
  const [newAccountAlias, setNewAccountAlias] = useState('')
  const [editSecondaryApp, setEditSecondaryApp] = useState(false)
  const [secondaryClientId, setSecondaryClientId] = useState('')
  const [secondaryClientSecret, setSecondaryClientSecret] = useState('')
  const [busyAction, setBusyAction] = useState<string | null>(null)
  const [confirmDisconnectId, setConfirmDisconnectId] = useState<CloudDriveProviderId | null>(null)
  const [confirmDisconnectAccount, setConfirmDisconnectAccount] = useState<string | null>(null)
  const [activeFlow, setActiveFlow] = useState<ActiveKeeperOAuthFlow | null>(null)

  const flowHandleRef = useRef<KeeperOAuthFlowHandle | null>(null)
  const readAbortRef = useRef<AbortController | null>(null)
  const quotaAbortRef = useRef<AbortController | null>(null)
  const quotaRefreshAbortRef = useRef<AbortController | null>(null)
  const pendingRef = useRef(false)
  const pendingGoogleAccountRef = useRef<string | null>(null)
  const selectedKeeperRef = useRef(selectedKeeper)
  selectedKeeperRef.current = selectedKeeper
  const lastIdentitySeqRef = useRef(identitySeq)

  const clearPrimaryAppDraft = useCallback(() => {
    setAppEditorId(null)
    setClientId('')
    setClientSecret('')
    setCopyFeedback(null)
  }, [])

  const clearSecondaryAppDraft = useCallback((closePanel = false) => {
    setEditSecondaryApp(false)
    setSecondaryClientId('')
    setSecondaryClientSecret('')
    setCopyFeedback(null)
    if (closePanel) {
      setAddAccountOpen(false)
      setNewAccountAlias('')
    }
  }, [])

  const stopActiveFlow = useCallback(() => {
    flowHandleRef.current?.cancel()
    flowHandleRef.current = null
  }, [])

  const readSnapshot = useCallback(async (signal: AbortSignal, explicitKeeper?: string) => {
    const startEpoch = currentSessionEpoch()
    const [keepersRes, declRes] = await Promise.all([
      apiGet<unknown>('/api/v1/gate/keepers', { signal, timeoutMs: DEFAULT_GET_TIMEOUT_MS }),
      apiGet<unknown>('/api/v1/keepers/oauth/providers', { signal, timeoutMs: DEFAULT_GET_TIMEOUT_MS }),
    ])
    if (signal.aborted || !isEpochCurrent(startEpoch)) return

    // Never collapse a failed Keeper roster read into an empty roster or
    // declaration-only rows (that would falsely show attached drives as off).
    if (!keepersRes.ok) {
      // Retain the last selection list for navigation only. No cards are usable.
      setRows(null)
      setGoogleSuite([])
      setDriveQuotas({})
      return
    }

    const nextKeepers = decodeKeeperNames(keepersRes.value)
    setKeepers(nextKeepers)

    const currentChoice = explicitKeeper ?? selectedKeeperRef.current
    const targetKeeper = currentChoice !== ''
      ? currentChoice
      : (nextKeepers[0] ?? '')

    if (targetKeeper !== '' && nextKeepers.includes(targetKeeper)) {
      const attachedRes = await apiGet<unknown>(
        `/api/v1/keepers/oauth/attached-tools?keeper=${encodeURIComponent(targetKeeper)}`,
        { signal, timeoutMs: DEFAULT_GET_TIMEOUT_MS },
      )
      if (signal.aborted || !isEpochCurrent(startEpoch)) return
      if (attachedRes.ok) {
        // A failed first load stays hidden. Once selected, the Keeper owns
        // its retry UI even when a subsequent read fails.
        if (currentChoice === '') {
          selectedKeeperRef.current = targetKeeper
          setSelectedKeeper(targetKeeper)
        }
        setRows(decodeAttachedRows(attachedRes.value))
        setGoogleSuite(decodeGoogleWorkspaceSuiteRows(attachedRes.value))
        setSnapshotSeq(seq => seq + 1)
      } else {
        setRows(null)
        setGoogleSuite([])
        setDriveQuotas({})
      }
      return
    }

    if (declRes.ok) {
      setRows(decodeDeclarationRows(declRes.value))
      setGoogleSuite([])
      setDriveQuotas({})
    } else {
      setRows(null)
      setGoogleSuite([])
      setDriveQuotas({})
    }
  }, [])

  const fetchOneDriveQuota = useCallback(async (
    keeperName: string,
    account: string,
    signal: AbortSignal,
    refresh: boolean,
  ): Promise<GoogleDriveQuotaState | null> => {
    const startEpoch = currentSessionEpoch()
    const qs = new URLSearchParams({ keeper: keeperName })
    if (account !== DEFAULT_ACCOUNT) qs.set('account', account)
    if (refresh) qs.set('refresh', '1')
    const res = await apiGet<unknown>(`/api/v1/keepers/oauth/google-drive-quota?${qs.toString()}`, {
      signal,
      timeoutMs: DEFAULT_GET_TIMEOUT_MS,
    })
    if (signal.aborted || !isEpochCurrent(startEpoch)) return null
    if (res.ok) return { kind: 'loaded', quota: decodeGoogleDriveQuota(res.value) }
    return { kind: 'loaded', quota: { kind: 'error', reason: res.error.message } }
  }, [])

  const loadDriveQuotas = useCallback(async (keeperName: string, accounts: readonly string[]) => {
    if (!canManageWorkspaceContent(authSession.peek()) || !keeperName || accounts.length === 0) return
    quotaAbortRef.current?.abort()
    quotaAbortRef.current = null
    if (quotaRefreshAbortRef.current) {
      quotaRefreshAbortRef.current.abort()
      quotaRefreshAbortRef.current = null
      setQuotaRefreshingAccount(null)
    }
    const ctrl = new AbortController()
    quotaAbortRef.current = ctrl
    const startEpoch = currentSessionEpoch()
    const initial: Record<string, GoogleDriveQuotaState> = {}
    for (const acct of accounts) initial[acct] = { kind: 'loading' }
    setDriveQuotas(initial)
    try {
      const settled = await Promise.all(
        accounts.map(async acct => [acct, await fetchOneDriveQuota(keeperName, acct, ctrl.signal, false)] as const),
      )
      if (ctrl.signal.aborted || !isEpochCurrent(startEpoch)) return
      const next: Record<string, GoogleDriveQuotaState> = {}
      for (const [acct, result] of settled) {
        if (result !== null) next[acct] = result
      }
      setDriveQuotas(next)
    } finally {
      if (quotaAbortRef.current === ctrl) {
        quotaAbortRef.current = null
      }
    }
  }, [fetchOneDriveQuota])

  const refreshOneDriveQuota = useCallback(async (keeperName: string, account: string) => {
    if (!canManageWorkspaceContent(authSession.peek()) || !keeperName) return
    quotaRefreshAbortRef.current?.abort()
    quotaRefreshAbortRef.current = null
    const ctrl = new AbortController()
    quotaRefreshAbortRef.current = ctrl
    const startEpoch = currentSessionEpoch()
    setQuotaRefreshingAccount(account)
    try {
      const result = await fetchOneDriveQuota(keeperName, account, ctrl.signal, true)
      if (ctrl.signal.aborted || !isEpochCurrent(startEpoch) || result === null) return
      setDriveQuotas(prev => ({ ...prev, [account]: result }))
    } finally {
      if (quotaRefreshAbortRef.current === ctrl) {
        quotaRefreshAbortRef.current = null
        setQuotaRefreshingAccount(null)
      }
    }
  }, [fetchOneDriveQuota])

  const loadSnapshot = useCallback(async (explicitKeeper?: string) => {
    if (!canManageWorkspaceContent(authSession.peek())) return
    readAbortRef.current?.abort()
    const ctrl = new AbortController()
    readAbortRef.current = ctrl
    setLoading(true)
    try {
      await readSnapshot(ctrl.signal, explicitKeeper)
    } finally {
      if (readAbortRef.current === ctrl) {
        readAbortRef.current = null
        setLoading(false)
      }
    }
  }, [readSnapshot])

  // Reset all workspace-scoped state whenever authorization or session epoch changes.
  useEffect(() => {
    stopActiveFlow()
    readAbortRef.current?.abort()
    readAbortRef.current = null
    quotaAbortRef.current?.abort()
    quotaAbortRef.current = null
    quotaRefreshAbortRef.current?.abort()
    quotaRefreshAbortRef.current = null
    setRows(null)
    setGoogleSuite([])
    setDriveQuotas({})
    setQuotaRefreshingAccount(null)
    setActiveGoogleAccount(DEFAULT_ACCOUNT)
    setKeepers([])
    setSelectedKeeper('')
    selectedKeeperRef.current = ''
    pendingGoogleAccountRef.current = null
    setNotice(null)
    clearPrimaryAppDraft()
    clearSecondaryAppDraft(true)
    setConfirmDisconnectId(null)
    setConfirmDisconnectAccount(null)
    setActiveFlow(null)
    setBusyAction(null)
    pendingRef.current = false
    lastIdentitySeqRef.current = keeperIdentityChanges.peek()
    if (!allowed) {
      setLoading(false)
      return
    }
    void loadSnapshot()
    return () => {
      readAbortRef.current?.abort()
      readAbortRef.current = null
    }
  }, [allowed, epoch, loadSnapshot, stopActiveFlow, clearPrimaryAppDraft, clearSecondaryAppDraft])

  // Refresh in place when another tab or action changes Keeper identities.
  useEffect(() => {
    if (!allowed || identitySeq === lastIdentitySeqRef.current) return
    lastIdentitySeqRef.current = identitySeq
    void loadSnapshot()
  }, [allowed, identitySeq, loadSnapshot])

  useEffect(() => () => {
    stopActiveFlow()
    readAbortRef.current?.abort()
    readAbortRef.current = null
    quotaAbortRef.current?.abort()
    quotaAbortRef.current = null
    quotaRefreshAbortRef.current?.abort()
    quotaRefreshAbortRef.current = null
  }, [stopActiveFlow])

  const keeperValidForQuota = selectedKeeper !== '' && keepers.includes(selectedKeeper)
  const driveRowForQuota = rows?.find(r => r.id === 'googledrive') ?? null
  const driveHealthyAccounts = useMemo(() => {
    if (!driveRowForQuota) return [] as readonly string[]
    return [
      ...(driveRowForQuota.attached && !driveRowForQuota.problem ? [DEFAULT_ACCOUNT] : []),
      ...driveRowForQuota.otherAccounts.filter(acct => !driveRowForQuota.otherAccountProblems[acct]),
    ]
  }, [driveRowForQuota])
  const driveListedAccounts = useMemo(() => {
    if (!driveRowForQuota) return [] as readonly string[]
    return [
      ...(driveRowForQuota.attached ? [DEFAULT_ACCOUNT] : []),
      ...driveRowForQuota.otherAccounts,
    ]
  }, [driveRowForQuota])
  const previewDriveKeeper = useMemo(() => {
    if (!driveRowForQuota || driveListedAccounts.length > 0) return null
    const candidate = driveRowForQuota.alsoOn.find(k => keepers.includes(k))
    return candidate ?? null
  }, [driveRowForQuota, driveListedAccounts.length, keepers])
  const quotaTargetKeeper = keeperValidForQuota && driveHealthyAccounts.length > 0
    ? selectedKeeper
    : previewDriveKeeper
  const quotaTargetAccountsKey = quotaTargetKeeper === selectedKeeper
    ? driveHealthyAccounts.join('\0')
    : (quotaTargetKeeper ? DEFAULT_ACCOUNT : '')

  useEffect(() => {
    if (!allowed || !quotaTargetKeeper || !quotaTargetAccountsKey) {
      quotaAbortRef.current?.abort()
      quotaAbortRef.current = null
      quotaRefreshAbortRef.current?.abort()
      quotaRefreshAbortRef.current = null
      setDriveQuotas({})
      setQuotaRefreshingAccount(null)
      return
    }
    const accounts = quotaTargetAccountsKey.split('\0').filter(Boolean)
    void loadDriveQuotas(quotaTargetKeeper, accounts)
    return () => {
      quotaAbortRef.current?.abort()
      quotaAbortRef.current = null
      if (quotaRefreshAbortRef.current) {
        quotaRefreshAbortRef.current.abort()
        quotaRefreshAbortRef.current = null
        setQuotaRefreshingAccount(null)
      }
    }
  }, [allowed, epoch, snapshotSeq, quotaTargetKeeper, quotaTargetAccountsKey, loadDriveQuotas])

  const availableGoogleAccounts = useMemo(() => {
    const seen = new Set<string>()
    const list: string[] = []
    const push = (acct: string) => {
      if (!seen.has(acct)) {
        seen.add(acct)
        list.push(acct)
      }
    }
    push(DEFAULT_ACCOUNT)
    for (const acct of driveListedAccounts) push(acct)
    for (const app of driveRowForQuota?.filedApps ?? []) {
      if (app.appState.kind === 'on_file' || app.appState.kind === 'problem') push(app.account)
    }
    for (const svc of googleSuite) {
      for (const acct of svc.attachedAccounts) push(acct)
      for (const acct of Object.keys(svc.accountProblems)) push(acct)
      for (const acct of svc.filedAppAccounts) push(acct)
      for (const acct of Object.keys(svc.appProblems)) push(acct)
    }
    return list
  }, [driveListedAccounts, driveRowForQuota, googleSuite])

  useEffect(() => {
    const pending = pendingGoogleAccountRef.current
    if (pending !== null && availableGoogleAccounts.includes(pending)) {
      pendingGoogleAccountRef.current = null
      if (activeGoogleAccount !== pending) setActiveGoogleAccount(pending)
      return
    }
    if (!availableGoogleAccounts.includes(activeGoogleAccount)) {
      setActiveGoogleAccount(DEFAULT_ACCOUNT)
    }
  }, [availableGoogleAccounts, activeGoogleAccount])

  const effectiveGoogleAccount = availableGoogleAccounts.includes(activeGoogleAccount)
    ? activeGoogleAccount
    : DEFAULT_ACCOUNT

  const recovering = rows === null && selectedKeeper !== ''
  if (!allowed || (!rows?.length && !recovering && !notice && !activeFlow)) return null

  const keeperValid = selectedKeeper !== '' && keepers.includes(selectedKeeper)
  const keeperMissing = selectedKeeper !== '' && keepers.length > 0 && !keepers.includes(selectedKeeper)
  const changing = busyAction !== null || (activeFlow !== null
    && (activeFlow.phase === 'starting' || activeFlow.phase === 'awaiting_user' || activeFlow.phase === 'completing'))

  const busy = loading || changing

  const handleKeeperChange = (next: string) => {
    if (changing || pendingRef.current) return
    stopActiveFlow()
    quotaAbortRef.current?.abort()
    quotaAbortRef.current = null
    quotaRefreshAbortRef.current?.abort()
    quotaRefreshAbortRef.current = null
    pendingGoogleAccountRef.current = null
    setActiveFlow(null)
    setConfirmDisconnectId(null)
    setConfirmDisconnectAccount(null)
    clearPrimaryAppDraft()
    clearSecondaryAppDraft(true)
    setNotice(null)
    setRows(null)
    setGoogleSuite([])
    setDriveQuotas({})
    setQuotaRefreshingAccount(null)
    setActiveGoogleAccount(DEFAULT_ACCOUNT)
    setSelectedKeeper(next)
    selectedKeeperRef.current = next
    if (next) void loadSnapshot(next)
  }

  const startProviderOAuth = (providerId: string, providerLabel: string, account?: string) => {
    if (!canManageWorkspaceContent(authSession.peek()) || !keeperValid || busy || pendingRef.current) return
    stopActiveFlow()
    setNotice(null)
    clearPrimaryAppDraft()
    clearSecondaryAppDraft(false)
    setConfirmDisconnectId(null)
    setConfirmDisconnectAccount(null)
    const actionKeeper = selectedKeeper
    const targetAccount = account && account !== DEFAULT_ACCOUNT ? account : undefined
    const handle = startKeeperOAuthPopupFlow({
      keeper: actionKeeper,
      provider: providerId,
      account: targetAccount,
      providerLabel: targetAccount ? `${providerLabel} (${targetAccount})` : providerLabel,
      onUpdate: next => setActiveFlow(next),
      onSettled: succeeded => {
        flowHandleRef.current = null
        if (succeeded) {
          if (targetAccount) {
            pendingGoogleAccountRef.current = targetAccount
            clearSecondaryAppDraft(true)
          }
          void loadSnapshot(selectedKeeperRef.current || actionKeeper)
        }
      },
    })
    flowHandleRef.current = handle
  }

  const startOAuth = (row: CloudOAuthRow) => {
    if (row.problem || row.callbackProblem || row.appState.kind === 'problem' || row.appState.kind === 'unknown') return
    startProviderOAuth(row.id, row.label)
  }

  const openAppEditor = (row: CloudOAuthRow) => {
    if (!canEditApp(row) || busy) return
    setNotice(null)
    setConfirmDisconnectId(null)
    setConfirmDisconnectAccount(null)
    clearSecondaryAppDraft(true)
    setCopyFeedback(null)
    setClientId('')
    setClientSecret('')
    setAppEditorId(row.id)
  }

  const submitApp = async (event: FormEvent<HTMLFormElement>, row: CloudOAuthRow) => {
    event.preventDefault()
    if (!canManageWorkspaceContent(authSession.peek()) || !canEditApp(row) || busy || pendingRef.current || !clientId.trim()) return
    const startEpoch = currentSessionEpoch()
    pendingRef.current = true
    setBusyAction(`app:${row.id}`)
    setNotice(null)
    try {
      const res = await saveKeeperOAuthClient({
        provider: row.id,
        clientId: clientId.trim(),
        clientSecret: clientSecret.trim() || undefined,
      })
      if (!isEpochCurrent(startEpoch)) return
      if (res.ok) {
        clearPrimaryAppDraft()
        setNotice({
          ok: true,
          text: `${row.label} OAuth 앱을 저장했습니다. 이제 [OAuth로 바로 연결] 버튼으로 로그인하세요.`,
        })
        await loadSnapshot(selectedKeeperRef.current || undefined)
      } else {
        setNotice({ ok: false, text: `${row.label} OAuth 앱 저장 실패: ${res.error.message}` })
      }
    } finally {
      if (isEpochCurrent(startEpoch)) {
        pendingRef.current = false
        setBusyAction(null)
      }
    }
  }

  const toggleSwitch = async (row: CloudOAuthRow) => {
    if (!canManageWorkspaceContent(authSession.peek()) || !keeperValid || pendingRef.current || busy) return
    if (row.switchProblem !== null || row.enabled === null) return
    const startEpoch = currentSessionEpoch()
    const actionKeeper = selectedKeeper
    pendingRef.current = true
    setBusyAction(`switch:${row.id}`)
    setNotice(null)
    try {
      const nextEnabled = !row.enabled
      const res = await setKeeperIdentitySwitch(actionKeeper, row.id, nextEnabled)
      if (!isEpochCurrent(startEpoch)) return
      if (res.ok) {
        setNotice({
          ok: true,
          text: `${actionKeeper}의 ${row.label} 연결을 ${nextEnabled ? '켰습니다' : '일시 중지했습니다'}.`,
        })
        await loadSnapshot(selectedKeeperRef.current || actionKeeper)
      } else {
        setNotice({ ok: false, text: `${row.label} 상태 변경 실패: ${res.error.message}` })
      }
    } finally {
      if (isEpochCurrent(startEpoch)) {
        pendingRef.current = false
        setBusyAction(null)
      }
    }
  }

  const submitSecondaryGoogleApp = async (event: FormEvent<HTMLFormElement>, row: CloudOAuthRow, alias: string) => {
    event.preventDefault()
    const aliasCheck = validateSecondaryAccountName(alias)
    if (!aliasCheck.ok) return
    const normalizedAlias = aliasCheck.value
    const aliasEntry = row.filedApps.find(entry => entry.account === normalizedAlias)
    if (!canManageWorkspaceContent(authSession.peek()) || !canEditSecondaryApp(row, aliasEntry)
      || busy || pendingRef.current || !secondaryClientId.trim()) return
    const startEpoch = currentSessionEpoch()
    pendingRef.current = true
    setBusyAction(`app:${row.id}:${normalizedAlias}`)
    setNotice(null)
    try {
      const res = await saveKeeperOAuthClient({
        provider: row.id,
        account: normalizedAlias,
        clientId: secondaryClientId.trim(),
        clientSecret: secondaryClientSecret.trim() || undefined,
      })
      if (!isEpochCurrent(startEpoch)) return
      if (res.ok) {
        clearSecondaryAppDraft(false)
        pendingGoogleAccountRef.current = normalizedAlias
        setNotice({
          ok: true,
          text: `${normalizedAlias} Google OAuth 앱을 저장했습니다. 이제 [${normalizedAlias} 계정 OAuth로 바로 연결] 버튼으로 로그인하세요.`,
        })
        await loadSnapshot(selectedKeeperRef.current || undefined)
      } else {
        setNotice({ ok: false, text: `${normalizedAlias} Google OAuth 앱 저장 실패: ${res.error.message}` })
      }
    } finally {
      if (isEpochCurrent(startEpoch)) {
        pendingRef.current = false
        setBusyAction(null)
      }
    }
  }

  const confirmDisconnect = async (row: CloudOAuthRow, account?: string) => {
    const targetAccount = account && account !== DEFAULT_ACCOUNT ? account : undefined
    const canDetach = targetAccount ? row.otherAccounts.includes(targetAccount) : row.attached
    if (!canManageWorkspaceContent(authSession.peek()) || !keeperValid || !canDetach || pendingRef.current || busy) return
    const startEpoch = currentSessionEpoch()
    const actionKeeper = selectedKeeper
    pendingRef.current = true
    setBusyAction(`disconnect:${row.id}${targetAccount ? `:${targetAccount}` : ''}`)
    setNotice(null)
    try {
      const res = await disconnectKeeperOAuth(actionKeeper, row.id, targetAccount)
      if (!isEpochCurrent(startEpoch)) return
      if (res.ok) {
        setConfirmDisconnectId(null)
        setConfirmDisconnectAccount(null)
        setNotice({
          ok: true,
          text: targetAccount
            ? `${actionKeeper}의 ${row.label} (${targetAccount}) OAuth 연결을 해제했습니다.`
            : `${actionKeeper}의 ${row.label} OAuth 연결을 해제했습니다.`,
        })
        await loadSnapshot(selectedKeeperRef.current || actionKeeper)
      } else {
        setNotice({ ok: false, text: `${row.label} 연결 해제 실패: ${res.error.message}` })
      }
    } finally {
      if (isEpochCurrent(startEpoch)) {
        pendingRef.current = false
        setBusyAction(null)
      }
    }
  }

  return html`
    <section className="storage-quick storage-oauth" aria-label="클라우드 드라이브 OAuth 연결" aria-busy=${loading}>
      <div className="storage-row">
        <div>
          <h3><${Cloud} size=${16} aria-hidden="true" /> 클라우드 드라이브 OAuth 연결</h3>
          <p className="storage-note">
            macOS·Linux·Docker 어디서나 데스크톱 동기화 앱 없이 브라우저 OAuth 인증으로 Google Drive·Dropbox·Box를 Keeper에 연결합니다.
          </p>
        </div>
        ${keepers.length > 0 && html`
          <label className="storage-oauth-keeper">
            <span>대상 Keeper</span>
            <select className="ap-input" aria-label="OAuth 대상 Keeper"
              disabled=${changing}
              value=${keeperValid ? selectedKeeper : ''}
              onChange=${(e: ChangeEvent<HTMLSelectElement>) => handleKeeperChange(e.currentTarget.value)}>
              ${!keeperValid && html`<option value="">Keeper 선택</option>`}
              ${keepers.map(name => html`<option key=${name} value=${name}>${name}</option>`)}
            </select>
          </label>
        `}
      </div>

      ${rows && keepers.length === 0 && !loading && html`
        <p className="storage-note">등록된 Keeper가 아직 없습니다. OAuth 앱 설정만 먼저 저장해 두거나 Keeper를 생성한 뒤 연결하세요.</p>
      `}

      ${keeperMissing && html`
        <p role="alert" className="storage-warning">선택한 Keeper(${selectedKeeper})가 목록에 없습니다. 다른 Keeper를 선택하세요.</p>
      `}

      ${notice && html`
        <p role=${notice.ok ? 'status' : 'alert'} className=${notice.ok ? 'storage-verified' : 'storage-warning'}>
          ${notice.text}
        </p>
      `}

      ${activeFlow && html`
        <div className="storage-editor storage-oauth-banner" role=${activeFlow.phase === 'failed' ? 'alert' : 'status'}>
          <div className="storage-row">
            <strong>${activeFlow.providerLabel} · ${activeFlow.keeper}</strong>
            ${(activeFlow.phase === 'starting' || activeFlow.phase === 'awaiting_user' || activeFlow.phase === 'completing') && html`
              <button type="button" className="btn-ghost" onClick=${() => {
                stopActiveFlow()
                setActiveFlow(null)
              }}>취소</button>
            `}
          </div>
          <p className=${activeFlow.phase === 'failed' ? 'storage-warning' : activeFlow.phase === 'completed' ? 'storage-verified' : ''}>
            ${activeFlow.message}
          </p>
          ${activeFlow.authorizeUrl && activeFlow.phase === 'awaiting_user' && html`
            <div className="storage-actions">
              <a className="btn-primary" href=${activeFlow.authorizeUrl} target="_blank" rel="noopener noreferrer">
                <${ExternalLink} size=${14} aria-hidden="true" /> 인증 창 열기
              </a>
            </div>
          `}
        </div>
      `}

      ${!rows && html`
        <div className="storage-actions">
          ${loading
            ? html`<span role="status">연결 상태를 다시 불러오는 중입니다.</span>`
            : html`
                <span role="alert" className="storage-warning">연결 상태를 다시 불러오지 못했습니다.</span>
                <button type="button" className="btn-ghost" disabled=${busy}
                  onClick=${() => void loadSnapshot()}>연결 상태 다시 불러오기</button>
              `}
        </div>
      `}

      <div className="storage-preset-grid">
        ${rows?.map(row => {
          const meta = CLOUD_DRIVE_META[row.id]
          const editableApp = canEditApp(row)
          const needsApp = meta.requiresApp && row.appState.kind === 'none'
          const appProblem = row.appState.kind === 'problem' ? row.appState.problem : null
          const hasAnyAttachment = row.attached || (row.id === 'googledrive' && row.otherAccounts.length > 0)
          const healthyOtherCount = row.id === 'googledrive'
            ? row.otherAccounts.filter(acct => !row.otherAccountProblems[acct]).length
            : 0
          const brokenOtherCount = row.id === 'googledrive'
            ? row.otherAccounts.length - healthyOtherCount
            : 0
          const switchUnreadable = hasAnyAttachment && (row.switchProblem !== null || row.enabled === null)
          const isEditingApp = appEditorId === row.id && editableApp
          const isConfirmingDisconnect = confirmDisconnectId === row.id && row.attached && keeperValid
          const canConnectNow = keeperValid && editableApp && !needsApp && !row.callbackProblem
          // Google Drive shows two routes only before any Google Drive account is attached.
          const showsDriveRoutes = row.id === 'googledrive' && !hasAnyAttachment
          const oauthActions = html`
            <span className="storage-actions">
              ${editableApp && !isEditingApp && html`
                <button type="button" className=${needsApp ? 'btn-primary' : 'btn-ghost'}
                  disabled=${busy}
                  aria-label=${`${row.label} OAuth 앱 설정`}
                  onClick=${() => openAppEditor(row)}>
                  <${KeyRound} size=${14} aria-hidden="true" />
                  ${row.appState.kind === 'on_file' ? '앱 설정 변경' : 'OAuth 앱 설정'}
                </button>
              `}
              ${canConnectNow && html`
                <button type="button" className="btn-primary" disabled=${busy}
                  aria-label=${`${row.label} OAuth로 바로 연결`}
                  onClick=${() => startOAuth(row)}>
                  <${Link2} size=${14} aria-hidden="true" />
                  OAuth로 바로 연결
                </button>
              `}
            </span>
          `

          return html`
            <div key=${row.id} className=${row.id === 'googledrive' ? 'storage-preset-card storage-oauth-wide' : 'storage-preset-card'}
              data-oauth-provider=${row.id}>
              <div className="storage-preset-head">
                <span className="storage-preset-title">
                  <${Cloud} size=${16} aria-hidden="true" />
                  <strong>${row.label}</strong>
                </span>
                ${row.problem
                  ? html`<span className="storage-warning">설정 확인 필요</span>`
                  : appProblem
                    ? html`<span className="storage-warning">OAuth 앱 오류</span>`
                    : hasAnyAttachment
                      ? switchUnreadable
                        ? html`<span className="storage-warning">스위치 확인 필요</span>`
                        : !row.enabled
                          ? html`<span className="storage-warning">일시 중지됨</span>`
                          : row.attached
                            ? brokenOtherCount > 0
                              ? html`<span className="storage-warning">연결됨 · 계정 ${brokenOtherCount}개 확인 필요</span>`
                              : html`<span className="storage-verified">
                                  연결됨${row.toolCount > 0 ? ` · 도구 ${row.toolCount}개` : ''}
                                </span>`
                            : healthyOtherCount === 0
                              ? html`<span className="storage-warning">계정 확인 필요</span>`
                              : brokenOtherCount > 0
                                ? html`<span className="storage-warning">계정 ${healthyOtherCount}개 연결 · ${brokenOtherCount}개 확인 필요</span>`
                                : html`<span className="storage-verified">연결됨 · 계정 ${healthyOtherCount}개</span>`
                      : row.callbackProblem
                        ? html`<span className="storage-warning">콜백 URL 확인 필요</span>`
                        : needsApp
                          ? html`<span className="storage-permission">OAuth 앱 설정 필요</span>`
                          : editableApp
                            ? html`<span className="storage-permission">
                                ${canConnectNow ? 'OAuth 바로 가능' : '대상 Keeper 필요'}
                              </span>`
                            : html`<span className="storage-warning">상태 확인 필요</span>`}
              </div>

              ${showsDriveRoutes
                ? html`<${GoogleDriveRoutes} folder=${googleDriveFolder} actions=${oauthActions} />`
                : html`<p className="storage-note">${meta.hint}</p>`}

              ${row.id === 'googledrive' && keeperValid && driveListedAccounts.length > 0 && html`
                <div className="storage-drive-quota-stack" data-testid="google-drive-quota-stack">
                  ${driveListedAccounts.map(acct => {
                    const catalogProblem = acct !== DEFAULT_ACCOUNT ? row.otherAccountProblems[acct] : null
                    if (catalogProblem) {
                      return html`
                        <div key=${acct} className="storage-drive-quota storage-quota-error" role="alert">
                          <span className="storage-warning">
                            [${acct}] 계정 카탈로그를 읽을 수 없습니다: ${catalogProblem}
                          </span>
                          <button type="button" className="btn-ghost storage-quota-refresh"
                            disabled=${busy}
                            aria-label=${`${acct} Google Drive 해제`}
                            onClick=${() => {
                              setNotice(null)
                              clearPrimaryAppDraft()
                              clearSecondaryAppDraft(false)
                              setConfirmDisconnectId(null)
                              setConfirmDisconnectAccount(acct)
                            }}>해제</button>
                        </div>
                      `
                    }
                    return html`
                      <${GoogleDriveQuotaMeter}
                        key=${acct}
                        account=${acct}
                        showAccountBadge=${driveListedAccounts.length > 1 || acct !== DEFAULT_ACCOUNT}
                        state=${driveQuotas[acct] ?? { kind: 'idle' }}
                        refreshing=${quotaRefreshingAccount === acct}
                        onRefresh=${() => void refreshOneDriveQuota(selectedKeeper, acct)}
                        onDisconnectAccount=${acct !== DEFAULT_ACCOUNT
                          ? (target: string) => {
                            setNotice(null)
                            clearPrimaryAppDraft()
                            clearSecondaryAppDraft(false)
                            setConfirmDisconnectId(null)
                            setConfirmDisconnectAccount(target)
                          }
                          : undefined}
                        disconnectDisabled=${busy}
                      />
                    `
                  })}
                </div>
              `}

              ${row.id === 'googledrive' && driveListedAccounts.length === 0 && previewDriveKeeper && html`
                <${GoogleDriveQuotaMeter}
                  account=${DEFAULT_ACCOUNT}
                  previewKeeper=${previewDriveKeeper}
                  state=${driveQuotas[DEFAULT_ACCOUNT] ?? { kind: 'idle' }}
                  refreshing=${quotaRefreshingAccount === DEFAULT_ACCOUNT}
                  onRefresh=${() => void refreshOneDriveQuota(previewDriveKeeper, DEFAULT_ACCOUNT)}
                  onSelectKeeper=${handleKeeperChange}
                  selectKeeperDisabled=${busy}
                />
              `}

              ${row.alsoOn.length > 0 && html`
                <p className="storage-note storage-also-on">
                  다른 연결 Keeper:
                  ${row.alsoOn.map(name => keepers.includes(name)
                    ? html`
                      <button key=${name} type="button" className="storage-keeper-chip"
                        disabled=${busy}
                        onClick=${() => handleKeeperChange(name)}>
                        ${name}
                      </button>
                    `
                    : html`
                      <span key=${name} className="storage-keeper-chip storage-keeper-chip-static"
                        title="현재 Keeper 목록에 없습니다">
                        ${name}
                      </span>
                    `)}
                </p>
              `}

              ${row.id === 'googledrive' && keeperValid && !row.problem && !row.callbackProblem && (() => {
                const unattachedFiledApps = row.appsProblem
                  ? []
                  : row.filedApps.filter(entry =>
                    entry.account !== DEFAULT_ACCOUNT
                    && entry.appState.kind === 'on_file'
                    && !row.otherAccounts.includes(entry.account),
                  )
                const aliasCheck = newAccountAlias.trim().length > 0
                  ? validateSecondaryAccountName(newAccountAlias)
                  : null
                const validAlias = aliasCheck?.ok ? aliasCheck.value : null
                const aliasAppEntry = validAlias
                  ? row.filedApps.find(entry => entry.account === validAlias)
                  : undefined
                const aliasAppOnFile = !row.appsProblem && aliasAppEntry?.appState.kind === 'on_file'
                const aliasAppProblem = row.appsProblem
                  ?? (aliasAppEntry?.appState.kind === 'problem' ? aliasAppEntry.appState.problem : null)
                  ?? (aliasAppEntry?.appState.kind === 'unknown' ? `${validAlias} OAuth 앱 상태를 확인할 수 없습니다.` : null)
                const aliasAlreadyAttached = validAlias !== null && row.otherAccounts.includes(validAlias)
                const showAppForm = validAlias !== null
                  && canEditSecondaryApp(row, aliasAppEntry)
                  && (!aliasAppOnFile || editSecondaryApp)

                return html`
                  <div className="storage-multi-account-bar">
                    <button type="button" className="btn-ghost"
                      disabled=${busy}
                      aria-label="Google Drive 다른 계정 추가"
                      onClick=${() => {
                        setNotice(null)
                        clearPrimaryAppDraft()
                        setConfirmDisconnectId(null)
                        setConfirmDisconnectAccount(null)
                        if (addAccountOpen) {
                          clearSecondaryAppDraft(true)
                        } else {
                          clearSecondaryAppDraft(false)
                          setAddAccountOpen(true)
                        }
                      }}>
                      <${Plus} size=${13} aria-hidden="true" />
                      ${addAccountOpen ? '계정 추가 닫기' : '다른 Google 계정 추가'}
                    </button>
                    ${unattachedFiledApps.map(entry => html`
                      <button key=${entry.account} type="button" className="btn-ghost"
                        disabled=${busy}
                        aria-label=${`${entry.account} Google Drive OAuth로 바로 연결`}
                        onClick=${() => startProviderOAuth('googledrive', row.label, entry.account)}>
                        <${Link2} size=${12} aria-hidden="true" />
                        ${entry.account} 바로 연결
                      </button>
                    `)}
                  </div>
                  ${addAccountOpen && html`
                    <div className="storage-editor" role="region" aria-label="Google Drive 다른 계정 추가">
                      <strong>다른 Google 계정 추가 (${selectedKeeper})</strong>
                      <p className="storage-note">
                        Google Personal OAuth 앱은 만든 본인 계정 1개만 로그인할 수 있습니다. 새 Google 계정마다 별칭(예: <code>yhhjsjmk</code>, <code>kidsnote</code>)으로 앱을 1회 등록하면 같은 별칭으로 Drive·Docs·Sheets·Slides·Gmail·Calendar·Contacts·Chat 8종을 함께 연결할 수 있습니다.
                      </p>
                      ${row.appsProblem
                        ? html`<p role="alert" className="storage-warning">${row.appsProblem}</p>`
                        : html`
                          <label className="storage-field">
                            <span>Google 계정 별칭</span>
                            <input type="text" className="ap-input" aria-label="Google 계정 별칭"
                              placeholder="예: yhhjsjmk, forsyphilis, kidsnote"
                              disabled=${busy}
                              value=${newAccountAlias}
                              onInput=${(e: ChangeEvent<HTMLInputElement>) => {
                                setNewAccountAlias(e.currentTarget.value)
                                clearSecondaryAppDraft(false)
                              }}
                              onChange=${(e: ChangeEvent<HTMLInputElement>) => {
                                setNewAccountAlias(e.currentTarget.value)
                                clearSecondaryAppDraft(false)
                              }} />
                          </label>
                          ${aliasCheck && !aliasCheck.ok && html`
                            <p className="storage-warning">${aliasCheck.message}</p>
                          `}
                          ${aliasAppProblem && html`
                            <p className="storage-warning">${aliasAppProblem}</p>
                          `}
                          ${validAlias && aliasAppOnFile && !editSecondaryApp && html`
                            <div className="storage-actions">
                              <span className="storage-verified"><code>${validAlias}</code> Google OAuth 앱 등록됨</span>
                              ${!aliasAlreadyAttached && html`
                                <button type="button" className="btn-primary" disabled=${busy}
                                  aria-label=${`${validAlias} 계정 OAuth로 바로 연결`}
                                  onClick=${() => startProviderOAuth('googledrive', row.label, validAlias)}>
                                  <${Link2} size=${14} aria-hidden="true" />
                                  ${validAlias} 계정 OAuth로 바로 연결
                                </button>
                              `}
                              ${aliasAlreadyAttached && html`
                                <span className="storage-note">이미 이 Keeper에 연결돼 있습니다.</span>
                              `}
                              <button type="button" className="btn-ghost" disabled=${busy}
                                onClick=${() => {
                                  clearSecondaryAppDraft(false)
                                  setEditSecondaryApp(true)
                                }}>앱 변경</button>
                            </div>
                          `}
                          ${validAlias && showAppForm && html`
                            <form className="storage-editor" aria-label=${`${validAlias} Google OAuth 앱 설정`}
                              onSubmit=${(e: FormEvent<HTMLFormElement>) => void submitSecondaryGoogleApp(e, row, validAlias)}>
                              <strong>${validAlias} Google Personal OAuth 앱 등록</strong>
                              ${row.callbackUrl ? !setupShowsCallback(row.clientSetup) && html`
                                <div className="storage-example">
                                  <span>Callback URL</span>
                                  <code dir="auto">${row.callbackUrl}</code>
                                  <button type="button" className="btn-ghost" onClick=${async () => {
                                    setCopyFeedback(await copyToClipboard(row.callbackUrl!) ? 'Callback URL을 복사했습니다.' : '직접 선택해 복사하세요.')
                                  }}>Callback URL 복사</button>
                                </div>
                              ` : row.callbackProblem && html`
                                <p className="storage-warning">${row.callbackProblem}</p>
                              `}
                              ${copyFeedback && html`<span role="status" className="storage-note">${copyFeedback}</span>`}
                              ${row.clientSetup && html`
                                <${OAuthClientSetupGuide} providerLabel=${`${row.label} (${validAlias})`} setup=${row.clientSetup} callbackUrl=${row.callbackUrl} />
                              `}
                              <label className="storage-field">
                                <span>Client ID (${validAlias})</span>
                                <input type="text" className="ap-input" aria-label=${`${validAlias} Client ID`}
                                  disabled=${busy}
                                  value=${secondaryClientId}
                                  onInput=${(e: ChangeEvent<HTMLInputElement>) => setSecondaryClientId(e.currentTarget.value)}
                                  onChange=${(e: ChangeEvent<HTMLInputElement>) => setSecondaryClientId(e.currentTarget.value)} />
                              </label>
                              <label className="storage-field">
                                <span>Client Secret (${validAlias}, 선택)</span>
                                <input type="password" className="ap-input" aria-label=${`${validAlias} Client Secret`}
                                  autoComplete="new-password"
                                  disabled=${busy}
                                  value=${secondaryClientSecret}
                                  onInput=${(e: ChangeEvent<HTMLInputElement>) => setSecondaryClientSecret(e.currentTarget.value)}
                                  onChange=${(e: ChangeEvent<HTMLInputElement>) => setSecondaryClientSecret(e.currentTarget.value)} />
                              </label>
                              <div className="storage-actions">
                                <button type="button" className="btn-ghost" disabled=${busy}
                                  onClick=${() => clearSecondaryAppDraft(!aliasAppOnFile)}>취소</button>
                                <button type="submit" className="btn-primary" disabled=${busy || !secondaryClientId.trim()}>
                                  ${busyAction === `app:${row.id}:${validAlias}` ? '저장 중…' : `${validAlias} 앱 저장`}
                                </button>
                              </div>
                            </form>
                          `}
                        `}
                    </div>
                  `}
                `
              })()}

              ${row.id === 'googledrive' && keeperValid
                && (row.attached || row.otherAccounts.length > 0 || row.appState.kind === 'on_file'
                  || availableGoogleAccounts.length > 1
                  || googleSuite.some(s => s.attachedAccounts.length > 0))
                && googleSuite.length > 0 && html`
                <${GoogleWorkspaceSuiteStrip}
                  keeper=${selectedKeeper}
                  services=${googleSuite}
                  driveAccounts=${driveHealthyAccounts}
                  availableAccounts=${availableGoogleAccounts}
                  activeAccount=${effectiveGoogleAccount}
                  onSelectAccount=${(acct: string) => {
                    pendingGoogleAccountRef.current = null
                    setActiveGoogleAccount(acct)
                  }}
                  busy=${busy}
                  onConnect=${startProviderOAuth}
                />
              `}

              ${row.id !== 'googledrive' && row.otherAccounts.length > 0 && keeperValid && html`
                <p className="storage-note">
                  이 카드의 연결과 해제는 default 계정에만 닿고, 일시 중지는 모든 계정에 걸립니다.
                  다른 계정 <code>${row.otherAccounts.join(', ')}</code>은
                  <a href=${'#' + keeperToolsPath(selectedKeeper, row.id)}>Keeper 설정</a>에서 관리하세요.
                </p>
              `}

              ${(row.problem || appProblem || row.switchProblem || row.callbackProblem || row.accountsProblem || row.appsProblem) && html`
                <p className="storage-warning">
                  ${row.problem ?? appProblem ?? row.switchProblem ?? row.callbackProblem ?? row.accountsProblem ?? row.appsProblem}
                </p>
              `}

              ${!showsDriveRoutes && html`<div className="storage-preset-foot">
                ${hasAnyAttachment ? html`
                  <span className="storage-actions">
                    <button type="button" className="btn-ghost"
                      disabled=${busy || !keeperValid || switchUnreadable}
                      aria-label=${`${row.label} ${row.enabled ? '일시 중지' : '다시 켜기'}`}
                      onClick=${() => void toggleSwitch(row)}>
                      ${row.enabled ? '일시 중지' : '다시 켜기'}
                    </button>
                    ${row.attached && !isConfirmingDisconnect && html`
                      <button type="button" className="btn-ghost" disabled=${busy || !keeperValid}
                        aria-label=${`${row.label} OAuth 해제`}
                        onClick=${() => {
                          setNotice(null)
                          clearPrimaryAppDraft()
                          clearSecondaryAppDraft(false)
                          setConfirmDisconnectAccount(null)
                          setConfirmDisconnectId(row.id)
                        }}>해제</button>
                    `}
                    ${!row.attached && oauthActions}
                  </span>
                ` : oauthActions}
              </div>`}

              ${isConfirmingDisconnect && html`
                <div className="storage-editor" role="region" aria-label=${`${row.label} OAuth 해제 확인`}>
                  <p><strong>${selectedKeeper}</strong>에서 <strong>${row.label}</strong> OAuth 연결을 해제합니다. 클라우드 원본 파일은 유지됩니다.</p>
                  ${row.otherAccounts.length > 0 && html`<p>default 계정만 해제합니다. 다른 계정 <code>${row.otherAccounts.join(', ')}</code>은 그대로 연결돼 있습니다.</p>`}
                  <div className="storage-actions">
                    <button type="button" className="btn-ghost" disabled=${busyAction === `disconnect:${row.id}`}
                      onClick=${() => setConfirmDisconnectId(null)}>취소</button>
                    <button type="button" className="btn-danger" disabled=${busy}
                      onClick=${() => void confirmDisconnect(row)}>
                      ${busyAction === `disconnect:${row.id}` ? '해제 중…' : '해제 확인'}
                    </button>
                  </div>
                </div>
              `}

              ${row.id === 'googledrive' && confirmDisconnectAccount && row.otherAccounts.includes(confirmDisconnectAccount) && html`
                <div className="storage-editor" role="region" aria-label=${`${confirmDisconnectAccount} Google Drive 해제 확인`}>
                  <p><strong>${selectedKeeper}</strong>에서 Google Drive <code>${confirmDisconnectAccount}</code> 계정 연결을 해제합니다. 클라우드 원본 파일과 다른 계정은 유지됩니다.</p>
                  <div className="storage-actions">
                    <button type="button" className="btn-ghost" disabled=${busyAction === `disconnect:${row.id}:${confirmDisconnectAccount}`}
                      onClick=${() => setConfirmDisconnectAccount(null)}>취소</button>
                    <button type="button" className="btn-danger" disabled=${busy}
                      onClick=${() => void confirmDisconnect(row, confirmDisconnectAccount)}>
                      ${busyAction === `disconnect:${row.id}:${confirmDisconnectAccount}` ? '해제 중…' : '해제 확인'}
                    </button>
                  </div>
                </div>
              `}

              ${isEditingApp && html`
                <form className="storage-editor" aria-label=${`${row.label} OAuth 앱 설정`}
                  onSubmit=${(e: FormEvent<HTMLFormElement>) => void submitApp(e, row)}>
                  <strong>${row.label} OAuth 앱 등록 (최초 1회)</strong>
                  ${row.callbackUrl ? !setupShowsCallback(row.clientSetup) && html`
                    <div className="storage-example">
                      <span>Callback URL</span>
                      <code dir="auto">${row.callbackUrl}</code>
                      <button type="button" className="btn-ghost" onClick=${async () => {
                        setCopyFeedback(await copyToClipboard(row.callbackUrl!) ? 'Callback URL을 복사했습니다.' : '직접 선택해 복사하세요.')
                      }}>Callback URL 복사</button>
                    </div>
                  ` : row.callbackProblem && html`
                    <p className="storage-warning">${row.callbackProblem}</p>
                  `}
                  ${copyFeedback && html`<span role="status" className="storage-note">${copyFeedback}</span>`}
                  ${row.clientSetup && html`
                    <${OAuthClientSetupGuide} providerLabel=${row.label} setup=${row.clientSetup} callbackUrl=${row.callbackUrl} />
                  `}
                  <label className="storage-field">
                    <span>Client ID</span>
                    <input type="text" className="ap-input" aria-label="Client ID"
                      disabled=${busy}
                      value=${clientId}
                      onInput=${(e: ChangeEvent<HTMLInputElement>) => setClientId(e.currentTarget.value)}
                      onChange=${(e: ChangeEvent<HTMLInputElement>) => setClientId(e.currentTarget.value)} />
                  </label>
                  <label className="storage-field">
                    <span>Client Secret (선택)</span>
                    <input type="password" className="ap-input" aria-label="Client Secret"
                      autoComplete="new-password"
                      disabled=${busy}
                      value=${clientSecret}
                      onInput=${(e: ChangeEvent<HTMLInputElement>) => setClientSecret(e.currentTarget.value)}
                      onChange=${(e: ChangeEvent<HTMLInputElement>) => setClientSecret(e.currentTarget.value)} />
                  </label>
                  <div className="storage-actions">
                    <button type="button" className="btn-ghost" disabled=${busyAction === `app:${row.id}`}
                      onClick=${clearPrimaryAppDraft}>취소</button>
                    <button type="submit" className="btn-primary"
                      disabled=${busy || !clientId.trim()}>
                      ${busyAction === `app:${row.id}` ? '저장 중…' : '앱 저장'}
                    </button>
                  </div>
                </form>
              `}
            </div>
          `
        })}
      </div>
    </section>
  `
}
