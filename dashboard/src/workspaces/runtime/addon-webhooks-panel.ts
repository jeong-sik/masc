/**
 * Lanes → Add-ons & Patchbay inline Webhook drawer: structured Webhook
 * connector management panel.
 *
 * Supports dynamic Patchbay jacks, quick setup
 * presets, copyable curl test commands, localhost HTTPS tunnel notice,
 * live credential readiness, and write-only signing key provisioning.
 */

import { html } from '../../lib/html'
import { useCallback, useEffect, useId, useRef, useState, type SyntheticEvent } from 'react'
import { authSession, canAccessAdmin, canManageWorkspaceContent, currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { connectorTimelinePath, patchbayTriggersPath } from '../../routes/paths'
import { copyWithToast } from '../../shell/copy-with-toast'
import { pushShellToast } from '../../shell/shell-state'
import { WebhookReceipts } from './addon-webhook-receipts'
import type { WebhookProtocol } from './addon-inputs'
import {
  buildWebhookCurlExample,
  DEFAULT_STANDARD_TOLERANCE_SECONDS,
  fullEndpointUrl,
  generateWebhookKey,
  isLocalhostUrl,
  parsePokePayload,
  parseWebhookKey,
  pokeInboundWebhook,
  pokeReceiptLabel,
  webhookConditionLabel,
  type PokeWebhookReceipt,
  protocolShortLabel,
  protocolSignatureGuide,
  provisionInstallationWebhookKey,
  provisionKeeperWebhookKey,
  validateWebhookDraft,
  SIGNAL_TRIGGER_TRANSPORTS,
  WEBHOOK_CREDENTIAL_STATUS_INFO,
  WEBHOOK_PROTOCOL_INFO,
  webhookSupports,
  webhookGuide,
  webhookKeyPrompt,
  webhookTolerance,
  uniqueWebhookName,
  webhookSelectionKey,
  type WebhookEditorChange,
  freeWebhookPort,
  WEBHOOK_PROTOCOLS,
  WEBHOOK_QUICK_PRESETS,
  type WebhookBindingInventory,
  type WebhookDeclarationInventory,
  type WebhookDraft,
  type WebhookKey,
  type WebhookPresetTemplate,
} from './addon-webhooks'
import { eventKeyLabel, eventKeyText, takesEventKey } from './webhook-event-key'
import { conditionRows, type ConditionDraft } from './webhook-condition'
import { WebhookConditionEditor } from './webhook-condition-editor'

export interface AddonWebhooksPanelProps {
  readonly fileName: string
  readonly installationId: string | null
  readonly runId: string | null
  readonly inventory: WebhookDeclarationInventory | null
  readonly inventoryState: 'idle' | 'loading' | 'ready' | 'error'
  readonly inventoryComplete?: boolean
  readonly inventoryError: string | null
  readonly lockedReason: string | null
  readonly hidePatchbayLink?: boolean
  readonly onEditDeclaration: (change: WebhookEditorChange, expectedSourceRevision: string) => Promise<boolean>
  readonly onRefreshInventory: () => void
  readonly onCredentialProvisioned: () => void
}

const DYNAMIC_INBOUND_PORT_SUGGESTIONS = [
  'received',
  'github_event',
  'stripe_event',
  'slack_event',
  'linear_event',
  'hmac_event',
  'token_event',
] as const

const DYNAMIC_OUTBOUND_PORT_SUGGESTIONS = [
  'send',
  'notify_slack',
  'alert_discord',
  'notify_github',
  'trigger_webhook',
] as const

function initialDraft(
  inventory: WebhookDeclarationInventory | null,
  editing: WebhookBindingInventory | null,
  preset?: WebhookPresetTemplate,
): WebhookDraft {
  if (editing !== null) {
    return {
      id: editing.id,
      direction: editing.direction,
      port: editing.port,
      destination: editing.destination ?? '',
      identityKind: editing.identity.kind,
      keeperName: editing.identity.kind === 'keeper' ? editing.identity.keeper : '',
      protocol: editing.protocol,
      secretName: editing.secretName,
      timestampToleranceSeconds: editing.timestampToleranceSeconds !== null
        ? String(editing.timestampToleranceSeconds)
        : '',
      eventKey: eventKeyText(editing.eventKey),
      conditions: conditionRows(editing.deliverWhen),
    }
  }
  const existingBindings = inventory?.bindings ?? []
  const existingIdentity = existingBindings[0]?.identity
  const allowDynamic = inventory?.allowDynamicPorts ?? false
  if (preset !== undefined) {
    const id = uniqueWebhookName(preset.defaultId, new Set(existingBindings.map(b => b.id)), '-')
    const fallbackPort = preset.direction === 'inbound'
      ? (inventory?.availableOutputs[0] ?? 'received')
      : (inventory?.availableActions[0] ?? 'send')
    const port = allowDynamic
      ? freeWebhookPort(preset.defaultPort, preset.direction, existingBindings)
      : fallbackPort
    return {
      id,
      direction: preset.direction,
      port,
      destination: preset.defaultDestination ?? '',
      identityKind: existingIdentity?.kind ?? 'installation',
      keeperName: existingIdentity?.kind === 'keeper' ? existingIdentity.keeper : '',
      protocol: preset.protocol,
      secretName: `${id}_key`,
      timestampToleranceSeconds: webhookTolerance(preset.protocol, preset.direction),
      eventKey: '',
    }
  }
  const defaultOutput = inventory?.availableOutputs[0] ?? 'received'
  return {
    id: '',
    direction: 'inbound',
    port: allowDynamic
      ? freeWebhookPort(WEBHOOK_PROTOCOL_INFO.github_v1.suggestedInboundPort, 'inbound', existingBindings)
      : defaultOutput,
    destination: '',
    identityKind: existingIdentity?.kind ?? 'installation',
    keeperName: existingIdentity?.kind === 'keeper' ? existingIdentity.keeper : '',
    protocol: 'github_v1',
    secretName: '',
    timestampToleranceSeconds: '',
    eventKey: '',
  }
}

export function AddonWebhooksPanel(props: AddonWebhooksPanelProps) {
  const { inventory } = props
  // Identical binding names can refer to a new owner, port or protocol after
  // a reload. Keep drafts across refreshes only for the same declaration.
  const revision = inventory ? webhookSelectionKey(inventory) : props.installationId
  return html`<${WebhookEditor} key=${revision} ...${props} />`
}

function WebhookEditor(props: AddonWebhooksPanelProps) {
  const { inventory } = props
  const [formMode, setFormMode] = useState<'closed' | 'add' | 'edit'>('closed')
  const [editingId, setEditingId] = useState<string | null>(null)
  const [draft, setDraft] = useState<WebhookDraft>(() => initialDraft(inventory, null))
  const editField = (field: 'port' | 'keeperName' | 'secretName' | 'timestampToleranceSeconds' | 'eventKey' | 'destination') =>
    (event: SyntheticEvent) => {
      const value = (event.currentTarget as HTMLInputElement | HTMLSelectElement | HTMLTextAreaElement).value
      setDraft(cur => ({ ...cur, [field]: value }))
    }
  const [formError, setFormError] = useState<string | null>(null)
  const [formBusy, setFormBusy] = useState(false)

  const [keyTargetId, setKeyTargetId] = useState<string | null>(null)
  const [keyValue, setKeyValue] = useState('')
  const [keyVisible, setKeyVisible] = useState(false)
  const [keyGenerated, setKeyGenerated] = useState(false)
  const [keyBusy, setKeyBusy] = useState(false)
  const [keyError, setKeyError] = useState<string | null>(null)
  const keyFormatErrId = useId()
  const keySaveErrId = useId()

  const [curlOpenId, setCurlOpenId] = useState<string | null>(null)
  const [pokeOpenId, setPokeOpenId] = useState<string | null>(null)
  const [pokePayloadText, setPokePayloadText] = useState('{"trigger_kind":"call_poke","message":"Patchbay 즉시 깨우기"}')
  const [pokeBusy, setPokeBusy] = useState(false)
  const [pokeError, setPokeError] = useState<string | null>(null)
  const [pokeReceipt, setPokeReceipt] = useState<PokeWebhookReceipt | null>(null)
  const [confirmRemoveId, setConfirmRemoveId] = useState<string | null>(null)

  const mountedRef = useRef(true)
  const provisionGenRef = useRef(0)
  const pokeGenRef = useRef(0)

  const closeKeyDrawer = useCallback(() => {
    setKeyTargetId(null)
    setKeyValue('')
    setKeyVisible(false)
    setKeyGenerated(false)
    setKeyError(null)
  }, [])

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      provisionGenRef.current += 1
      pokeGenRef.current += 1
    }
  }, [])

  useEffect(() => {
    if (keyTargetId === null) return
    const target = inventory?.bindings.find((b) => b.id === keyTargetId)
    const canSaveTarget = target !== undefined
      && target.canProvision
      && inventory !== null
      && inventory.enabled
      && inventory.operatorAuthority
    if (!canSaveTarget) {
      closeKeyDrawer()
    }
  }, [keyTargetId, inventory, closeKeyDrawer])

  useEffect(() => {
    if (pokeOpenId === null) return
    const target = inventory?.bindings.find((b) => b.id === pokeOpenId)
    const canPokeTarget = target !== undefined
      && target.direction === 'inbound'
      && target.credentialStatus === 'ready'
      && target.canProvision
      && inventory !== null
      && inventory.enabled
      && inventory.operatorAuthority
    if (!canPokeTarget) {
      setPokeOpenId(null)
      setPokeError(null)
      setPokeReceipt(null)
    }
  }, [pokeOpenId, inventory])

  const bindings = inventory?.bindings ?? null

  const incomingCount = bindings?.filter((b) => b.direction === 'inbound').length ?? 0
  const unreadyCount = bindings !== null
    ? bindings.filter((b) => b.credentialStatus !== 'ready').length
    : 0
  const allowDynamicPorts = inventory?.allowDynamicPorts ?? false

  const handlePokeBinding = async (binding: WebhookBindingInventory, event: SyntheticEvent) => {
    event.preventDefault()
    if (pokeBusy || keyBusy || formBusy || inventory === null || !inventory.enabled || !inventory.operatorAuthority) return
    setPokeReceipt(null)
    const payload = parsePokePayload(pokePayloadText)
    if (!payload.ok) {
      setPokeError(payload.error)
      return
    }
    const startEpoch = currentSessionEpoch()
    const gen = ++pokeGenRef.current
    setPokeBusy(true)
    setPokeError(null)
    try {
      const res = await pokeInboundWebhook({
        expectedSourceRevision: inventory.sourceRevision,
        installationId: inventory.installationId,
        bindingId: binding.id,
        payload: payload.value,
      })
      if (!mountedRef.current || pokeGenRef.current !== gen || !isEpochCurrent(startEpoch)) return
      if (!res.ok) {
        if (res.error.kind === 'aborted' || res.error.kind === 'epoch_stale') return
        setPokeError(res.error.message)
        return
      }
      setPokeReceipt(res.value)
      pushShellToast(`${binding.id} (out.${binding.port}) · ${pokeReceiptLabel(res.value)} · ${res.value.eventId}`, 'success')
      props.onCredentialProvisioned()
    } finally {
      if (mountedRef.current && pokeGenRef.current === gen) setPokeBusy(false)
    }
  }

  const openKeyDrawer = (bindingId: string) => {
    setKeyTargetId(bindingId)
    setKeyValue('')
    setKeyVisible(false)
    setKeyGenerated(false)
    setKeyError(null)
  }

  const openAddForm = (preset?: WebhookPresetTemplate) => {
    if (inventory === null) return
    closeKeyDrawer()
    setConfirmRemoveId(null)
    setEditingId(null)
    setDraft(initialDraft(inventory, null, preset))
    setFormError(null)
    setFormMode('add')
  }

  const openEditForm = (binding: WebhookBindingInventory) => {
    closeKeyDrawer()
    setConfirmRemoveId(null)
    setEditingId(binding.id)
    setDraft(initialDraft(inventory, binding))
    setFormError(null)
    setFormMode('edit')
  }

  const closeForm = () => {
    setFormMode('closed')
    setEditingId(null)
    setFormError(null)
  }

  const handleSubmitForm = async (event: SyntheticEvent) => {
    event.preventDefault()
    if (formBusy || keyBusy || pokeBusy || props.lockedReason !== null || inventory === null) return
    const parsed = validateWebhookDraft(draft, bindings ?? [], editingId)
    if (!parsed.ok) {
      setFormError(parsed.error)
      return
    }
    setFormBusy(true)
    setFormError(null)
    try {
      const isEdit = formMode === 'edit' && editingId !== null
      const change: WebhookEditorChange = isEdit
        ? { kind: 'replace_webhook', webhookId: editingId, webhook: parsed.value.spec }
        : { kind: 'add_webhook', webhookId: parsed.value.webhookId, webhook: parsed.value.spec }
      const saved = await props.onEditDeclaration(change, inventory.sourceRevision)
      if (!mountedRef.current) return
      if (saved) {
        closeForm()
        props.onRefreshInventory()
      }
    } finally {
      if (mountedRef.current) setFormBusy(false)
    }
  }

  const handleRemoveBinding = async (webhookId: string) => {
    if (!inventory || formBusy || keyBusy || pokeBusy || props.lockedReason !== null) return
    setFormBusy(true)
    try {
      const saved = await props.onEditDeclaration(
        { kind: 'remove_webhook', webhookId },
        inventory.sourceRevision,
      )
      if (!mountedRef.current) return
      if (saved) {
        setConfirmRemoveId(null)
        if (keyTargetId === webhookId) closeKeyDrawer()
        if (curlOpenId === webhookId) setCurlOpenId(null)
        if (pokeOpenId === webhookId) {
          setPokeOpenId(null)
          setPokeError(null)
          setPokeReceipt(null)
        }
        props.onRefreshInventory()
      }
    } finally {
      if (mountedRef.current) setFormBusy(false)
    }
  }

  const handleEnableOperatorAuthority = async () => {
    if (!inventory || formBusy || keyBusy || pokeBusy || props.lockedReason !== null) return
    setFormBusy(true)
    try {
      const saved = await props.onEditDeclaration({ kind: 'set_operator_authority', operatorAuthority: true }, inventory.sourceRevision)
      if (!mountedRef.current) return
      if (saved) props.onRefreshInventory()
    } finally {
      if (mountedRef.current) setFormBusy(false)
    }
  }

  const handleProvisionKey = async (binding: WebhookBindingInventory, key: WebhookKey) => {
    if (keyBusy || inventory === null) return
    const startEpoch = currentSessionEpoch()
    const gen = ++provisionGenRef.current
    setKeyBusy(true)
    setKeyError(null)
    try {
      const req = {
        installationId: inventory.installationId,
        bindingId: binding.id,
        expectedSourceRevision: inventory.sourceRevision,
        key,
      }
      const res = binding.identity.kind === 'installation'
        ? await provisionInstallationWebhookKey(req)
        : await provisionKeeperWebhookKey(binding.identity.keeper, req)
      if (!mountedRef.current || provisionGenRef.current !== gen || !isEpochCurrent(startEpoch)) return
      if (!res.ok) {
        if (res.error.kind === 'aborted' || res.error.kind === 'epoch_stale') return
        setKeyError(res.error.message)
        if (res.error.kind === 'conflict_cas' || res.error.status === 409) {
          props.onRefreshInventory()
        }
        return
      }
      closeKeyDrawer()
      pushShellToast(`Webhook "${binding.id}" 서명 키를 저장했습니다.`, 'success')
      props.onRefreshInventory()
      props.onCredentialProvisioned()
    } finally {
      if (mountedRef.current && provisionGenRef.current === gen) setKeyBusy(false)
    }
  }

  const portChoices = draft.direction === 'inbound'
    ? (inventory?.availableOutputs ?? ['received'])
    : (inventory?.availableActions ?? ['send'])
  const draftProtocolInfo = webhookGuide(draft.protocol, draft.direction)
  const draftTakesEventKey = draft.direction === 'inbound' && takesEventKey(draft.protocol)
  const otherBindings = (bindings ?? []).filter(b => b.id !== editingId)
  const sharedPort = draft.direction === 'inbound' && otherBindings.some(b =>
    b.direction === draft.direction && b.port === draft.port.trim())
  const protocolOptions = WEBHOOK_PROTOCOLS.filter((p) =>
    webhookSupports(p, draft.direction),
  )
  const portListId = `wh-ports-${props.installationId ?? 'decl'}-${draft.direction}`
  const portSuggestions = draft.direction === 'inbound'
    ? [...new Set([...portChoices, ...DYNAMIC_INBOUND_PORT_SUGGESTIONS])]
    : [...new Set([...portChoices, ...DYNAMIC_OUTBOUND_PORT_SUGGESTIONS])]

  const session = authSession.value
  const canSetup = !props.hidePatchbayLink && canManageWorkspaceContent(session)
  const anyInboundLocalhost = bindings !== null
    && bindings.some((b) => b.endpointPath !== null && isLocalhostUrl(fullEndpointUrl(b.endpointPath)))

  return html`
    <div className="rack-webhooks" data-testid="addon-webhooks-panel">
      ${session !== null && props.installationId && props.runId && html`
        <${WebhookReceipts} key=${JSON.stringify([currentSessionEpoch(), props.installationId, props.runId])}
          installationId=${props.installationId} runId=${props.runId} />
      `}
      <div className="rack-webhooks-head">
        <div>
          <bdi className="mono">${props.fileName}</bdi> 기준${bindings !== null && ` · 수신 ${incomingCount} · 발신 ${bindings.length - incomingCount}`}
          ${allowDynamicPorts && html` · <span className="rack-wh-chip">멀티포트 Patchbay 지원</span>`}
          ${bindings !== null && bindings.length > 0 && (unreadyCount === 0
            ? html` · <span className="rack-wh-pill" data-tone="ok">모든 키 준비됨</span>`
            : html` · <span className="rack-wh-pill" data-tone="err">키 점검 필요 ${unreadyCount}건</span>`)}
        </div>
        <div className="rack-webhooks-head-actions">
          ${canSetup && html`
            <a
              className="btn-primary"
              data-testid="addon-webhook-open-wizard"
              href=${`#${patchbayTriggersPath('wizard', props.installationId)}`}
            >빠른 연결</a>
            <a
              className="btn-ghost"
              data-testid="addon-webhook-open-logs"
              href=${`#${patchbayTriggersPath('logs', props.installationId)}`}
            >수발신 기록</a>
          `}
          <button
            type="button"
            className="btn-ghost"
            data-testid="addon-webhook-add-btn"
            disabled=${props.lockedReason !== null || formBusy || keyBusy || pokeBusy || (inventory === null && formMode !== 'add')}
            title=${props.lockedReason ?? (inventory === null ? 'Webhook 상태를 먼저 불러와야 연결을 추가할 수 있습니다.' : undefined)}
            onClick=${() => formMode === 'add' ? closeForm() : openAddForm()}
          >${formMode === 'add' ? '추가 닫기' : '+ Webhook 연결 추가'}</button>
        </div>
      </div>

      ${canSetup && allowDynamicPorts && html`
        <div className="rack-wh-banner" data-tone="info" role="note">
          <span>
            <strong>빠른 연결</strong>에서 Webhook ${WEBHOOK_PROTOCOLS.length}종과 개발·시스템·기기 신호 ${SIGNAL_TRIGGER_TRANSPORTS.length}종 중 하나를 고르고 Keeper와 연결할 패치를 확인하세요.
          </span>
        </div>
      `}

      ${props.inventoryState === 'ready' && props.inventoryComplete === false && html`
        <div className="rack-wh-banner" data-tone="warn" role="status" data-testid="addon-webhook-incomplete-banner">
          일부 Add-on 선언 파일을 읽지 못해 누락된 Webhook 상태가 있을 수 있습니다.
        </div>
      `}

      ${props.lockedReason === null && inventory !== null && html`
        <div className="rack-wh-presets" aria-label="빠른 Webhook 프리셋">
          <span className="rack-wh-presets-label">빠른 추가</span>
          ${WEBHOOK_QUICK_PRESETS.map((preset) => html`
            <button
              key=${preset.key}
              type="button"
              className="btn-ghost rack-wh-preset-btn"
              data-testid=${`webhook-preset-${preset.key}`}
              disabled=${formBusy || keyBusy || pokeBusy}
              onClick=${() => openAddForm(preset)}
            >+ ${preset.label}</button>
          `)}
        </div>
      `}
      ${inventory !== null && !inventory.operatorAuthority && html`
        <div className="rack-wh-banner" data-tone="warn" role="status" data-testid="addon-webhook-authority-banner">
          <span>
            이 선언에 <span className="mono">operator_authority = true</span> 가 꺼져 있어 모든 Webhook 서명 검증과 발신이 차단됩니다.
          </span>
          <button
            type="button"
            className="btn-primary"
            data-testid="addon-webhook-enable-authority"
            disabled=${props.lockedReason !== null || formBusy || keyBusy || pokeBusy}
            onClick=${() => void handleEnableOperatorAuthority()}
          >operator_authority 켜기</button>
        </div>
      `}

      ${anyInboundLocalhost && html`
        <div className="rack-wh-banner" data-tone="info" role="note">
          <span>
            현재 로컬 주소(<code className="mono">127.0.0.1 / localhost</code>)로 열려 있습니다. GitHub·Stripe·Slack 같은 외부 서비스에서 수신하려면 Cloudflare Tunnel·ngrok·Tailscale Funnel 등 HTTPS 공개 URL을 연결하고, 로컬 동작은 각 항목의 <strong>curl 테스트</strong>로 바로 검증하세요.
          </span>
        </div>
      `}

      ${props.inventoryState === 'error' && props.inventoryError !== null && html`
        <div className="ap-error" role="alert">Webhook 상태 조회 실패: ${props.inventoryError}</div>
      `}

      ${bindings !== null && bindings.length === 0 && formMode === 'closed' && html`
        <div className="dtable-absent" data-testid="addon-webhooks-empty">
          선언된 Webhook 연결이 없습니다. 위의 <strong>빠른 추가</strong> 또는 <strong>+ Webhook 연결 추가</strong>로 GitHub·Stripe·Slack·Discord·Linear·범용 HMAC·Bearer 연결을 추가하세요.
        </div>
      `}

      ${bindings !== null && bindings.length > 0 && html`
        <ul className="rack-wh-list" aria-label="저장된 Webhook 연결">
          ${bindings.map((binding) => {
            const statusInfo = WEBHOOK_CREDENTIAL_STATUS_INFO[binding.credentialStatus]
            const protoInfo = webhookGuide(binding.protocol, binding.direction)
            const prompt = webhookKeyPrompt(protoInfo.keyMode)
            const activityLink = canAccessAdmin(session) && inventory
              ? '#' + connectorTimelinePath({ kind: 'webhook', installation: inventory.installationId, binding: binding.id })
              : null
            const keyOpen = keyTargetId === binding.id
            const curlOpen = curlOpenId === binding.id
            const canSaveKeyNow = binding.canProvision && inventory !== null && inventory.enabled && inventory.operatorAuthority
            const key = keyValue !== '' ? parseWebhookKey(binding.protocol, keyValue) : null
            const fullUrl = binding.endpointPath !== null ? fullEndpointUrl(binding.endpointPath) : null
            const curlSnippet = fullUrl !== null
              ? buildWebhookCurlExample(binding.protocol, fullUrl, binding.timestampToleranceSeconds)
              : null
            return html`
              <li key=${binding.id} className="rack-wh-item" data-webhook-id=${binding.id} data-credential-status=${binding.credentialStatus}>
                <div className="rack-wh-row-top">
                  <div className="rack-wh-row-title">
                    <span className="rack-wh-dir" data-direction=${binding.direction}>${binding.direction === 'inbound' ? '수신' : '발신'}</span>
                    <bdi className="mono">${binding.id}</bdi>
                    <span className="rack-wh-port">${binding.direction === 'inbound' ? '출력' : '동작'} <bdi className="mono">${binding.port}</bdi></span>
                  </div>
                  <div className="rack-wh-row-badges">
                    <span className="rack-wh-chip" title=${protoInfo.providers.join(', ')}>${protocolShortLabel(binding.protocol)} · <span className="mono">${binding.protocol}</span></span>
                    <span className="rack-wh-chip" title=${binding.identity.kind === 'installation' ? undefined : binding.identity.keeper}>
                      ${binding.identity.kind === 'installation' ? '설치 공용' : html`Keeper <bdi className="mono">${binding.identity.keeper}</bdi>`}
                    </span>
                    <span className="rack-wh-pill" data-tone=${statusInfo.tone} title=${statusInfo.detail}>${statusInfo.label}</span>
                  </div>
                </div>

                <div className="rack-wh-meta">
                  ${fullUrl !== null && html`
                    <div className="rack-wh-meta-line">
                      <span className="rack-wh-meta-k">수신 URL</span>
                      <code className="mono rack-wh-code">POST ${fullUrl}</code>
                      <button type="button" className="btn-ghost rack-wh-mini" onClick=${() => void copyWithToast('수신 URL', fullUrl)}>복사</button>
                    </div>
                  `}
                  ${binding.destination !== null && html`
                    <div className="rack-wh-meta-line">
                      <span className="rack-wh-meta-k">발신 대상</span>
                      <code className="mono rack-wh-code">${binding.destination}</code>
                    </div>
                  `}
                  <div className="rack-wh-meta-line">
                    <span className="rack-wh-meta-k">서명 규격</span>
                    <span>${protocolSignatureGuide(binding.protocol, binding.timestampToleranceSeconds, binding.direction)} · secret <bdi className="mono">${binding.secretName}</bdi></span>
                  </div>
                  ${webhookConditionLabel(binding.deliverWhen) !== null && html`
                    <div className="rack-wh-meta-line">
                      <span className="rack-wh-meta-k">전달 조건</span>
                      <code className="mono rack-wh-code">${webhookConditionLabel(binding.deliverWhen)}</code>
                    </div>
                  `}
                  ${eventKeyLabel(binding.eventKey) !== null && html`
                    <div className="rack-wh-meta-line">
                      <span className="rack-wh-meta-k">같은 알림으로 볼 칸</span>
                      <code className="mono rack-wh-code">${eventKeyLabel(binding.eventKey)}</code>
                    </div>
                  `}
                  <div className="rack-wh-meta-line">
                    <span className="rack-wh-meta-k">호환 서비스</span>
                    <span>${protoInfo.providers.join(' · ')}</span>
                  </div>
                  <div className="rack-wh-meta-line">
                    <span className="rack-wh-meta-k">Patchbay</span>
                    <code className="mono rack-wh-code">${binding.patchbayJack}</code>
                    <button type="button" className="btn-ghost rack-wh-mini" onClick=${() => void copyWithToast('Patchbay 잭', binding.patchbayJack)}>복사</button>
                  </div>
                  ${binding.credentialStatus !== 'ready' && html`
                    <div className="rack-wh-status-hint" data-tone=${statusInfo.tone}>${statusInfo.detail}</div>
                  `}
                </div>

                <div className="rack-wh-actions">
                  ${activityLink && html`<a className="btn-ghost" href=${activityLink}
                    aria-label=${binding.id + ' 활동 보기'}>활동 보기</a>`}
                  ${canSaveKeyNow && html`
                    <button
                      type="button"
                      className=${binding.credentialStatus === 'ready' ? 'btn-ghost' : 'btn-primary'}
                      data-testid=${`webhook-key-btn-${binding.id}`}
                      disabled=${keyBusy || formBusy || pokeBusy}
                      onClick=${() => keyOpen ? closeKeyDrawer() : openKeyDrawer(binding.id)}
                    >${keyOpen ? '키 입력 닫기' : binding.credentialStatus === 'ready' ? '키 교체' : '키 설정'}</button>
                  `}
                  ${curlSnippet !== null && html`
                    <button
                      type="button"
                      className="btn-ghost"
                      data-testid=${`webhook-curl-btn-${binding.id}`}
                      onClick=${() => setCurlOpenId((cur) => cur === binding.id ? null : binding.id)}
                    >${curlOpen ? 'curl 닫기' : 'curl 테스트'}</button>
                  `}
                  ${binding.direction === 'inbound' && binding.credentialStatus === 'ready' && canSaveKeyNow && html`
                    <button
                      type="button"
                      className="btn-primary"
                      data-testid=${`webhook-poke-btn-${binding.id}`}
                      disabled=${pokeBusy || keyBusy || formBusy}
                      onClick=${() => {
                        setPokeError(null)
                        setPokeReceipt(null)
                        setPokeOpenId((cur) => cur === binding.id ? null : binding.id)
                      }}
                    >${pokeOpenId === binding.id ? '테스트 닫기' : '신호 테스트'}</button>
                  `}
                  ${!binding.canProvision && binding.identity.kind === 'keeper' && html`
                    <a
                      className="btn-ghost"
                      data-testid=${`webhook-owner-link-${binding.id}`}
                      href=${`#/keepers/${encodeURIComponent(binding.identity.keeper)}/config`}
                    >소유자 승인 · Keeper Config →</a>
                  `}
                  <button
                    type="button"
                    className="btn-ghost"
                    data-testid=${`webhook-edit-btn-${binding.id}`}
                    disabled=${props.lockedReason !== null || formBusy || keyBusy || pokeBusy}
                    onClick=${() => openEditForm(binding)}
                  >편집</button>
                  ${confirmRemoveId === binding.id
                    ? html`
                        <button
                          type="button"
                          className="btn-ghost rack-wh-danger"
                          data-testid=${`webhook-remove-confirm-${binding.id}`}
                          disabled=${props.lockedReason !== null || formBusy || keyBusy || pokeBusy}
                          onClick=${() => void handleRemoveBinding(binding.id)}
                        >삭제 확인</button>
                        <button type="button" className="btn-ghost" disabled=${formBusy || keyBusy || pokeBusy} onClick=${() => setConfirmRemoveId(null)}>취소</button>
                      `
                    : html`
                        <button
                          type="button"
                          className="btn-ghost"
                          data-testid=${`webhook-remove-btn-${binding.id}`}
                          disabled=${props.lockedReason !== null || formBusy || keyBusy || pokeBusy}
                          onClick=${() => setConfirmRemoveId(binding.id)}
                        >삭제</button>
                      `}
                </div>

                ${pokeOpenId === binding.id && binding.direction === 'inbound' && html`
                  <form
                    className="rack-wh-key-drawer"
                    data-testid=${`webhook-poke-form-${binding.id}`}
                    onSubmit=${(event: SyntheticEvent) => void handlePokeBinding(binding, event)}
                  >
                    <div className="rack-wh-key-head">
                      <strong>${binding.id} 신호 테스트 (out.${binding.port})</strong>
                      <span className="rack-wh-key-note">실제 신호를 보냅니다. 접수 후 Keeper가 깨어날지는 활성 패치와 케이블 설정에 달려 있습니다. 통과 기록은 Patchbay에서 확인하세요. 입력을 비워 두면 기본 <code className="mono">call_poke</code> 페이로드로 전송합니다.</span>
                    </div>
                    <div className="rack-wh-key-row">
                      <input
                        type="text"
                        className="mono"
                        aria-label=${`${binding.id} 찌르기 JSON 페이로드`}
                        spellCheck=${false}
                        autoCapitalize="off"
                        placeholder="비워 두면 기본 call_poke 페이로드 전송"
                        value=${pokePayloadText}
                        disabled=${pokeBusy}
                        onInput=${(event: SyntheticEvent) => {
                          setPokePayloadText((event.currentTarget as HTMLInputElement).value)
                          setPokeError(null)
                        }}
                      />
                      <button
                        type="submit"
                        className="btn-primary"
                        data-testid=${`webhook-poke-submit-${binding.id}`}
                        disabled=${pokeBusy}
                      >${pokeBusy ? '전송 중...' : '테스트 신호 보내기'}</button>
                    </div>
                    ${pokeReceipt !== null && html`
                      <div className="rack-wh-key-note" data-testid=${`webhook-poke-receipt-${binding.id}`}>
                        마지막 요청 · ${pokeReceiptLabel(pokeReceipt)} · <code className="mono">${pokeReceipt.eventId}</code>
                        ${activityLink && html`<a href=${activityLink}>이 연결의 타임라인 열기 →</a>`}
                      </div>
                    `}
                    ${pokeError !== null && html`<div className="ap-error" role="alert">${pokeError}</div>`}
                  </form>
                `}

                ${curlOpen && curlSnippet !== null && html`
                  <div className="rack-wh-curl-box" data-testid=${`webhook-curl-box-${binding.id}`}>
                    <div className="rack-wh-key-head">
                      <strong>${binding.id} 로컬 테스트 명령 (${binding.protocol})</strong>
                      <button type="button" className="btn-ghost rack-wh-mini" onClick=${() => void copyWithToast('curl 명령', curlSnippet)}>명령 복사</button>
                    </div>
                    <pre className="rack-wh-curl-pre" tabIndex=${0} role="region" aria-label="Webhook 테스트 cURL 명령"><code>${curlSnippet}</code></pre>
                  </div>
                `}

                ${keyOpen && canSaveKeyNow && (() => {
                  const keyFormatInvalid = key !== null && !key.ok
                  const keyInvalid = keyFormatInvalid || keyError !== null
                  const keyDescribedBy = [
                    keyFormatInvalid ? keyFormatErrId : null,
                    keyError !== null ? keySaveErrId : null,
                  ].filter((id): id is string => id !== null).join(' ') || undefined
                  return html`
                    <form
                      className="rack-wh-key-drawer"
                      data-testid=${`webhook-key-form-${binding.id}`}
                      onSubmit=${(event: SyntheticEvent) => {
                        event.preventDefault()
                        if (key?.ok) void handleProvisionKey(binding, key.value)
                      }}
                    >
                      <div className="rack-wh-key-head">
                        <strong>${binding.id} 서명 키 저장 (Write-only)</strong>
                        <span className="rack-wh-key-note">저장된 키는 다시 표시되지 않습니다.</span>
                      </div>
                      <div className="rack-wh-key-note">${protoInfo.keyHint}</div>
                      <div className="rack-wh-key-row">
                        <input
                          type=${keyVisible ? 'text' : 'password'}
                          className="mono"
                          autoComplete="off"
                          spellCheck=${false}
                          aria-label=${`${binding.id} 서명 키`}
                          aria-invalid=${keyInvalid ? 'true' : undefined}
                          aria-describedby=${keyDescribedBy}
                          placeholder=${protoInfo.keyPlaceholder}
                          value=${keyValue}
                          disabled=${keyBusy}
                          onInput=${(event: SyntheticEvent) => {
                            setKeyValue((event.currentTarget as HTMLInputElement).value)
                            setKeyGenerated(false)
                            setKeyError(null)
                          }}
                        />
                        <button type="button" className="btn-ghost" disabled=${keyBusy} onClick=${() => setKeyVisible((v) => !v)}>
                          ${keyVisible ? '숨기기' : '보기'}
                        </button>
                        ${prompt.action && html`<button
                          type="button"
                          className="btn-ghost"
                          data-testid=${`webhook-key-generate-${binding.id}`}
                          disabled=${keyBusy}
                          onClick=${() => {
                            const generated = generateWebhookKey(binding.protocol)
                            setKeyValue(generated)
                            setKeyVisible(true)
                            setKeyGenerated(true)
                            setKeyError(null)
                          }}
                        >${prompt.action}</button>`}
                        ${key?.ok && html`
                          <button type="button" className="btn-ghost" disabled=${keyBusy} onClick=${() => void copyWithToast('서명 키', key.value)}>
                            키 복사
                          </button>
                        `}
                      </div>
                      ${keyGenerated && html`
                        <div className="rack-wh-key-note">${prompt.hint}</div>
                      `}
                      ${keyFormatInvalid && html`<div id=${keyFormatErrId} className="rack-reason">${key.error}</div>`}
                      ${keyError !== null && html`<div id=${keySaveErrId} className="ap-error" role="alert">${keyError}</div>`}
                      <div className="rack-wh-key-foot">
                        <button type="button" className="btn-ghost" disabled=${keyBusy} onClick=${closeKeyDrawer}>취소</button>
                        <button
                          type="submit"
                          className="btn-primary"
                          data-testid=${`webhook-key-submit-${binding.id}`}
                          disabled=${keyBusy || !key?.ok}
                        >${keyBusy ? '저장 중...' : '키 저장'}</button>
                      </div>
                    </form>
                  `
                })()}
              </li>
            `
          })}
        </ul>
      `}

      ${formMode !== 'closed' && html`
        <form className="rack-wh-form" data-testid="addon-webhook-editor-form" onSubmit=${(event: SyntheticEvent) => void handleSubmitForm(event)}>
          <div className="rack-wh-form-head">
            <strong>${formMode === 'edit' ? `Webhook 연결 편집 · ${editingId}` : '새 Webhook 연결 추가'}</strong>
          </div>
          <div className="rack-wh-form-grid">
            <label>
              <span>연결 ID</span>
              <input
                type="text"
                className="mono"
                spellCheck=${false}
                autoCapitalize="off"
                value=${draft.id}
                placeholder="예: github-pr"
                disabled=${formBusy || formMode === 'edit'}
                onInput=${(event: SyntheticEvent) => {
                  const id = (event.currentTarget as HTMLInputElement).value
                  setDraft((cur) => ({
                    ...cur,
                    id,
                    secretName: cur.secretName === '' || cur.secretName === `${cur.id}_key` ? (id ? `${id}_key` : '') : cur.secretName,
                  }))
                }}
              />
            </label>
            <label>
              <span>방향</span>
              <select
                value=${draft.direction}
                disabled=${formBusy}
                onChange=${(event: SyntheticEvent) => {
                  const direction = (event.currentTarget as HTMLSelectElement).value as 'inbound' | 'outbound'
                  setDraft((cur) => {
                    const nextProtocol: WebhookProtocol = !webhookSupports(cur.protocol, direction)
                      ? 'github_v1'
                      : cur.protocol
                    const info = WEBHOOK_PROTOCOL_INFO[nextProtocol]
                    const nextPort = allowDynamicPorts
                      ? freeWebhookPort(direction === 'inbound' ? info.suggestedInboundPort : info.suggestedOutboundPort, direction, otherBindings)
                      : (direction === 'inbound' ? (inventory?.availableOutputs[0] ?? 'received') : (inventory?.availableActions[0] ?? 'send'))
                    const nextTol = webhookTolerance(nextProtocol, direction)
                    return { ...cur, direction, protocol: nextProtocol, port: nextPort, timestampToleranceSeconds: nextTol }
                  })
                }}
              >
                <option value="inbound">수신 (inbound → Patchbay 출력)</option>
                <option value="outbound">발신 (outbound ← Patchbay 액션)</option>
              </select>
            </label>
            <label>
              <span>${draft.direction === 'inbound' ? '출력 포트 (output_id)' : '동작 포트 (action_id)'}</span>
              ${allowDynamicPorts || portChoices.length === 0
                ? html`
                    <input
                      type="text"
                      className="mono"
                      list=${portListId}
                      spellCheck=${false}
                      autoCapitalize="off"
                      value=${draft.port}
                      placeholder=${draft.direction === 'inbound' ? '예: github_pr' : '예: notify_slack'}
                      disabled=${formBusy}
                      onInput=${editField('port')}
                    />
                    <datalist id=${portListId}>
                      ${portSuggestions.map((port) => html`<option key=${port} value=${port} />`)}
                    </datalist>
                  `
                : html`
                    <select
                      className="mono"
                      value=${draft.port}
                      disabled=${formBusy}
                      onChange=${editField('port')}
                    >
                      ${portChoices.map((port) => html`<option key=${port} value=${port}>${port}</option>`)}
                    </select>
                  `}
            </label>
            <label>
              <span>서명 프로토콜</span>
              <select
                className="mono"
                value=${draft.protocol}
                disabled=${formBusy}
                onChange=${(event: SyntheticEvent) => {
                  const protocol = (event.currentTarget as HTMLSelectElement).value as WebhookProtocol
                  setDraft((cur) => {
                    const defaultPort = (p: WebhookProtocol) => {
                      const info = WEBHOOK_PROTOCOL_INFO[p]
                      const suggested = cur.direction === 'inbound' ? info.suggestedInboundPort : info.suggestedOutboundPort
                      return freeWebhookPort(suggested, cur.direction, otherBindings)
                    }
                    const port = allowDynamicPorts && formMode === 'add' && cur.port === defaultPort(cur.protocol)
                      ? defaultPort(protocol) : cur.port
                    const nextTol = webhookTolerance(protocol, cur.direction)
                    return { ...cur, protocol, port, timestampToleranceSeconds: nextTol }
                  })
                }}
              >
                ${protocolOptions.map((proto) => html`
                  <option key=${proto} value=${proto}>${webhookGuide(proto, draft.direction).label}</option>
                `)}
              </select>
            </label>
            <label>
              <span>소유 주체 (identity)</span>
              <select
                value=${draft.identityKind}
                disabled=${formBusy}
                onChange=${(event: SyntheticEvent) => {
                  const identityKind = (event.currentTarget as HTMLSelectElement).value as 'installation' | 'keeper'
                  setDraft((cur) => ({ ...cur, identityKind }))
                }}
              >
                <option value="installation">설치 공용 (installation)</option>
                <option value="keeper">특정 Keeper 전용 (keeper)</option>
              </select>
            </label>
            ${draft.identityKind === 'keeper' && html`
              <label>
                <span>Keeper 이름</span>
                <input
                  type="text"
                  className="mono"
                  spellCheck=${false}
                  autoCapitalize="off"
                  value=${draft.keeperName}
                  placeholder="예: maker"
                  disabled=${formBusy}
                  onInput=${editField('keeperName')}
                />
              </label>
            `}
            <label>
              <span>시크릿 이름 (secret_name)</span>
              <input
                type="text"
                className="mono"
                spellCheck=${false}
                autoCapitalize="off"
                value=${draft.secretName}
                placeholder="예: github_pr_key"
                disabled=${formBusy}
                onInput=${editField('secretName')}
              />
            </label>
            ${draft.direction === 'inbound' && (draftProtocolInfo.toleranceMode === 'required' || draftProtocolInfo.toleranceMode === 'optional') && html`
              <label>
                <span>${draftProtocolInfo.toleranceMode === 'required' ? '타임스탬프 허용 오차(초)' : '타임스탬프 허용 오차(초 · 선택)'}</span>
                <input
                  type="number"
                  min="1"
                  step="1"
                  className="mono"
                  placeholder=${draftProtocolInfo.toleranceMode === 'optional' ? '비워 두면 생략' : String(DEFAULT_STANDARD_TOLERANCE_SECONDS)}
                  value=${draft.timestampToleranceSeconds}
                  disabled=${formBusy}
                  onInput=${editField('timestampToleranceSeconds')}
                />
              </label>
            `}
            ${draftTakesEventKey && html`
              <label className="rack-wh-form-wide">
                <span>같은 알림으로 볼 칸 (event_key · 선택)</span>
                <textarea
                  className="mono"
                  rows="3"
                  value=${draft.eventKey}
                  placeholder=${'예:\n/orderId\n/status'}
                  disabled=${formBusy}
                  onInput=${editField('eventKey')}
                />
              </label>
            `}
            ${draft.direction === 'outbound' && html`
              <label className="rack-wh-form-wide">
                <span>발신 대상 HTTPS URL</span>
                <input
                  type="url"
                  className="mono"
                  spellCheck=${false}
                  autoCapitalize="off"
                  value=${draft.destination}
                  placeholder=${draftProtocolInfo.destinationPlaceholder}
                  disabled=${formBusy}
                  onInput=${editField('destination')}
                />
              </label>
            `}
          </div>
          ${draft.direction === 'inbound' && html`
            <${WebhookConditionEditor} rows=${draft.conditions ?? []} disabled=${formBusy}
              onChange=${(conditions: readonly ConditionDraft[]) => {
                setFormError(null)
                setDraft(current => ({ ...current, conditions }))
              }} />
          `}
          <div className="rack-wh-key-note">
            <strong>${draftProtocolInfo.shortLabel}</strong> · 호환: ${draftProtocolInfo.providers.join(', ')} · 규격: <span className="mono">${draftProtocolInfo.headerSpec}</span>
          </div>
          ${draftTakesEventKey && html`
            <div className="rack-wh-key-note">
              본문 경로를 한 줄에 하나씩 적으세요. 이름 끝 공백과 줄바꿈은 JSON 문자열로 적으세요.
              모든 칸에 정수나 내용이 있는 문자열이 있으면 그 값들로 중복을 판단합니다.
              주문 번호만 적으면 결제와 취소가 한 알림이 됩니다.
              이 기준을 쓸 수 없으면 발신자 ID를 씁니다. 빈 문자열이 전달 조건에 맞아도 마찬가지입니다.
              두 기준이 다 없으면 알림이 올 때마다 새로 받습니다.
            </div>
          `}
          ${sharedPort && html`
            <div className="rack-wh-key-note" role="status">같은 포트의 연결은 배선을 공유합니다. 기존 대상도 이벤트를 받습니다.</div>
          `}
          ${allowDynamicPorts && html`
            <div className="rack-wh-key-note">
              포트 이름(<code className="mono">${draft.direction === 'inbound' ? `out.${draft.port || '<port>'}` : `in.act:${draft.port || '<port>'}`}</code>)을 자유롭게 지정해 하나의 Webhook 선언에서 여러 Patchbay 잭을 분리할 수 있습니다.
            </div>
          `}
          ${draft.identityKind === 'keeper' && html`
            <div className="rack-wh-key-note">
              Keeper 전용 연결은 저장 뒤 해당 Keeper의 소유자가 <strong>키 설정</strong>(또는 Keeper Config)에서 서명 키를 저장해야 승인됩니다. 한 선언 파일에는 하나의 소유 주체만 둘 수 있습니다.
            </div>
          `}
          ${formError !== null && html`<div className="ap-error" role="alert">${formError}</div>`}
          <div className="rack-wh-key-foot">
            <button type="button" className="btn-ghost" disabled=${formBusy} onClick=${closeForm}>취소</button>
            <button type="submit" className="btn-primary" data-testid="addon-webhook-editor-submit" disabled=${formBusy}>
              ${formBusy ? '저장 중...' : formMode === 'edit' ? '연결 저장' : '연결 추가'}
            </button>
          </div>
        </form>
      `}
    </div>
  `
}
