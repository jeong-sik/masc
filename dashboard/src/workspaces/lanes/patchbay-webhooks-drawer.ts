/** One Patchbay drawer for guided setup, Webhook bindings, device signals
 * and the delivery history for the selected installation. */

import { html } from '../../lib/html'
import { connectorTimelinePath } from '../../routes/paths'
import { useCallback, useEffect, useRef, useState, type SyntheticEvent } from 'react'
import { Activity, Copy, Plus, Radio, RefreshCw, Sparkles, Webhook, X, Zap } from 'lucide-react'
import { apiGet, apiMutate } from '../../core'
import { currentSessionEpoch, isEpochCurrent, sessionEpoch } from '../../core/auth'
import { pushShellToast } from '../../shell/shell-state'
import { expectWireRecord } from '../../lib/wire-decode'
import {
  decodeDeclarationDocument,
  decodeDeclarationReceipt,
  type DeclarationDocument,
  type DeclarationReceipt,
} from '../runtime/addon-declaration'
import { requestEditedText } from '../runtime/addon-inputs'
import {
  buildSignalBridgeCommand,
  changedWebhookNotice,
  matchesWebhookSource,
  uniqueWebhookName,
  webhookSelectionKey,
  type WebhookEditorChange,
  buildSignalHubBundleCommand,
  fullEndpointUrl,
  isDynamicWebhookPackage,
  isSafeWebhookComponent,
  pokeInboundWebhook,
  pokeReceiptLabel,
  signalArgumentError,
  signalTransportForBinding,
  SIGNAL_TRIGGER_CATEGORIES,
  SIGNAL_TRIGGER_TRANSPORTS,
  WEBHOOK_CREDENTIAL_STATUS_INFO,
  WEBHOOK_PROTOCOL_INFO,
  WEBHOOK_PROTOCOLS,
  type SignalHubBundleRoute,
  type SignalTriggerCategory,
  type SignalTriggerKind,
  type SignalTriggerTransportInfo,
  type WebhookBindingInventory,
  type WebhookDeclarationInventory,
  type WebhookInventoryRead,
  type WebhookSource,
} from '../runtime/addon-webhooks'
import { AddonWebhooksPanel } from '../runtime/addon-webhooks-panel'
import { PatchbayTriggerLogsPanel } from './patchbay-trigger-logs'
import { PatchbayWebhookTunnelStrip } from './patchbay-webhook-tunnel-strip'
import {
  PatchbayTriggerWizard,
  type WizardGroupOption,
  type WizardPatchTarget,
  type WizardPatchActionOutcome,
  type WizardPatchActionTarget,
  type WizardWireOutcome,
} from './patchbay-trigger-wizard'
import type { PatchbayTriggersTab } from '../../routes/paths'

const DECLARATION_PATH = '/api/v1/lane-addons/declaration'
const CATALOG_PATH = '/api/v1/lane-addons/package-catalog'

export type PatchbayWebhooksDrawerTab = PatchbayTriggersTab

export interface PatchbayWebhooksDrawerProps {
  readonly open: boolean
  readonly initialTab?: PatchbayWebhooksDrawerTab
  readonly initialChoiceId?: string
  readonly tabRequestSeq?: number
  readonly declarations: readonly WebhookDeclarationInventory[]
  readonly loading: boolean
  readonly error: string | null
  readonly selectedInstallationId: string | null
  readonly preferredKeeper?: string | null
  readonly keepers?: readonly string[]
  readonly groups?: readonly WizardGroupOption[]
  readonly wirePatch?: WizardPatchTarget
  readonly onSelectInstallation: (installationId: string) => void
  readonly onWireCable?: (fromJack: string, toJack: string) => Promise<WizardWireOutcome>
  readonly onSaveDraftPatch?: (target: WizardPatchActionTarget) => Promise<WizardPatchActionOutcome>
  readonly onActivatePatch?: (target: WizardPatchActionTarget) => Promise<WizardPatchActionOutcome>
  readonly onClose: () => void
  readonly inventoryRead?: WebhookInventoryRead
  readonly onRefreshAll: () => number | void
}

function tomlBasicString(value: string): string {
  return JSON.stringify(value)
}

// The server carries the webhook package, so a declaration names it; the
// signal-triggers package is still a copied folder named by its path.
type WebhookDeclarationSource =
  | { readonly kind: 'carried'; readonly packageName: 'webhook' }
  | { readonly kind: 'manifest'; readonly manifestPath: string }

function buildWebhookDeclarationToml(input: {
  readonly id: string
  readonly runId: string
  readonly source: WebhookDeclarationSource
}): string {
  const source = input.source.kind === 'carried'
    ? `package = ${tomlBasicString(input.source.packageName)}`
    : `manifest_path = ${tomlBasicString(input.source.manifestPath.trim())}`
  return [
    `id = ${tomlBasicString(input.id.trim())}`,
    `run_id = ${tomlBasicString(input.runId.trim() || 'default')}`,
    source,
    'enabled = true',
    'operator_authority = true',
    '',
    '[binding]',
    'sources = []',
    '',
  ].join('\n')
}

function extractSignalTriggersManifest(raw: unknown): string | null {
  try {
    const rec = expectWireRecord(raw, `GET ${CATALOG_PATH}`)
    if (!Array.isArray(rec.entries)) return null
    for (const entry of rec.entries) {
      if (typeof entry !== 'object' || entry === null) continue
      const item = entry as Record<string, unknown>
      if (item.kind === 'package' && item.id === 'signal-triggers' && typeof item.manifest_path === 'string') {
        return item.manifest_path
      }
    }
  } catch {
    return null
  }
  return null
}

async function copyText(label: string, text: string): Promise<void> {
  try {
    if (typeof navigator !== 'undefined' && navigator.clipboard?.writeText) {
      await navigator.clipboard.writeText(text)
      pushShellToast(`${label} 복사됨`, 'success')
      return
    }
  } catch {
    // Fall through to toast below.
  }
  pushShellToast('클립보드에 복사하지 못했습니다. 직접 선택해 복사해 주세요.', 'info')
}

function settingKey(installation: WebhookSource, bindingId: string, port: string): string {
  return JSON.stringify([webhookSelectionKey(installation), bindingId, port])
}

// Classify each binding once. Multiple routes can share the same output jack.
function signalCards(decl: WebhookDeclarationInventory, settings: Readonly<Record<string, string>>) {
  const byKind = new Map<SignalTriggerKind, WebhookBindingInventory[]>()
  for (const binding of decl.bindings) {
    const kind = signalTransportForBinding(binding)?.id
    if (kind === undefined) continue
    const group = byKind.get(kind) ?? []
    group.push(binding)
    byKind.set(kind, group)
  }
  return SIGNAL_TRIGGER_TRANSPORTS.flatMap((tr) => {
    const matches = byKind.get(tr.id)
    const slots: readonly (WebhookBindingInventory | null)[] = matches ?? [null]
    return slots.map((bound) => {
      const argKey = bound === null ? tr.id : settingKey(decl, bound.id, bound.port)
      const argVal = settings[argKey] ?? tr.defaultArgValue
      const error = signalArgumentError(tr.id, argVal)
      const route: SignalHubBundleRoute | null = bound?.endpointPath ? {
        id: bound.id,
        kind: tr.id,
        endpointUrl: fullEndpointUrl(bound.endpointPath),
        protocol: bound.protocol,
        arg: argVal,
      } : null
      return { tr, bound, argKey, argVal, error, route }
    })
  })
}

export function PatchbayWebhooksDrawer(props: PatchbayWebhooksDrawerProps) {
  const { open, declarations, selectedInstallationId, onSelectInstallation, onClose, onRefreshAll } = props

  const declRank = (d: WebhookDeclarationInventory): number =>
    d.packageId === 'signal-triggers' ? 0 : d.packageId === 'webhook' ? 1 : 2
  const webhookDecls = declarations.filter((d) => isDynamicWebhookPackage(d.packageId) || d.bindings.length > 0)
  const visibleDecls = [...(webhookDecls.length > 0 ? webhookDecls : declarations)].sort(
    (a, b) => declRank(a) - declRank(b),
  )
  const picked = visibleDecls.find((d) => d.installationId === selectedInstallationId) ?? visibleDecls[0] ?? null
  const firstDynamicDecl = visibleDecls.find((d) => d.allowDynamicPorts) ?? null

  const [drawerTab, setDrawerTab] = useState<PatchbayWebhooksDrawerTab>(props.initialTab ?? 'webhooks')
  const tabSyncKey = open && props.initialTab !== undefined ? `${props.initialTab}|${props.tabRequestSeq ?? 0}` : null
  const [wizardChoice, setWizardChoice] = useState(props.initialChoiceId)
  // Saving selects a module for management and logs. Only navigation or an
  // explicit module choice can ask the next trigger to reuse its wiring.
  const [wizardInstallation, setWizardInstallation] = useState(selectedInstallationId)
  const [appliedTabSyncKey, setAppliedTabSyncKey] = useState<string | null>(tabSyncKey)
  if (tabSyncKey !== appliedTabSyncKey) {
    setAppliedTabSyncKey(tabSyncKey)
    setWizardChoice(props.initialChoiceId)
    setWizardInstallation(selectedInstallationId)
    if (tabSyncKey !== null) setDrawerTab(props.initialTab!)
  }
  const chooseInstallation = (id: string) => {
    setWizardInstallation(id)
    onSelectInstallation(id)
  }
  const [logsRefreshSeq, setLogsRefreshSeq] = useState(0)
  const [doc, setDoc] = useState<DeclarationDocument | null>(null)
  const [docBusy, setDocBusy] = useState(false)
  const [docError, setDocError] = useState<string | null>(null)
  const [editError, setEditError] = useState<string | null>(null)

  const [createOpen, setCreateOpen] = useState(false)
  const [createId, setCreateId] = useState('')
  const [createRunId, setCreateRunId] = useState('default')
  const [createManifest, setCreateManifest] = useState('')
  const [createBusy, setCreateBusy] = useState(false)
  const [createError, setCreateError] = useState<string | null>(null)

  const [signalCategory, setSignalCategory] = useState<'all' | SignalTriggerCategory>('all')
  const [signalArgs, setSignalArgs] = useState<Readonly<Record<string, string>>>({})
  const rememberSignal = (installation: WebhookSource, bindingId: string, port: string, value: string) => {
    const key = settingKey(installation, bindingId, port)
    setSignalArgs((current) => ({ ...current, [key]: value }))
  }
  useEffect(() => {
    let epoch = currentSessionEpoch()
    const clear = () => setSignalArgs({})
    const unsubscribe = sessionEpoch.subscribe((next) => {
      if (next !== epoch) clear()
      epoch = next
    })
    window.addEventListener('pagehide', clear)
    return () => {
      unsubscribe()
      window.removeEventListener('pagehide', clear)
    }
  }, [])
  const [signalBusyId, setSignalBusyId] = useState<string | null>(null)

  const mountedRef = useRef(true)
  const docAbortRef = useRef<AbortController | null>(null)
  const activeSelectionRef = useRef<string | null>(null)
  const createGenRef = useRef(0)
  const signalGenRef = useRef(0)
  const signalInFlightRef = useRef(false)

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      docAbortRef.current?.abort()
      createGenRef.current += 1
      signalGenRef.current += 1
      signalInFlightRef.current = false
    }
  }, [])

  useEffect(() => {
    if (!open) return
    const onKey = (event: KeyboardEvent) => {
      if (event.defaultPrevented || event.key !== 'Escape' || event.isComposing || event.keyCode === 229) return
      const activeEl = document.activeElement
      if (
        activeEl instanceof HTMLInputElement
        && activeEl.type === 'search'
        && activeEl.value !== ''
      ) {
        return
      }
      event.preventDefault()
      onClose()
    }
    document.addEventListener('keydown', onKey)
    return () => document.removeEventListener('keydown', onKey)
  }, [open, onClose])

  useEffect(() => {
    if (tabSyncKey !== null) {
      setCreateOpen(false)
      setCreateManifest('')
    }
  }, [tabSyncKey])

  const switchDrawerTab = (nextTab: PatchbayWebhooksDrawerTab) => {
    if (nextTab === drawerTab) return
    setDrawerTab(nextTab)
    setWizardChoice(undefined)
    if (nextTab === 'wizard' || nextTab === 'logs') setCreateOpen(false)
    setCreateManifest('')
  }

  useEffect(() => {
    // Only a signal-triggers installation names a package folder.
    if (!open || !createOpen || drawerTab !== 'signals') {
      setCreateManifest('')
      return
    }
    const existing = declarations.find((d) => d.packageId === 'signal-triggers' && d.manifestPath !== null)?.manifestPath ?? null
    if (existing !== null) {
      setCreateManifest((cur) => cur || existing)
      return
    }
    const ctrl = new AbortController()
    const startEpoch = currentSessionEpoch()
    void apiGet<string | null>(CATALOG_PATH, {
      signal: ctrl.signal,
      decode: extractSignalTriggersManifest,
    }).then((res) => {
      if (!mountedRef.current || ctrl.signal.aborted || !isEpochCurrent(startEpoch)) return
      if (res.ok && res.value !== null) {
        const discovered = res.value
        setCreateManifest((cur) => cur || discovered)
      }
    })
    return () => ctrl.abort()
  }, [open, createOpen, declarations, drawerTab])

  const loadDocument = useCallback(async (sourcePath: string) => {
    docAbortRef.current?.abort()
    const ctrl = new AbortController()
    docAbortRef.current = ctrl
    const startEpoch = currentSessionEpoch()
    setDocBusy(true)
    setDocError(null)
    const res = await apiGet<DeclarationDocument>(
      `${DECLARATION_PATH}?source_path=${encodeURIComponent(sourcePath)}`,
      {
        signal: ctrl.signal,
        decode: (raw) => decodeDeclarationDocument(raw, `GET ${DECLARATION_PATH}`),
      },
    )
    if (!mountedRef.current || ctrl.signal.aborted) return
    if (!isEpochCurrent(startEpoch)) {
      if (docAbortRef.current === ctrl) setDocBusy(false)
      return
    }
    setDocBusy(false)
    if (res.ok) {
      setDoc(res.value)
      setDocError(null)
    } else if (res.error.kind !== 'aborted' && res.error.kind !== 'epoch_stale') {
      setDoc(null)
      setDocError(res.error.message)
    }
  }, [])

  const pickedSourcePath = picked?.sourcePath ?? null
  const pickedRevision = picked?.sourceRevision ?? null
  activeSelectionRef.current = picked ? webhookSelectionKey(picked) : null

  useEffect(() => {
    setEditError(null)
    signalGenRef.current += 1
    signalInFlightRef.current = false
    setSignalBusyId(null)
    if (!open || drawerTab === 'wizard' || drawerTab === 'logs' || pickedSourcePath === null) {
      docAbortRef.current?.abort()
      setDocBusy(false)
      setDoc(null)
      setDocError(null)
      return
    }
    void loadDocument(pickedSourcePath)
  }, [open, drawerTab, pickedSourcePath, pickedRevision, loadDocument])

  if (!open) return null

  const handleEditDeclaration = async (
    change: WebhookEditorChange,
    expectedSourceRevision: string,
  ): Promise<boolean> => {
    if (picked === null) return false
    const targetPath = picked.sourcePath
    const startEpoch = currentSessionEpoch()
    const stillActive = () =>
      mountedRef.current && isEpochCurrent(startEpoch) && activeSelectionRef.current === webhookSelectionKey(picked)
    setEditError(null)
    const readRes = await apiGet<DeclarationDocument>(
      `${DECLARATION_PATH}?source_path=${encodeURIComponent(targetPath)}`,
      { decode: (raw) => decodeDeclarationDocument(raw, `GET ${DECLARATION_PATH}`) },
    )
    if (!stillActive()) return false
    if (!readRes.ok) {
      setDocError(readRes.error.message)
      return false
    }
    const current = readRes.value
    if (expectedSourceRevision !== picked.sourceRevision || !matchesWebhookSource(current, picked)) {
      setEditError(changedWebhookNotice(change))
      onRefreshAll()
      return false
    }
    setDoc(current)
    setDocError(null)
    const edited = await requestEditedText(current.sourceText, change)
    if (!stillActive()) return false
    if (!edited.ok) {
      if (!edited.error.stale) setEditError(edited.error.message)
      return false
    }
    const saved = await apiMutate<DeclarationReceipt>('POST', DECLARATION_PATH, {
      mode: 'save',
      file_name: current.fileName,
      source_text: edited.value,
      expected_source_revision: current.sourceRevision,
    }, { decode: decodeDeclarationReceipt })
    if (!stillActive()) return false
    if (!saved.ok) {
      setEditError(saved.error.message)
      if (saved.error.kind === 'conflict_cas' || saved.error.status === 409) {
        onRefreshAll()
      }
      return false
    }
    setDoc(saved.value.document)
    setDocError(null)
    setEditError(null)
    pushShellToast('트리거 선언을 저장했습니다. Patchbay 잭을 동기화합니다.', 'success')
    onRefreshAll()
    return true
  }

  const handleAddSignalJack = async (transport: SignalTriggerTransportInfo) => {
    if (picked === null || signalInFlightRef.current || signalBusyId !== null) return
    signalInFlightRef.current = true
    const existingIds = new Set(picked.bindings.map((b) => b.id))
    const bindingId = uniqueWebhookName(transport.defaultBindingId, existingIds, '-')
    const identity = picked.bindings[0]?.identity ?? { kind: 'installation' as const }
    const gen = ++signalGenRef.current
    setSignalBusyId(transport.id)
    try {
      await handleEditDeclaration({
        kind: 'add_webhook',
        webhookId: bindingId,
        webhook: {
          direction: 'inbound',
          outputId: transport.defaultPort,
          identity,
          protocol: 'masc_v1',
          secretName: `${bindingId}_key`,
        },
      }, picked.sourceRevision)
    } finally {
      if (signalGenRef.current === gen) {
        signalInFlightRef.current = false
        if (mountedRef.current) setSignalBusyId(null)
      }
    }
  }

  const handleQuickPokeSignal = async (bindingId: string, kind: SignalTriggerKind) => {
    if (picked === null || signalInFlightRef.current || signalBusyId !== null || !picked.enabled || !picked.operatorAuthority) return
    signalInFlightRef.current = true
    const startEpoch = currentSessionEpoch()
    const gen = ++signalGenRef.current
    const stillActive = () =>
      mountedRef.current && signalGenRef.current === gen && isEpochCurrent(startEpoch) && activeSelectionRef.current === webhookSelectionKey(picked)
    setSignalBusyId(`poke:${bindingId}`)
    setEditError(null)
    try {
      const res = await pokeInboundWebhook({
        expectedSourceRevision: picked.sourceRevision,
        installationId: picked.installationId,
        bindingId,
        payload: { trigger_kind: kind, source: 'patchbay_signal_hub' },
      })
      if (!stillActive()) return
      if (!res.ok) {
        if (res.error.kind === 'aborted' || res.error.kind === 'epoch_stale') return
        setEditError(res.error.message)
        return
      }
      pushShellToast(`${bindingId} · ${pokeReceiptLabel(res.value)} · ${res.value.eventId}`, 'success')
      onRefreshAll()
    } finally {
      if (signalGenRef.current === gen) {
        signalInFlightRef.current = false
        if (mountedRef.current) setSignalBusyId(null)
      }
    }
  }

  const handleCreateInstallation = async (event: SyntheticEvent) => {
    event.preventDefault()
    if (createBusy) return
    const id = createId.trim()
    const runId = createRunId.trim() || 'default'
    const manifestPath = createManifest.trim()
    if (!isSafeWebhookComponent(id) || id.includes('.')) {
      setCreateError('설치 ID는 영문·숫자·_- 만 사용할 수 있습니다 (예: signal-hub).')
      return
    }
    if (!isSafeWebhookComponent(runId) || runId.includes('.')) {
      setCreateError('run_id는 영문·숫자·_- 만 사용할 수 있습니다 (예: default).')
      return
    }
    const signals = drawerTab === 'signals'
    if (signals && manifestPath === '') {
      setCreateError('signal-triggers 패키지의 manifest_path (lane.toml 경로)를 입력하세요.')
      return
    }
    const source: WebhookDeclarationSource = signals
      ? { kind: 'manifest', manifestPath }
      : { kind: 'carried', packageName: 'webhook' }
    const startEpoch = currentSessionEpoch()
    const gen = ++createGenRef.current
    setCreateBusy(true)
    setCreateError(null)
    try {
      const fileName = `${id}.toml`
      const sourceText = buildWebhookDeclarationToml({ id, runId, source })
      const res = await apiMutate<DeclarationReceipt>('POST', DECLARATION_PATH, {
        mode: 'create',
        file_name: fileName,
        source_text: sourceText,
      }, { decode: decodeDeclarationReceipt })
      if (!mountedRef.current || createGenRef.current !== gen || !isEpochCurrent(startEpoch)) return
      if (!res.ok) {
        if (res.error.kind === 'aborted' || res.error.kind === 'epoch_stale') return
        setCreateError(res.error.message)
        return
      }
      setCreateOpen(false)
      setCreateId('')
      setCreateManifest('')
      setCreateError(null)
      onSelectInstallation(id)
      pushShellToast(`새 트리거 설치 "${id}" 를 만들었습니다.`, 'success')
      onRefreshAll()
    } finally {
      if (mountedRef.current && createGenRef.current === gen) setCreateBusy(false)
    }
  }

  const cards = picked !== null && drawerTab === 'signals' ? signalCards(picked, signalArgs) : []
  const boundCards = cards.filter(({ bound }) => bound !== null)
  const routes = cards.flatMap(({ route }) => route === null ? [] : [route])
  const bundled = routes.filter(({ kind }) => kind !== 'stdin_pipe')
  const invalidBundle = boundCards.some(({ tr, error, route }) => tr.id !== 'stdin_pipe' && (error !== null || route === null))

  const lockedReason = docBusy
    ? '선언 문서를 읽는 중입니다...'
    : docError !== null
      ? `선언 읽기 실패: ${docError}`
      : null

  return html`
    <section
      className="pb-wh-drawer"
      role="region"
      aria-label="Patchbay 트리거 & Webhook 커넥터 관리"
      data-testid="patchbay-webhooks-drawer"
    >
      <div className="pb-wh-drawer-head">
        <div className="pb-wh-drawer-title-group">
          <${Webhook} size=${18} aria-hidden="true" />
          <h3>신호 연결</h3>
          <span className="pb-wh-drawer-sub">
            Webhook ${WEBHOOK_PROTOCOLS.length}종과 개발·시스템·기기 신호 ${SIGNAL_TRIGGER_TRANSPORTS.length}종을 패치에 연결합니다.
          </span>
        </div>
        <div className="pb-wh-drawer-head-actions">
          ${drawerTab !== 'logs' && html`<a className="pb-btn pb-btn--sm pb-btn--quiet"
            href=${'#' + connectorTimelinePath(drawerTab === 'wizard' && props.wirePatch?.kind === 'saved'
              ? { kind: 'patch', id: props.wirePatch.id }
              : drawerTab !== 'wizard' && picked ? { kind: 'webhook', installation: picked.installationId }
                : { kind: 'service', service: 'webhook' })}>
            ${drawerTab === 'wizard' && props.wirePatch?.kind === 'saved' ? '패치 활동' : 'Webhook 활동'}
          </a>`}
          <button
            type="button"
            className="pb-btn pb-btn--sm pb-btn--quiet"
            disabled=${props.loading}
            onClick=${() => {
              onRefreshAll()
              setLogsRefreshSeq((n) => n + 1)
            }}
            title="Webhook 목록과 Patchbay 잭 새로고침"
          >
            <${RefreshCw} size=${14} aria-hidden="true" /> 새로고침
          </button>
          <button
            type="button"
            className="pb-btn pb-btn--sm pb-btn--quiet"
            data-testid="pb-webhooks-drawer-close"
            onClick=${onClose}
            aria-label="트리거 서랍 닫기"
          >
            <${X} size=${15} aria-hidden="true" /> 닫기
          </button>
        </div>
      </div>

      <div className="pb-wh-mode-tabs" role="tablist" aria-label="트리거 유형 전환">
        <button
          type="button"
          role="tab"
          aria-selected=${drawerTab === 'wizard'}
          className="pb-wh-tab"
          data-active=${drawerTab === 'wizard' ? 'true' : 'false'}
          data-testid="pb-wh-mode-wizard"
          onClick=${() => switchDrawerTab('wizard')}
        >
          <${Sparkles} size=${14} aria-hidden="true" />
          <span>빠른 연결</span>
        </button>
        <button
          type="button"
          role="tab"
          aria-selected=${drawerTab === 'webhooks'}
          className="pb-wh-tab"
          data-active=${drawerTab === 'webhooks' ? 'true' : 'false'}
          data-testid="pb-wh-mode-webhooks"
          onClick=${() => switchDrawerTab('webhooks')}
        >
          <${Webhook} size=${14} aria-hidden="true" />
          <span>Webhook</span>
        </button>
        <button
          type="button"
          role="tab"
          aria-selected=${drawerTab === 'signals'}
          className="pb-wh-tab"
          data-active=${drawerTab === 'signals' ? 'true' : 'false'}
          data-testid="pb-wh-mode-signals"
          onClick=${() => {
            switchDrawerTab('signals')
            if (picked !== null && !picked.allowDynamicPorts && firstDynamicDecl !== null) {
              onSelectInstallation(firstDynamicDecl.installationId)
            }
          }}
        >
          <${Radio} size=${14} aria-hidden="true" />
          <span>기기·시스템</span>
        </button>
        <button
          type="button"
          role="tab"
          aria-selected=${drawerTab === 'logs'}
          className="pb-wh-tab"
          data-active=${drawerTab === 'logs' ? 'true' : 'false'}
          data-testid="pb-wh-mode-logs"
          onClick=${() => switchDrawerTab('logs')}
        >
          <${Activity} size=${14} aria-hidden="true" />
          <span>수발신 기록</span>
        </button>
      </div>

      ${(drawerTab === 'webhooks' || drawerTab === 'logs') && html`<${PatchbayWebhookTunnelStrip} />`}

      ${drawerTab === 'wizard' && html`
        <div key=${tabSyncKey} className="pb-wh-drawer-body">
          ${props.error !== null && html`
            <div className="ap-error" role="alert">목록을 불러오지 못했습니다: ${props.error}</div>
          `}
          <${PatchbayTriggerWizard}
            declarations=${declarations}
            loading=${props.loading}
            preferredInstallationId=${wizardInstallation}
            initialChoiceId=${wizardChoice}
            preferredKeeper=${props.preferredKeeper ?? null}
            keepers=${props.keepers ?? []}
            groups=${props.groups ?? []}
            wirePatch=${props.wirePatch}
            onSelectInstallation=${onSelectInstallation}
            inventoryRead=${props.inventoryRead}
            onRefreshAll=${() => {
              const readId = onRefreshAll()
              setLogsRefreshSeq((n) => n + 1)
              return readId
            }}
            onWireCable=${props.onWireCable}
            onSaveDraftPatch=${props.onSaveDraftPatch}
            onActivatePatch=${props.onActivatePatch}
            onSignalConfigured=${rememberSignal}
            onOpenAdvancedTab=${(tab: 'webhooks' | 'signals' | 'logs') => switchDrawerTab(tab)}
          />
        </div>
      `}

      ${drawerTab === 'logs' && html`
        <div className="pb-wh-drawer-body">
          <${PatchbayTriggerLogsPanel}
            installationIds=${visibleDecls.map((d) => d.installationId)}
            defaultInstallationId=${selectedInstallationId}
            refreshSeq=${logsRefreshSeq}
            onOpenWizard=${() => switchDrawerTab('wizard')}
          />
        </div>
      `}

      ${drawerTab === 'webhooks' && html`
        <div className="pb-wh-protocol-strip" aria-label="지원 Webhook 프로토콜">
          <span className="pb-wh-strip-label">지원 프로토콜 ${WEBHOOK_PROTOCOLS.length}종</span>
          ${WEBHOOK_PROTOCOLS.map((proto) => {
            const info = WEBHOOK_PROTOCOL_INFO[proto]
            return html`
              <span
                key=${proto}
                className="pb-wh-proto-chip"
                title=${`${info.label} · ${info.headerSpec}`}
              >
                ${info.shortLabel}
              </span>
            `
          })}
        </div>
      `}

      ${drawerTab !== 'wizard' && drawerTab !== 'logs' && html`
      <div className="pb-wh-tabs-bar">
        <div className="pb-wh-tabs" role="tablist" aria-label="설치된 트리거/Webhook 모듈">
          ${visibleDecls.map((decl) => {
            const active = picked?.installationId === decl.installationId
            const unready = decl.bindings.filter((b) => b.credentialStatus !== 'ready').length
            const tone = !decl.operatorAuthority ? 'warn' : unready > 0 ? 'err' : decl.bindings.length > 0 ? 'ok' : 'idle'
            return html`
              <button
                key=${decl.installationId}
                type="button"
                role="tab"
                aria-selected=${active}
                className="pb-wh-tab"
                data-active=${active ? 'true' : 'false'}
                data-testid=${`pb-wh-tab-${decl.installationId}`}
                onClick=${() => {
                  setCreateOpen(false)
                  setCreateManifest('')
                  chooseInstallation(decl.installationId)
                }}
              >
                <span className="pb-wh-tab-dot" data-tone=${tone} aria-hidden="true"></span>
                <span className="mono">${decl.installationId}</span>
                <small>${decl.runId} · ${decl.bindings.length}개</small>
              </button>
            `
          })}
        </div>
        <button
          type="button"
          className="pb-btn pb-btn--sm pb-btn--quiet"
          data-testid="pb-wh-create-open"
          onClick=${() => {
            if (createOpen) {
              setCreateOpen(false)
              setCreateManifest('')
            } else {
              setCreateOpen(true)
            }
            setCreateError(null)
          }}
        >
          <${Plus} size=${14} aria-hidden="true" />
          ${createOpen ? '생성 취소' : '새 Webhook / 트리거 설치'}
        </button>
      </div>
      `}

      ${drawerTab !== 'wizard' && drawerTab !== 'logs' && createOpen && html`
        <form
          className="pb-wh-create-form"
          data-testid="pb-wh-create-form"
          onSubmit=${(event: SyntheticEvent) => void handleCreateInstallation(event)}
        >
          <div className="pb-wh-create-grid">
            <label>
              <span>설치 ID (파일명 & Patchbay 이름)</span>
              <input
                type="text"
                className="mono"
                value=${createId}
                placeholder="예: signal-hub"
                disabled=${createBusy}
                onInput=${(event: SyntheticEvent) => setCreateId((event.currentTarget as HTMLInputElement).value)}
              />
            </label>
            <label>
              <span>Run ID</span>
              <input
                type="text"
                className="mono"
                value=${createRunId}
                placeholder="예: default"
                disabled=${createBusy}
                onInput=${(event: SyntheticEvent) => setCreateRunId((event.currentTarget as HTMLInputElement).value)}
              />
            </label>
            ${drawerTab === 'signals'
              ? html`<label className="pb-wh-create-wide">
                  <span>패키지 매니페스트 경로 (manifest_path · signal-triggers)</span>
                  <input
                    type="text"
                    className="mono"
                    value=${createManifest}
                    placeholder="예: ../../packages/signal-triggers-0.1.0/lane.toml"
                    disabled=${createBusy}
                    onInput=${(event: SyntheticEvent) => setCreateManifest((event.currentTarget as HTMLInputElement).value)}
                  />
                </label>`
              : html`<p className="pb-wh-create-wide rack-wh-key-note" data-testid="pb-wh-create-package">
                  서버가 싣는 <code className="mono">webhook</code> 패키지를 씁니다.
                </p>`}
          </div>
          ${createError !== null && html`<div className="ap-error" role="alert">${createError}</div>`}
          <div className="pb-wh-create-foot">
            <span className="rack-wh-key-note">
              <code className="mono">operator_authority = true</code> 가 자동 설정되어 바로 모든 프로토콜 잭과 키 저장이 가능합니다.
            </span>
            <button type="submit" className="pb-btn pb-btn--sm pb-btn--primary" data-testid="pb-wh-create-submit" disabled=${createBusy}>
              ${createBusy ? '생성 중...' : '설치 만들기'}
            </button>
          </div>
        </form>
      `}

      ${drawerTab !== 'wizard' && drawerTab !== 'logs' && props.error !== null && html`
        <div className="ap-error" role="alert">목록을 불러오지 못했습니다: ${props.error}</div>
      `}

      ${drawerTab !== 'wizard' && drawerTab !== 'logs' && !props.loading && visibleDecls.length === 0 && !createOpen && html`
        <div className="pb-wh-empty" data-testid="pb-wh-drawer-empty">
          설치된 모듈이 없습니다. 빠른 연결에서 신호와 대상을 고르면 모듈을 함께 만들 수 있습니다.
          <div style=${{ marginTop: 'var(--sp-2)' }}>
            <button
              type="button"
              className="pb-btn pb-btn--sm pb-btn--primary"
              onClick=${() => switchDrawerTab('wizard')}
            >
              <${Sparkles} size=${14} aria-hidden="true" /> 빠른 연결 열기
            </button>
          </div>
        </div>
      `}

      ${picked !== null && drawerTab === 'webhooks' && html`
        <div className="pb-wh-drawer-body">
          ${docError !== null && html`<div className="ap-error" role="alert">${docError}</div>`}
          ${editError !== null && html`<div className="ap-error" role="alert">${editError}</div>`}
          <${AddonWebhooksPanel}
            key=${picked.installationId}
            fileName=${picked.fileName}
            installationId=${picked.installationId}
            runId=${picked.runId}
            ports=${doc?.webhookPorts ?? null}
            inventory=${picked}
            inventoryState=${props.error !== null ? 'error' : 'ready'}
            inventoryError=${props.error}
            lockedReason=${lockedReason}
            hidePatchbayLink=${true}
            onEditDeclaration=${handleEditDeclaration}
            onRefreshInventory=${onRefreshAll}
            onCredentialProvisioned=${onRefreshAll}
          />
        </div>
      `}

      ${picked !== null && drawerTab === 'signals' && html`
        <div className="pb-wh-drawer-body" data-testid="pb-signal-triggers-hub">
          ${docError !== null && html`<div className="ap-error" role="alert">${docError}</div>`}
          ${editError !== null && html`<div className="ap-error" role="alert">${editError}</div>`}
          ${!picked.allowDynamicPorts && html`
            <div className="rack-wh-banner" data-tone="warn" role="status">
              <span>
                현재 선택된 <code className="mono">${picked.installationId}</code> (${picked.packageId})는 고정 포트 패키지라 동적 트리거 잭을 추가할 수 없습니다.
              </span>
              ${firstDynamicDecl !== null
                ? html`
                    <button
                      type="button"
                      className="btn-primary"
                      onClick=${() => chooseInstallation(firstDynamicDecl.installationId)}
                    >${firstDynamicDecl.installationId} 모듈로 전환</button>
                  `
                : html`
                    <button
                      type="button"
                      className="btn-primary"
                      onClick=${() => {
                        setCreateOpen(true)
                        setCreateError(null)
                      }}
                    >새 트리거 설치 만들기</button>
                  `}
            </div>
          `}
          <div className="rack-wh-banner" data-tone="info" role="note">
            <span>
              <code className="mono">${picked.installationId}</code>에서 잭을 추가하거나 연결별 실행 조건을 정하세요.
              조건은 이 화면에서만 유지됩니다. 복사한 명령에 각 연결의 키를 넣어 실행하세요.
              테스트 신호도 활성 패치에 연결된 Keeper의 작업을 시작할 수 있습니다.
            </span>
            ${bundled.length >= 2 && html`
              <button
                type="button"
                className="pb-btn pb-btn--sm pb-btn--primary"
                data-testid="pb-sig-copy-bundle"
                disabled=${invalidBundle}
                onClick=${() => void copyText(`묶음 실행 스크립트 (${bundled.length}개)`, buildSignalHubBundleCommand(routes))}
              >
                <${Copy} size=${13} aria-hidden="true" />
                묶음 실행 명령 복사 (${bundled.length}개)
              </button>
            `}
            ${invalidBundle && html`<span role="alert">연결별 설정과 수신 주소를 확인하세요.</span>`}
            ${routes.length !== bundled.length && html`<span>로그 파이프는 개별 실행 명령을 사용하세요.</span>`}
          </div>
          <div className="pb-sig-filters" role="tablist" aria-label="시그널 트리거 카테고리 필터">
            <button
              type="button"
              role="tab"
              aria-selected=${signalCategory === 'all'}
              className="pb-wh-tab"
              data-active=${signalCategory === 'all' ? 'true' : 'false'}
              data-testid="pb-sig-filter-all"
              onClick=${() => setSignalCategory('all')}
            >
              전체 <small>${SIGNAL_TRIGGER_TRANSPORTS.length}</small>
            </button>
            ${SIGNAL_TRIGGER_CATEGORIES.map((cat) => {
              const count = SIGNAL_TRIGGER_TRANSPORTS.filter((t) => t.category === cat).length
              const active = signalCategory === cat
              return html`
                <button
                  key=${cat}
                  type="button"
                  role="tab"
                  aria-selected=${active}
                  className="pb-wh-tab"
                  data-active=${active ? 'true' : 'false'}
                  data-testid=${`pb-sig-filter-${cat}`}
                  onClick=${() => setSignalCategory(cat)}
                >
                  ${cat} <small>${count}</small>
                </button>
              `
            })}
            <span className="pb-sig-filter-count">
              연결 ${boundCards.length}개 · ${new Set(boundCards.map(({ tr }) => tr.id)).size} / ${SIGNAL_TRIGGER_TRANSPORTS.length}종
            </span>
          </div>
          <div className="pb-sig-grid">
            ${cards.filter(({ tr }) => signalCategory === 'all' || tr.category === signalCategory).map(({ tr, bound, argKey, argVal, error, route }) => {
              const bridgeCmd = route !== null && error === null
                ? buildSignalBridgeCommand(tr.id, route.endpointUrl, route.protocol, argVal)
                : null
              const anySignalBusy = signalBusyId !== null
              const thisBusy = signalBusyId === tr.id || (bound !== null && signalBusyId === `poke:${bound.id}`)
              const statusInfo = bound !== null ? WEBHOOK_CREDENTIAL_STATUS_INFO[bound.credentialStatus] : null
              const canPoke = bound !== null && bound.credentialStatus === 'ready' && bound.canProvision && picked.enabled && picked.operatorAuthority
              const badgeTone = bound === null
                ? 'idle'
                : !picked.enabled || !picked.operatorAuthority
                  ? 'warn'
                  : statusInfo?.tone === 'ok'
                    ? 'ok'
                    : 'warn'
              const badgeLabel = bound === null
                ? '미연결'
                : !picked.enabled
                  ? `선언 비활성 · out.${bound.port}`
                  : !picked.operatorAuthority
                    ? `operator_authority 필요 · out.${bound.port}`
                    : bound.credentialStatus === 'ready'
                      ? `잭 준비됨 · out.${bound.port}`
                      : `${statusInfo?.label ?? '점검 필요'} · out.${bound.port}`
              return html`
                <article key=${argKey} className="pb-sig-card" data-binding-id=${bound?.id} data-testid=${`pb-sig-card-${tr.id}`}>
                  <div className="pb-sig-head">
                    <div>
                      <span className="pb-wh-proto-tag">${tr.category}</span>
                      <h4>${tr.label}</h4>
                      ${bound !== null && html`<code className="mono">${bound.id}</code>`}
                    </div>
                    <span className="pb-wh-badge" data-tone=${badgeTone}>${badgeLabel}</span>
                  </div>
                  <p className="pb-sig-desc">${tr.summary}</p>
                  <div className="pb-sig-tags">
                    ${tr.examples.map((ex) => html`<span key=${ex} className="pb-wh-proto-tag">${ex}</span>`)}
                  </div>
                  ${bound === null
                    ? html`
                        <div className="pb-sig-actions">
                          <button
                            type="button"
                            className="pb-btn pb-btn--sm pb-btn--primary"
                            data-testid=${`pb-sig-add-${tr.id}`}
                            disabled=${anySignalBusy || lockedReason !== null || !picked.allowDynamicPorts}
                            title=${!picked.allowDynamicPorts ? 'webhook 또는 signal-triggers 설치에서 동적 트리거 잭을 추가할 수 있습니다.' : undefined}
                            onClick=${() => void handleAddSignalJack(tr)}
                          >
                            <${Plus} size=${13} aria-hidden="true" />
                            ${thisBusy ? '추가 중...' : `Patchbay 잭 추가 (out.${tr.defaultPort})`}
                          </button>
                        </div>
                      `
                    : html`
                        <label className="pb-sig-arg">
                          <span>${tr.defaultArgLabel}</span>
                          <input
                            type="text"
                            className="mono"
                            value=${argVal}
                            aria-invalid=${error !== null}
                            placeholder=${tr.defaultArgValue || '비워 두면 전체 감지'}
                            onInput=${(e: SyntheticEvent) => {
                              const next = (e.currentTarget as HTMLInputElement).value
                              rememberSignal(picked, bound.id, bound.port, next)
                            }}
                          />
                        </label>
                        ${error !== null && html`<span className="ap-error" role="alert">${error}</span>`}
                        ${bridgeCmd !== null && html`
                          <pre className="pb-sig-cmd"><code>${bridgeCmd}</code></pre>
                        `}
                        <div className="pb-sig-actions">
                          ${canPoke
                            ? html`
                                <button
                                  type="button"
                                  className="pb-btn pb-btn--sm pb-btn--primary"
                                  data-testid=${`pb-sig-poke-${tr.id}`}
                                  disabled=${anySignalBusy}
                                  onClick=${() => void handleQuickPokeSignal(bound.id, tr.id)}
                                >
                                  <${Zap} size=${13} aria-hidden="true" />
                                  ${thisBusy ? '전송 중...' : '테스트 신호 보내기'}
                                </button>
                              `
                            : !bound.canProvision && bound.identity.kind === 'keeper'
                              ? html`
                                  <a
                                    className="pb-btn pb-btn--sm pb-btn--quiet"
                                    href=${`#/keepers/${encodeURIComponent(bound.identity.keeper)}/config`}
                                  >
                                    소유자 승인 · Keeper Config →
                                  </a>
                                `
                              : html`
                                  <button
                                    type="button"
                                    className="pb-btn pb-btn--sm pb-btn--quiet"
                                    onClick=${() => switchDrawerTab('webhooks')}
                                  >
                                    ${!picked.operatorAuthority ? 'authority 설정하러 가기 →' : '키/상태 확인하러 가기 →'}
                                  </button>
                                `}
                          ${bridgeCmd !== null && html`
                            <button
                              type="button"
                              className="pb-btn pb-btn--sm pb-btn--quiet"
                              onClick=${() => void copyText(`${tr.label} 브리지 명령`, bridgeCmd)}
                            >
                              <${Copy} size=${13} aria-hidden="true" /> 실행 명령 복사
                            </button>
                          `}
                        </div>
                      `}
                </article>
              `
            })}
          </div>
        </div>
      `}
    </section>
  `
}
