/** Step 3 of the trigger wizard: what was saved, a test signal, and what is left to set up outside. */

import { useEffect, useEffectEvent, useState, type SyntheticEvent } from 'react'
import { CheckCircle2, CircleAlert, Copy, FileJson, Zap } from 'lucide-react'
import { isEpochCurrent } from '../../core/auth'
import { html } from '../../lib/html'
import { useForgetOnPageHide } from '../../lib/page-hide'
import { useLatestRead, useOneWrite } from '../../lib/use-request'
import { connectorTimelinePath } from '../../routes/paths'
import { copyWithToast } from '../../shell/copy-with-toast'
import { pushShellToast } from '../../shell/shell-state'
import { WebhookOutput } from '../keepers/connector-webhook-output'
import { fetchWebhookReceipt, type WebhookReceiptEvidence } from '../keepers/external-activity'
import {
  buildSignalBridgeCommand,
  buildWebhookCurlExample,
  fullEndpointUrl,
  isLocalhostUrl,
  matchesWebhookSource,
  pokeInboundWebhook,
  pokeReceiptLabel,
  webhookGuide,
  webhookSelectionKey,
  type PokeWebhookReceipt,
  type WebhookKey,
} from '../runtime/addon-webhooks'
import { readDeclaration } from '../runtime/addon-declaration-api'
import { splitInJack, splitOutJack } from '../../lib/patchbay-address'
import { buildAppsScriptExample } from './patchbay-apps-script'
import { buildCalendarExample, calendarManifest } from './patchbay-google-calendar'
import { buildGoogleFormsExample } from './patchbay-google-forms'
import type { SenderRecipe } from '../runtime/addon-trigger-choices'
import type { KeyRegistration } from './patchbay-wizard-credential'
import {
  BINDING_CHANGED,
  NO_KEYS,
  replacedBinding,
  wireAfterKey,
  type HeldKeys,
  type WizardCompletion,
  type WizardSurroundings,
} from './patchbay-wizard-connect'
import { isUrlTokenOutbound, type WizardInventory } from './patchbay-wizard-draft'
import { UnregisteredKey, WizardKeyBox } from './patchbay-wizard-key'
import { WizardSteps, WizardWireStage } from './patchbay-wizard-parts'
import { registeredNextStep, RemoteWebhookPanel, useRemoteWebhook, type BindingWrite } from './patchbay-wizard-remote'
import { useWebhookTunnel } from './patchbay-webhook-tunnel'
import { WizardTunnelPanel } from './patchbay-wizard-tunnel'
import { wireSummary, type WizardPatchActionOutcome, type WizardPatchActionTarget } from './patchbay-wizard-wire'

type PatchAction = ((target: WizardPatchActionTarget) => Promise<WizardPatchActionOutcome>) | undefined

export interface WizardDoneProps {
  readonly completion: WizardCompletion
  readonly held: HeldKeys
  readonly onChange: (patch: Partial<WizardCompletion>, held?: HeldKeys) => void
  readonly around: () => WizardSurroundings
  readonly inventory: WizardInventory
  readonly onSaveDraftPatch: PatchAction
  readonly onActivatePatch: PatchAction
  readonly onOpenAdvancedTab: ((tab: 'webhooks' | 'signals' | 'logs') => void) | undefined
  readonly onRefresh: () => void
  /** Back to the catalog, for one more trigger. */
  readonly onAgain: () => void
  /** Back to the catalog, because this trigger is no longer the one that was saved. */
  readonly onStartOver: (notice: string) => void
}

function keyStatus({ registration, providerKeyPending, choice }: WizardCompletion, label: string) {
  switch (registration.kind) {
    case 'replacement_unconfirmed': return '서명 키 교체 결과가 불확실합니다. 아래에서 키 상태를 확인하세요.'
    case 'occupied': return `${label} 선언을 저장했습니다. 기존 키를 확인하세요.`
    case 'missing': return `${label} 선언을 저장했습니다. 키를 등록하세요.`
    case 'retry': return `${label} 선언은 저장했지만 서명 키 등록을 확인하지 못했습니다.`
    case 'registered':
      if (providerKeyPending) return `${choice.shortLabel} 수신 주소 생성됨 · 발급된 키 등록 필요`
      if (registration.replaced) return '새 서명 키를 저장했습니다. 발신자도 같은 키를 쓰는지 확인하세요.'
      return `${label} 설정과 서명 키를 저장했습니다`
  }
}

export function WizardDone(props: WizardDoneProps) {
  const { inventory, onRefresh, completion, held, onChange: change } = props
  const { choice, direction, protocol, endpointPath, registration, providerKeyPending } = completion
  const keyProvisioned = registration.kind === 'registered'
  const replacing = registration.kind === 'replacement_unconfirmed'
  const receivesWebhook = direction === 'inbound' && choice.source === 'webhook'
  // The wizard step owns the keys. The example retains only the user's opt-in.
  const [fillExample, setFillExample] = useState(false)
  const withoutPendingCable = () => completion.wireOutcome.state === 'awaiting_key'
    ? { state: 'skipped' as const, reason: '이전 키의 자동 연결 요청을 닫았습니다.' }
    : completion.wireOutcome
  const forgetKeys = () => {
    setFillExample(false)
    change({ wireOutcome: withoutPendingCable() }, NO_KEYS)
  }

  const replaced = (notice: string) => {
    props.onStartOver(notice)
    onRefresh()
  }
  const followInventory = useEffectEvent(() => {
    if (replacedBinding(inventory, completion, completion.previousKey, completion.refreshId)) {
      props.onStartOver(BINDING_CHANGED)
      return
    }
    // Once the inventory has this save, any other revision is a change after it.
    const key = webhookSelectionKey(completion)
    const current = inventory.declarations.find((d) => d.installationId === completion.installationId)
    if (current && webhookSelectionKey(current) === key && completion.previousKey !== key) change({ previousKey: key })
  })
  useEffect(() => followInventory(), [inventory])

  const writes = useOneWrite<BindingWrite>()
  useForgetOnPageHide(() => {
    writes.drop()
    forgetKeys()
  })
  const registeredKey = async (wanted: () => boolean) => {
    const changed = () => replacedBinding(props.around().inventory, completion, completion.previousKey, completion.refreshId)
    if (changed()) return replaced(BINDING_CHANGED)
    let wireOutcome = completion.wireOutcome
    if (wireOutcome.state === 'awaiting_key') {
      wireOutcome = await wireAfterKey(wireOutcome, props.around())
      if (!wanted()) return
      if (changed()) return replaced(BINDING_CHANGED)
    }
    const spent = providerKeyPending || isUrlTokenOutbound(direction, protocol)
    if (spent) setFillExample(false)
    change({ registration: { kind: 'registered' }, wireOutcome }, spent ? NO_KEYS : undefined)
    onRefresh()
  }
  const poke = useOneWrite<'poke'>()
  const [pokeReceipt, setPokeReceipt] = useState<PokeWebhookReceipt | null>(null)
  const [pokeError, setPokeError] = useState<string | null>(null)
  const tunnel = useWebhookTunnel(receivesWebhook)
  const remote = useRemoteWebhook({
    completion,
    tunnel,
    writes,
    onReplaced: () => replaced(BINDING_CHANGED),
    onRefresh,
    onKeyShared: () => change({ providerKeyPending: false }),
  })

  const sendTestSignal = () => {
    if (!isEpochCurrent(completion.createdEpoch)) return
    void poke.run('poke', async (wanted) => {
      setPokeReceipt(null)
      setPokeError(null)
      const result = await pokeInboundWebhook({
        expectedSourceRevision: completion.sourceRevision,
        installationId: completion.installationId,
        bindingId: completion.bindingId,
        payload: {
          source: 'patchbay_trigger_wizard',
          trigger: choice.id,
          ...(choice.signalKind ? { trigger_kind: choice.signalKind } : {}),
        },
      })
      if (!wanted()) return
      if (!result.ok) {
        if (result.error.kind === 'aborted' || result.error.kind === 'epoch_stale') return
        if (result.error.code === 'declaration_changed') return replaced(BINDING_CHANGED)
        setPokeError(result.error.message)
        return
      }
      setPokeReceipt(result.value)
      pushShellToast(`${completion.bindingId} · ${pokeReceiptLabel(result.value)} · ${result.value.eventId}`, 'success')
      onRefresh()
    })
  }

  const openTab = (tab: 'webhooks' | 'signals' | 'logs') => {
    forgetKeys()
    props.onOpenAdvancedTab?.(tab)
  }
  const busy = poke.running !== null || writes.running !== null
  const summary = wireSummary(completion.wireOutcome, completion.patchbayJack)
  // A recipe such as Apps Script keeps its own words. A plain protocol follows its direction.
  const words = choice.source === 'webhook' && !choice.example
    ? webhookGuide(protocol, direction, completion.customSender)
    : choice
  const secret = providerKeyPending ? '' : held.secret
  const localEndpoint = endpointPath === null ? null : fullEndpointUrl(endpointPath)
  const publicOrigin = receivesWebhook ? tunnel.status?.effectivePublicOrigin ?? null : null
  const endpoint = publicOrigin === null ? localEndpoint : `${publicOrigin}${endpointPath}`
  const registered = registeredNextStep(remote)

  return html`
    <div className="pb-wiz" data-testid="pb-trigger-wizard-done">
      <${WizardSteps} current=${3} />

      <div className="pb-wiz-done-banner" data-tone=${keyProvisioned && !providerKeyPending && summary.tone === 'ok' ? 'ok' : 'warn'}>
        <${keyProvisioned && !providerKeyPending ? CheckCircle2 : CircleAlert} size=${18} aria-hidden="true" />
        <div className="pb-wiz-done-copy">
          <strong role="status">${keyStatus(completion, words.label)}</strong>
          <span className="mono">
            모듈 ${completion.installationId} · ID ${completion.bindingId} · 잭 ${completion.patchbayJack}
          </span>
        </div>
        ${direction === 'inbound' && keyProvisioned && html`
          <button
            type="button"
            className="pb-btn pb-btn--sm pb-btn--primary"
            data-testid="pb-wiz-test-poke"
            aria-describedby="pb-wiz-test-note"
            disabled=${poke.running !== null}
            onClick=${sendTestSignal}
          >
            <${Zap} size=${14} aria-hidden="true" />
            ${poke.running !== null ? '신호 전송 중...' : '테스트 신호 보내기'}
          </button>
        `}
      </div>

      <a className="pb-wiz-history"
        href=${'#' + connectorTimelinePath({ kind: 'webhook', installation: completion.installationId, binding: completion.bindingId })}>
        이 연결의 타임라인 열기 →
      </a>

      ${direction === 'inbound' && keyProvisioned && html`
        <span id="pb-wiz-test-note" className="pb-wiz-hint">
          테스트 신호도 활성 패치에 전달되며 연결된 Keeper가 작업을 시작할 수 있습니다.
        </span>
      `}

      ${!keyProvisioned && !replacing && html`
        <${UnregisteredKey}
          completion=${completion}
          secret=${held.secret}
          writes=${writes}
          onReplaced=${replaced}
          around=${props.around}
          onStopped=${(next: KeyRegistration) => change({ registration: next })}
          onRegistered=${registeredKey}
        />
      `}

      <${WireResult}
        completion=${completion}
        onSaveDraftPatch=${props.onSaveDraftPatch}
        onActivatePatch=${props.onActivatePatch}
        onReplaced=${replaced}
        onSaved=${change}
      />

      ${pokeReceipt !== null && html`
        <${TestSignalReceipt}
          receipt=${pokeReceipt}
          canLeave=${poke.running === null && writes.running !== 'retry_key'}
          onOpenLogs=${props.onOpenAdvancedTab && (() => openTab('logs'))}
        />
      `}
      ${pokeError !== null && html`<div className="ap-error" role="alert">${pokeError}</div>`}

      ${endpoint !== null && localEndpoint !== null && html`
        <div className="pb-wiz-box">
          <div className="pb-wiz-box-head">
            <span className="pb-wiz-label">수신 엔드포인트 URL</span>
            <button type="button" className="pb-btn pb-btn--sm pb-btn--quiet" onClick=${() => void copyWithToast('수신 URL', endpoint)}>
              <${Copy} size=${13} aria-hidden="true" /> URL 복사
            </button>
          </div>
          <code className="pb-wiz-code-line mono" data-testid="pb-wiz-endpoint-url">${endpoint}</code>
          ${receivesWebhook && html`
            <${WizardTunnelPanel} tunnel=${tunnel} localEndpoint=${localEndpoint} isLocal=${isLocalhostUrl(endpoint)} />
          `}
        </div>
      `}

      <${RemoteWebhookPanel} remote=${remote} />

      ${completion.destination !== null && html`
        <div className="pb-wiz-box">
          <span className="pb-wiz-label">발신 대상 URL</span>
          <code className="pb-wiz-code-line mono">${completion.destination}</code>
        </div>
      `}

      ${!isUrlTokenOutbound(direction, protocol) && (secret !== '' || receivesWebhook) && html`
        <${WizardKeyBox}
          key=${providerKeyPending ? 'service key missing' : 'key in place'}
          completion=${completion}
          secret=${secret}
          writes=${writes}
          onReplaced=${replaced}
          onForget=${forgetKeys}
          onUnconfirmed=${() => {
            // The old key and any remote receipt no longer attest to the current value.
            // Only the masked input in the replacement form keeps the proposed key.
            setFillExample(false)
            remote.forget()
            change({ registration: { kind: 'replacement_unconfirmed' } }, NO_KEYS)
          }}
          onKey=${(key: WebhookKey) => {
            setFillExample(false)
            remote.forget()
            change({
              registration: { kind: 'registered', replaced: true }, providerKeyPending: false,
              wireOutcome: withoutPendingCable(),
            }, { ...held, secret: key })
            onRefresh()
          }}
        />
      `}

      ${replacing ? html`
        <p className="pb-wiz-hint" role="status">
          서명 키 등록을 확인한 뒤 발신자를 설정하세요.
        </p>
      ` : html`
        ${endpoint !== null && html`
          <${SenderExample} completion=${completion} endpoint=${endpoint} held=${held} secret=${secret}
            fill=${fillExample} onFill=${setFillExample} />
        `}

        <div className="pb-wiz-box">
          <span className="pb-wiz-label">다음에 이렇게 쓰세요</span>
          <ol className="pb-wiz-checklist" aria-label="발신자 설정 순서">
            ${(registered === null ? words.setupSteps : [registered]).map((line, i) => html`<li key=${i}>${line}</li>`)}
          </ol>
        </div>
      `}

      <div className="pb-wiz-foot">
        <button
          type="button"
          className="pb-btn pb-btn--sm pb-btn--quiet"
          data-testid="pb-wiz-add-another"
          disabled=${busy}
          onClick=${() => {
            if (!writes.inFlight()) props.onAgain()
          }}
        >
          다른 트리거 또 추가하기
        </button>
        ${props.onOpenAdvancedTab !== undefined && html`
          <button
            type="button"
            className="pb-btn pb-btn--sm pb-btn--quiet"
            disabled=${busy}
            onClick=${() => openTab(choice.source === 'signal' ? 'signals' : 'webhooks')}
          >
            상세 관리 탭에서 보기 →
          </button>
        `}
      </div>
    </div>
  `
}

/** What became of the cable, and the save or the switch the patch still needs. */
function WireResult(props: Pick<WizardDoneProps, 'onSaveDraftPatch' | 'onActivatePatch'> & {
  readonly completion: WizardCompletion
  readonly onSaved: (patch: Pick<WizardCompletion, 'wireOutcome'>) => void
  readonly onReplaced: (notice: string) => void
}) {
  const { completion } = props
  const wire = completion.wireOutcome
  const action = useOneWrite<'action'>()
  const busy = action.running !== null
  const [error, setError] = useState<string | null>(null)

  const run = (act: PatchAction) => {
    if (act === undefined || !('fromJack' in wire) || !isEpochCurrent(completion.createdEpoch)) return
    const { patchId, fromJack, toJack } = wire
    void action.run('action', async (wanted) => {
      setError(null)
      const read = await readDeclaration(completion.sourcePath)
      if (!wanted()) return
      if (!read.ok) return setError('현재 연결 설정을 확인하지 못했습니다. 다시 시도해 주세요.')
      if (!matchesWebhookSource(read.value, completion)) return props.onReplaced(BINDING_CHANGED)
      const result = await act({ patchId, fromJack, toJack })
      if (!wanted()) return
      if (!result.ok) return setError(result.message)
      const { patchName, patchEnabled } = result
      props.onSaved({
        wireOutcome: { state: 'saved', patchId: result.patchId ?? patchId, patchName, patchEnabled, fromJack, toJack },
      })
      pushShellToast(
        patchEnabled ? `패치 "${patchName}" 저장 및 활성화 완료!` : `패치 "${patchName}" 저장 완료!`,
        'success',
      )
    })
  }

  const unsaved = wire.state === 'draft_added' || (wire.state === 'already_wired' && wire.unsavedDraft === true)
  const switchedOff = !unsaved && 'patchEnabled' in wire && !wire.patchEnabled
  const summary = wireSummary(wire, completion.patchbayJack)
  return html`
    <div className="pb-wiz-status-banner" data-tone=${summary.tone} role="status" data-testid="pb-wiz-wire-status">
      <span>${summary.text}</span>
      ${unsaved && props.onSaveDraftPatch !== undefined && html`
        <button
          type="button"
          className="pb-btn pb-btn--sm pb-btn--primary"
          data-testid="pb-wiz-save-draft-patch"
          disabled=${busy}
          onClick=${() => run(props.onSaveDraftPatch)}
        >${busy ? '저장 중...' : '패치 지금 저장'}</button>
      `}
      ${switchedOff && props.onActivatePatch !== undefined && html`
        <button
          type="button"
          className="pb-btn pb-btn--sm pb-btn--primary"
          data-testid="pb-wiz-activate-patch"
          disabled=${busy}
          onClick=${() => run(props.onActivatePatch)}
        >${busy ? '활성화 중...' : '패치 지금 켜기'}</button>
      `}
    </div>
    ${error !== null && html`<div className="ap-error" role="alert" data-testid="pb-wiz-patch-action-error">${error}</div>`}
    ${'fromJack' in wire && html`<${SavedCable} completion=${completion} wire=${wire} />`}
  `
}

function SavedCable(props: {
  readonly completion: WizardCompletion
  readonly wire: { readonly fromJack: string; readonly toJack: string; readonly patchName: string }
}) {
  const { completion, wire } = props
  const from = splitOutJack(wire.fromJack)
  const to = splitInJack(wire.toJack)
  if (from === null || to === null) return null
  const inbound = completion.direction === 'inbound'
  const trigger = completion.choice.shortLabel
  return html`
    <${WizardWireStage}
      direction=${completion.direction}
      from=${{ title: inbound ? trigger : from.module, port: `out.${from.port}` }}
      to=${{ title: inbound ? to.module : trigger, port: `in.${to.port}` }}
      jacks=${wire}
      patchLabel=${wire.patchName}
    />
  `
}

type Evidence =
  | { readonly kind: 'closed' }
  | { readonly kind: 'failed'; readonly message: string }
  | { readonly kind: 'read'; readonly evidence: WebhookReceiptEvidence }

function TestSignalReceipt(props: {
  readonly receipt: PokeWebhookReceipt
  readonly canLeave: boolean
  readonly onOpenLogs: (() => void) | undefined
}) {
  const { receipt } = props
  const [shown, setShown] = useState<Evidence>({ kind: 'closed' })
  const read = useLatestRead()
  const open = read.loading || shown.kind === 'read'

  const toggle = () => {
    setShown({ kind: 'closed' })
    if (open) return read.drop()
    void read.run(async (signal, wanted) => {
      try {
        const evidence = await fetchWebhookReceipt(receipt.eventId, signal)
        if (evidence !== null && wanted()) setShown({ kind: 'read', evidence })
      } catch (error) {
        if (wanted()) setShown({ kind: 'failed', message: error instanceof Error ? error.message : '수신 원문을 불러오지 못했습니다.' })
      }
    })
  }

  return html`
    <div className="pb-wiz-status-banner" data-tone="ok" role="status" data-testid="pb-wiz-poke-receipt">
      <span>
        ${pokeReceiptLabel(receipt)} · Keeper 실행 여부는 별도로 확인하세요. (event <code className="mono">${receipt.eventId}</code>)
      </span>
      <div className="pb-wiz-key-btns">
        <button
          type="button"
          className="pb-btn pb-btn--sm pb-btn--quiet"
          data-testid="pb-wiz-inspect-poke-receipt"
          aria-expanded=${open}
          onClick=${toggle}
        >
          <${FileJson} size=${13} aria-hidden="true" />
          ${read.loading ? '원문 읽는 중...' : open ? '원문 닫기' : '원문 바로 확인'}
        </button>
        ${props.onOpenLogs !== undefined && html`
          <button type="button" className="pb-btn pb-btn--sm pb-btn--quiet" disabled=${!props.canLeave} onClick=${props.onOpenLogs}>
            수발신 기록 →
          </button>
        `}
      </div>
    </div>
    ${shown.kind === 'failed' && html`<div className="ap-error" role="alert">${shown.message}</div>`}
    ${shown.kind === 'read' && html`
      <div className="pb-wiz-box" data-testid="pb-wiz-poke-evidence">
        <${WebhookOutput} evidence=${shown.evidence} className="pb-receipt-pre" />
      </div>
    `}
  `
}

function recipeCode(recipe: SenderRecipe, endpoint: string, token: string | undefined, target: WizardCompletion): string {
  switch (recipe) {
    case 'apps_script': return buildAppsScriptExample(endpoint, token)
    case 'google_calendar': return buildCalendarExample(endpoint, target.installationId, target.bindingId)
    case 'google_forms': return buildGoogleFormsExample(endpoint, token)
  }
}

function senderExample(completion: WizardCompletion, endpoint: string, keys: HeldKeys) {
  const { choice, protocol } = completion
  const secret = keys.secret || undefined
  if (choice.signalKind !== undefined) {
    return {
      title: '터미널 실행 명령 (Signal Trigger 브리지)', name: '실행 명령', copy: '명령 복사',
      text: buildSignalBridgeCommand(choice.signalKind, endpoint, protocol, completion.signalArg,
        { secret, inboundToken: keys.bridgeToken || undefined }),
    }
  }
  // A recipe sends a Bearer token. Another protocol gets the curl test that matches it.
  if (choice.example !== undefined && protocol === 'bearer_v1') {
    return {
      title: 'Apps Script에 붙여 넣을 코드', name: 'Apps Script 코드', copy: '코드 복사',
      text: recipeCode(choice.example, endpoint, secret, completion),
    }
  }
  return {
    title: '바로 테스트할 수 있는 curl 명령', name: '실행 명령', copy: '명령 복사',
    text: buildWebhookCurlExample(protocol, endpoint, completion.toleranceSeconds, secret),
  }
}

/** The command or the code that sends to the new address. It holds placeholders until the operator asks for the keys. */
function SenderExample(props: {
  readonly completion: WizardCompletion
  readonly endpoint: string
  readonly held: HeldKeys
  readonly secret: HeldKeys['secret']
  readonly fill: boolean
  readonly onFill: (fill: boolean) => void
}) {
  const { held, secret, fill } = props
  const example = senderExample(props.completion, props.endpoint, fill ? { ...held, secret } : NO_KEYS)
  const calendar = props.completion.choice.example === 'google_calendar' && props.completion.protocol === 'bearer_v1'
  return html`
    <div className="pb-wiz-box">
      ${calendar && html`
        <div className="pb-wiz-box-head">
          <span className="pb-wiz-label">appsscript.json</span>
          <button type="button" className="pb-btn pb-btn--sm pb-btn--quiet"
            onClick=${() => void copyWithToast('appsscript.json', calendarManifest)}>
            <${Copy} size=${13} aria-hidden="true" /> 설정 복사
          </button>
        </div>
        <details>
          <summary>Google에 요청할 권한 보기</summary>
          <pre className="pb-sig-cmd" data-testid="pb-wiz-calendar-manifest"><code>${calendarManifest}</code></pre>
        </details>
      `}
      <div className="pb-wiz-box-head">
        <span className="pb-wiz-label">${calendar ? 'Code.gs' : example.title}</span>
        <button type="button" className="pb-btn pb-btn--sm pb-btn--quiet" onClick=${() => void copyWithToast(example.name, example.text)}>
          <${Copy} size=${13} aria-hidden="true" /> ${example.copy}
        </button>
      </div>
      ${!calendar && secret !== '' && html`
        <label className="pb-wiz-optin">
          <input
            type="checkbox"
            data-testid="pb-wiz-fill-secret"
            checked=${fill}
            onChange=${(e: SyntheticEvent<HTMLInputElement>) => props.onFill(e.currentTarget.checked)}
          />
          <span>방금 만든 키·토큰을 아래 명령에 채워 넣기 (화면 공유 중에는 꺼 두세요)</span>
        </label>
      `}
      <pre className="pb-sig-cmd" data-testid="pb-wiz-command"><code>${example.text}</code></pre>
    </div>
  `
}
