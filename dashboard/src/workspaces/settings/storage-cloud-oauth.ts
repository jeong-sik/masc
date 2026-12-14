import { useCallback, useEffect, useRef, useState, type ChangeEvent, type FormEvent } from 'react'
import { Cloud, ExternalLink, KeyRound, Link2 } from 'lucide-react'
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

interface CloudOAuthRow {
  readonly id: CloudDriveProviderId
  readonly label: string
  readonly attached: boolean
  readonly enabled: boolean | null
  readonly toolCount: number
  readonly alsoOn: readonly string[]
  readonly appState: AppState
  /** Where to make the app and what that page will not say, when the provider declares it. */
  readonly clientSetup: OAuthClientSetup | null
  readonly callbackUrl: string | null
  readonly callbackProblem: string | null
  readonly problem: string | null
  readonly switchProblem: string | null
  /**
   * The Keeper's accounts of this service other than `default`. This card logs in and detaches `default` alone, and
   * the others are added and detached in the Keeper's settings. Its pause is the service's switch, which every
   * account's tools follow.
   */
  readonly otherAccounts: readonly string[]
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
      clientSetup: decodeOAuthClientSetup(item.client_setup) ?? null,
      callbackUrl,
      callbackProblem,
      problem: asStr(item.problem),
      switchProblem: null,
      otherAccounts: [],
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
    byId.set(id, {
      id,
      label: asStr(item.provider_label) ?? id,
      attached: item.attached === true,
      enabled: typeof item.enabled === 'boolean' ? item.enabled : null,
      toolCount: tools.length,
      alsoOn,
      appState: decodeAppState(item.app_state),
      clientSetup: decodeOAuthClientSetup(item.client_setup) ?? null,
      callbackUrl,
      callbackProblem,
      problem: asStr(item.problem),
      switchProblem: asStr(item.switch_problem),
      otherAccounts: Array.isArray(item.accounts)
        ? item.accounts.flatMap(entry => {
          const name = isRecord(entry) ? asStr(entry.account) : null
          return name && name !== DEFAULT_ACCOUNT ? [name] : []
        })
        : [],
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
  const [driveQuota, setDriveQuota] = useState<GoogleDriveQuotaState>({ kind: 'idle' })
  const [quotaRefreshing, setQuotaRefreshing] = useState(false)
  const [loading, setLoading] = useState(false)
  const [notice, setNotice] = useState<CloudOAuthNotice | null>(null)

  const [appEditorId, setAppEditorId] = useState<CloudDriveProviderId | null>(null)
  const [clientId, setClientId] = useState('')
  const [clientSecret, setClientSecret] = useState('')
  const [copyFeedback, setCopyFeedback] = useState<string | null>(null)
  const [busyAction, setBusyAction] = useState<string | null>(null)
  const [confirmDisconnectId, setConfirmDisconnectId] = useState<CloudDriveProviderId | null>(null)
  const [activeFlow, setActiveFlow] = useState<ActiveKeeperOAuthFlow | null>(null)

  const flowHandleRef = useRef<KeeperOAuthFlowHandle | null>(null)
  const readAbortRef = useRef<AbortController | null>(null)
  const quotaAbortRef = useRef<AbortController | null>(null)
  const pendingRef = useRef(false)
  const selectedKeeperRef = useRef(selectedKeeper)
  selectedKeeperRef.current = selectedKeeper
  const lastIdentitySeqRef = useRef(identitySeq)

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
      setDriveQuota({ kind: 'idle' })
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
      } else {
        setRows(null)
        setGoogleSuite([])
        setDriveQuota({ kind: 'idle' })
      }
      return
    }

    if (declRes.ok) {
      setRows(decodeDeclarationRows(declRes.value))
      setGoogleSuite([])
      setDriveQuota({ kind: 'idle' })
    } else {
      setRows(null)
      setGoogleSuite([])
      setDriveQuota({ kind: 'idle' })
    }
  }, [])

  const loadDriveQuota = useCallback(async (keeperName: string, refresh = false) => {
    if (!canManageWorkspaceContent(authSession.peek()) || !keeperName) return
    quotaAbortRef.current?.abort()
    const ctrl = new AbortController()
    quotaAbortRef.current = ctrl
    const startEpoch = currentSessionEpoch()
    if (refresh) {
      setQuotaRefreshing(true)
    } else {
      setDriveQuota({ kind: 'loading' })
    }
    try {
      const qs = new URLSearchParams({ keeper: keeperName })
      if (refresh) qs.set('refresh', '1')
      const res = await apiGet<unknown>(`/api/v1/keepers/oauth/google-drive-quota?${qs.toString()}`, {
        signal: ctrl.signal,
        timeoutMs: DEFAULT_GET_TIMEOUT_MS,
      })
      if (ctrl.signal.aborted || !isEpochCurrent(startEpoch)) return
      if (res.ok) {
        setDriveQuota({ kind: 'loaded', quota: decodeGoogleDriveQuota(res.value) })
      } else {
        setDriveQuota({ kind: 'loaded', quota: { kind: 'error', reason: res.error.message } })
      }
    } finally {
      if (quotaAbortRef.current === ctrl) {
        quotaAbortRef.current = null
        setQuotaRefreshing(false)
      }
    }
  }, [])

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
    setRows(null)
    setGoogleSuite([])
    setDriveQuota({ kind: 'idle' })
    setQuotaRefreshing(false)
    setKeepers([])
    setSelectedKeeper('')
    selectedKeeperRef.current = ''
    setNotice(null)
    setAppEditorId(null)
    setClientId('')
    setClientSecret('')
    setCopyFeedback(null)
    setConfirmDisconnectId(null)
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
  }, [allowed, epoch, loadSnapshot, stopActiveFlow])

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
  }, [stopActiveFlow])

  const keeperValidForQuota = selectedKeeper !== '' && keepers.includes(selectedKeeper)
  const driveAttachedForQuota = rows?.some(r => r.id === 'googledrive' && r.attached) ?? false

  useEffect(() => {
    if (!allowed || !keeperValidForQuota || !driveAttachedForQuota) {
      quotaAbortRef.current?.abort()
      quotaAbortRef.current = null
      setDriveQuota({ kind: 'idle' })
      setQuotaRefreshing(false)
      return
    }
    void loadDriveQuota(selectedKeeper)
    return () => {
      quotaAbortRef.current?.abort()
      quotaAbortRef.current = null
    }
  }, [allowed, epoch, identitySeq, selectedKeeper, keeperValidForQuota, driveAttachedForQuota, loadDriveQuota])

  const recovering = rows === null && selectedKeeper !== ''
  if (!allowed || (!rows?.length && !recovering && !notice && !activeFlow)) return null

  const keeperValid = selectedKeeper !== '' && keepers.includes(selectedKeeper)
  const keeperMissing = selectedKeeper !== '' && keepers.length > 0 && !keepers.includes(selectedKeeper)
  const changing = busyAction !== null || (activeFlow !== null
    && (activeFlow.phase === 'starting' || activeFlow.phase === 'awaiting_user' || activeFlow.phase === 'completing'))

  const busy = loading || changing

  const handleKeeperChange = (next: string) => {
    stopActiveFlow()
    quotaAbortRef.current?.abort()
    quotaAbortRef.current = null
    setActiveFlow(null)
    setConfirmDisconnectId(null)
    setNotice(null)
    setRows(null)
    setGoogleSuite([])
    setDriveQuota({ kind: 'idle' })
    setSelectedKeeper(next)
    selectedKeeperRef.current = next
    if (next) void loadSnapshot(next)
  }

  const startProviderOAuth = (providerId: string, providerLabel: string) => {
    if (!canManageWorkspaceContent(authSession.peek()) || !keeperValid || busy || pendingRef.current) return
    stopActiveFlow()
    setNotice(null)
    setAppEditorId(null)
    setConfirmDisconnectId(null)
    const handle = startKeeperOAuthPopupFlow({
      keeper: selectedKeeper,
      provider: providerId,
      providerLabel,
      onUpdate: next => setActiveFlow(next),
      onSettled: succeeded => {
        flowHandleRef.current = null
        if (succeeded) {
          void loadSnapshot(selectedKeeper)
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
        setAppEditorId(null)
        setClientId('')
        setClientSecret('')
        setNotice({
          ok: true,
          text: `${row.label} OAuth 앱을 저장했습니다. 이제 [OAuth로 바로 연결] 버튼으로 로그인하세요.`,
        })
        await loadSnapshot(selectedKeeper || undefined)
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
    pendingRef.current = true
    setBusyAction(`switch:${row.id}`)
    setNotice(null)
    try {
      const nextEnabled = !row.enabled
      const res = await setKeeperIdentitySwitch(selectedKeeper, row.id, nextEnabled)
      if (!isEpochCurrent(startEpoch)) return
      if (res.ok) {
        setNotice({
          ok: true,
          text: `${selectedKeeper}의 ${row.label} 연결을 ${nextEnabled ? '켰습니다' : '일시 중지했습니다'}.`,
        })
        await loadSnapshot(selectedKeeper)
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

  const confirmDisconnect = async (row: CloudOAuthRow) => {
    if (!canManageWorkspaceContent(authSession.peek()) || !keeperValid || !row.attached || pendingRef.current || busy) return
    const startEpoch = currentSessionEpoch()
    pendingRef.current = true
    setBusyAction(`disconnect:${row.id}`)
    setNotice(null)
    try {
      const res = await disconnectKeeperOAuth(selectedKeeper, row.id)
      if (!isEpochCurrent(startEpoch)) return
      if (res.ok) {
        setConfirmDisconnectId(null)
        setNotice({
          ok: true,
          text: `${selectedKeeper}의 ${row.label} OAuth 연결을 해제했습니다.`,
        })
        await loadSnapshot(selectedKeeper)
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
          const switchUnreadable = row.attached && (row.switchProblem !== null || row.enabled === null)
          const isEditingApp = appEditorId === row.id && editableApp
          const isConfirmingDisconnect = confirmDisconnectId === row.id && row.attached && keeperValid
          const canConnectNow = keeperValid && editableApp && !needsApp && !row.callbackProblem
          // Google Drive shows two routes; its OAuth buttons sit inside the OAuth route.
          const showsDriveRoutes = row.id === 'googledrive' && !row.attached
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
                    : row.attached
                      ? switchUnreadable
                        ? html`<span className="storage-warning">스위치 확인 필요</span>`
                        : html`<span className=${row.enabled ? 'storage-verified' : 'storage-warning'}>
                            ${row.enabled ? `연결됨${row.toolCount > 0 ? ` · 도구 ${row.toolCount}개` : ''}` : '일시 중지됨'}
                          </span>`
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

              ${row.id === 'googledrive' && row.attached && keeperValid && html`
                <${GoogleDriveQuotaMeter}
                  state=${driveQuota}
                  refreshing=${quotaRefreshing}
                  onRefresh=${() => void loadDriveQuota(selectedKeeper, true)}
                />
              `}

              ${row.alsoOn.length > 0 && html`
                <p className="storage-note">다른 연결 Keeper: <code>${row.alsoOn.join(', ')}</code></p>
              `}

              ${row.id === 'googledrive' && keeperValid
                && (row.attached || row.appState.kind === 'on_file' || googleSuite.some(s => s.attached || s.otherAccounts.length > 0))
                && googleSuite.length > 0 && html`
                <${GoogleWorkspaceSuiteStrip}
                  keeper=${selectedKeeper}
                  services=${googleSuite}
                  driveAttached=${row.attached}
                  busy=${busy}
                  onConnect=${startProviderOAuth}
                />
              `}

              ${row.otherAccounts.length > 0 && keeperValid && html`
                <p className="storage-note">
                  이 카드의 연결과 해제는 default 계정에만 닿고, 일시 중지는 모든 계정에 걸립니다.
                  다른 계정 <code>${row.otherAccounts.join(', ')}</code>은
                  <a href=${'#' + keeperToolsPath(selectedKeeper, row.id)}>Keeper 설정</a>에서 관리하세요.
                </p>
              `}

              ${(row.problem || appProblem || row.switchProblem || row.callbackProblem) && html`
                <p className="storage-warning">${row.problem ?? appProblem ?? row.switchProblem ?? row.callbackProblem}</p>
              `}

              ${!showsDriveRoutes && html`<div className="storage-preset-foot">
                ${row.attached ? html`
                  <span className="storage-actions">
                    <button type="button" className="btn-ghost"
                      disabled=${busy || !keeperValid || switchUnreadable}
                      aria-label=${`${row.label} ${row.enabled ? '일시 중지' : '다시 켜기'}`}
                      onClick=${() => void toggleSwitch(row)}>
                      ${row.enabled ? '일시 중지' : '다시 켜기'}
                    </button>
                    ${!isConfirmingDisconnect && html`
                      <button type="button" className="btn-ghost" disabled=${busy || !keeperValid}
                        aria-label=${`${row.label} OAuth 해제`}
                        onClick=${() => {
                          setNotice(null)
                          setAppEditorId(null)
                          setConfirmDisconnectId(row.id)
                        }}>해제</button>
                    `}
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
                      onClick=${() => setAppEditorId(null)}>취소</button>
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
