/**
 * One card per Add-on installation, with its inputs and outputs on it, and, when the installation
 * declares webhooks, their state and test signals.
 */

import type { MouseEvent as ReactMouseEvent } from 'react'
import { Webhook, Zap } from 'lucide-react'
import { html } from '../../lib/html'
import { preventRepeatedEnter } from '../../lib/keyboard'
import { addonSettingsPath, entityPath, ROUTE } from '../../routes/paths'
import {
  isDynamicWebhookPackage,
  POKE_ARMED_LABEL,
  protocolShortLabel,
  signalTransportLabelForPort,
  type WebhookBindingInventory,
  type WebhookDeclarationInventory,
} from '../runtime/addon-webhooks'
import type { CanvasPoke } from './patchbay-canvas-poke'
import type { JackShelf } from './patchbay-cables-svg'
import {
  bayInPort,
  bayOutPort,
  foldButton,
  foldPorts,
  JackBay,
  type RackJacks,
  type StripLook,
} from './patchbay-jack-bay'
import { addonRequestPorts, shortPortLabel, type PatchbayAddonPort, type PatchbayCable } from '../../patchbay/patchbay-model'
import type { ModuleSummaryInput, SummaryTriggerProps } from './patchbay-module-summary'
import { addonKey, mergeUnique, wiredOutPortsFor, type BayPort } from './patchbay-rack-helpers'

/** Up to this many jacks, a webhook card shows them all without being opened. */
const WEBHOOK_PORTS_SHOWN_WHOLE = 8
const WEBHOOK_PROTOCOL_TAGS_SHOWN = 3
const WEBHOOK_TEST_BUTTONS_SHOWN = 2

/** What an Add-on card says and which jacks it has, before any is folded. */
export interface AddonCard {
  readonly key: string
  /** Two runs can install the same Add-on, so its summary and its jacks name it by both. */
  readonly name: string
  readonly inPorts: readonly BayPort[]
  readonly outPorts: readonly BayPort[]
  readonly takesActions: boolean
  /** The installation's webhook declaration, when it declares any webhook. */
  readonly webhook: WebhookDeclarationInventory | null
  readonly webhookProtocols: readonly string[]
}

/** The first binding of each port, in declaration order. */
function bindingsByPort(
  decl: WebhookDeclarationInventory | null,
  direction: WebhookBindingInventory['direction'],
): ReadonlyMap<string, WebhookBindingInventory> {
  const byPort = new Map<string, WebhookBindingInventory>()
  for (const binding of decl?.bindings ?? []) {
    if (binding.direction === direction && !byPort.has(binding.port)) byPort.set(binding.port, binding)
  }
  return byPort
}

export function addonCard(
  addon: PatchbayAddonPort,
  decl: WebhookDeclarationInventory | null,
  cables: readonly PatchbayCable[],
  wired: ReadonlySet<string>,
  expanded: boolean,
): AddonCard {
  const key = addonKey(addon)
  const isPureWebhook = decl !== null && isDynamicWebhookPackage(decl.packageId)
  const inboundByPort = bindingsByPort(decl, 'inbound')
  const outboundByPort = bindingsByPort(decl, 'outbound')

  const inputActions = addon.actions.filter((name) => addon.inPorts.includes(`act:${name}`))
  const refresh = bayInPort(wired, key, 'refresh', '새로고침', 'blue')
  const inPorts: BayPort[] = [
    ...(!isPureWebhook || refresh.wired ? [refresh] : []),
    ...inputActions.map((act) => {
      const bound = outboundByPort.get(act)
      const label = bound !== undefined
        ? `발신: ${act} · ${protocolShortLabel(bound.protocol)}`
        : isPureWebhook
          ? `발신: ${act}`
          : `실행: ${act}`
      return bayInPort(wired, key, `act:${act}`, label, 'blue')
    }),
  ]

  const baseOutNames = [
    ...addon.outputs,
    ...addonRequestPorts(addon),
    ...addon.actions.map((act) => `action_completed:${act}`),
  ]
  const outNames = mergeUnique(
    baseOutNames.length > 0 ? baseOutNames : (expanded ? ['all'] : []),
    wiredOutPortsFor(key, cables),
  )
  const outPorts = outNames.map((port) => {
    const bound = inboundByPort.get(port)
    const label = bound !== undefined
      ? `수신: ${port} · ${signalTransportLabelForPort(port) ?? protocolShortLabel(bound.protocol)}`
      : shortPortLabel(port)
    return bayOutPort(wired, key, port, label, 'blue')
  })

  return {
    key,
    name: `${addon.installationId} (${addon.runId})`,
    inPorts,
    outPorts,
    takesActions: inputActions.length > 0,
    webhook: decl !== null && (isPureWebhook || decl.bindings.length > 0) ? decl : null,
    webhookProtocols: [...new Set((decl?.bindings ?? []).map((b) => protocolShortLabel(b.protocol)))],
  }
}

export function addonSummary(addon: PatchbayAddonPort, card: AddonCard): ModuleSummaryInput {
  return {
    kicker: card.webhook !== null ? 'Webhook' : 'Add-on',
    title: card.name,
    description: card.webhook !== null
      ? `Webhook 연결 ${card.webhook.bindings.length}건 (${card.webhookProtocols.join(', ') || '미구성'})`
      : null,
    outPorts: card.outPorts,
    inPorts: card.inPorts,
    outJacks: addon.outJacks,
  }
}

function webhookBadge(decl: WebhookDeclarationInventory) {
  const unready = decl.bindings.filter((b) => b.credentialStatus !== 'ready').length
  if (!decl.operatorAuthority) return html`<span className="pb-wh-badge" data-tone="warn">권한 필요</span>`
  if (unready > 0) return html`<span className="pb-wh-badge" data-tone="err">키 점검 ${unready}</span>`
  return decl.bindings.length > 0
    ? html`<span className="pb-wh-badge" data-tone="ok">준비됨 ${decl.bindings.length}</span>`
    : html`<span className="pb-wh-badge" data-tone="idle">연결 없음</span>`
}

/** What an operator may do with the webhooks of a card. */
export interface AddonWebhookControls {
  readonly poke: CanvasPoke
  readonly onManage: (installationId: string) => void
}

function webhookActions(installationId: string, decl: WebhookDeclarationInventory, controls: AddonWebhookControls) {
  const { poke } = controls
  return html`
    <div className="pb-wh-card-actions">
      <button
        type="button"
        className="pb-wh-card-btn"
        data-testid=${`pb-webhook-manage-${installationId}`}
        onClick=${(e: ReactMouseEvent<HTMLButtonElement>) => {
          e.stopPropagation()
          controls.onManage(installationId)
        }}
      >
        Webhook 관리
      </button>
      ${decl.enabled && decl.operatorAuthority && decl.bindings
        .filter((b) => b.direction === 'inbound' && b.credentialStatus === 'ready' && b.canProvision)
        .slice(0, WEBHOOK_TEST_BUTTONS_SHOWN)
        .map((readyBinding, _idx, arr) => {
          const pokeKey = `${decl.installationId}:${readyBinding.id}`
          const isPoking = poke.busyKey === pokeKey
          const isArmed = poke.armedKey === pokeKey
          return html`
            <button
              key=${readyBinding.id}
              type="button"
              className="pb-wh-card-btn pb-wh-card-btn--poke"
              data-testid=${`pb-canvas-poke-${decl.installationId}-${readyBinding.id}`}
              disabled=${poke.busyKey !== null}
              title=${`${readyBinding.id} (out.${readyBinding.port}) 테스트 · 활성 패치에서 실제 작업이 시작될 수 있습니다`}
              onMouseDown=${(e: ReactMouseEvent<HTMLButtonElement>) => {
                // Safari clears focus when a button is pressed, which would
                // disarm it before the click that should send. The press
                // leaves focus alone, and the click focuses the button.
                e.preventDefault()
              }}
              onClick=${(e: ReactMouseEvent<HTMLButtonElement>) => {
                e.stopPropagation()
                e.currentTarget.focus({ preventScroll: true })
                poke.press(decl, readyBinding, e.detail, e.currentTarget)
              }}
              onKeyDown=${preventRepeatedEnter}
              onBlur=${() => poke.disarm(pokeKey)}
            >
              <${Zap} size=${11} aria-hidden="true" />
              ${isPoking ? '전송 중...' : isArmed ? POKE_ARMED_LABEL : arr.length === 1 ? '테스트 신호 보내기' : `${readyBinding.id} 테스트`}
            </button>
          `
        })}
    </div>
  `
}

export interface AddonStripProps {
  readonly addon: PatchbayAddonPort
  readonly card: AddonCard
  readonly shelf: JackShelf
  readonly look: StripLook
  readonly jacks: RackJacks
  /** A signal has just reached the module. */
  readonly pulsed: boolean
  /** The installation that runs now, whose pages the card links to. Null on a sandbox, and when a saved
   *  cable names an installation or a run that is gone. */
  readonly installed: PatchbayAddonPort | null
  readonly isAdmin: boolean
  /** Null for a reader who may not change webhooks. */
  readonly webhookControls: AddonWebhookControls | null
  /** Opens the module's summary on hover and focus. */
  readonly summaryTrigger: SummaryTriggerProps
}

export function AddonStrip(props: AddonStripProps) {
  const { addon, card, shelf, look, jacks, installed } = props
  const { webhook, inPorts, outPorts } = card
  const hasAnyWired = inPorts.some((p) => p.wired) || outPorts.some((p) => p.wired)
  const expanded = look.expanded || (webhook !== null && inPorts.length + outPorts.length <= WEBHOOK_PORTS_SHOWN_WHOLE)
  const shownIn = foldPorts(inPorts, jacks, {
    expanded, keepOne: !hasAnyWired && shelf === 'bot', keepWalkthroughTarget: false,
  })
  const shownOut = foldPorts(outPorts, jacks, {
    expanded, keepOne: !hasAnyWired && shelf === 'top', keepWalkthroughTarget: false,
  })
  const isBidirectional = inPorts.length > 0 && outPorts.length > 0
  const kickerText = webhook !== null
    ? (isBidirectional ? 'Webhook · 양방향' : outPorts.length > 0 ? 'Webhook · 수신' : 'Webhook · 발신')
    : (isBidirectional ? 'Add-on · 양방향' : 'Add-on')

  const bodyEl = html`
    <div className="pb-strip-body" data-pb-zone=${shelf === 'top' ? 'top-control' : 'bot-voice'}>
      <div className="pb-strip-kicker-row">
        <span className="pb-kicker">
          ${webhook !== null && html`<${Webhook} size=${12} aria-hidden="true" /> `}
          ${kickerText}
        </span>
        ${foldButton({
          testId: `pb-expand-addon-${addon.runId}-${addon.installationId}`,
          expanded: look.expanded,
          hiddenCount: shownIn.hiddenCount + shownOut.hiddenCount,
          onToggle: look.onToggle,
        })}
      </div>
      <h2 className="pb-strip-title" title=${card.name}>${installed?.title?.trim() || addon.installationId}</h2>
      <p className="pb-strip-sub" title=${installed?.title && installed.title !== addon.installationId ? card.name : addon.runId}>${installed?.title && installed.title !== addon.installationId ? card.name : addon.runId}</p>
      ${installed && html`
        <div className="pb-install-links">
          <a href=${`#${entityPath(ROUTE.lanesAddons, installed.installationId)}`}
            aria-label=${`${card.name} 작업 열기`}>작업 열기</a>
          ${props.isAdmin && html`<a href=${`#${addonSettingsPath(installed.installationId)}`}
            aria-label=${`${card.name} Add-on 설정`}>설정</a>`}
          ${installed.enabled === false && html`<span>꺼짐</span>`}
        </div>
      `}
      ${webhook !== null && html`
        <div className="pb-wh-card-meta">
          ${webhookBadge(webhook)}
          ${card.webhookProtocols.slice(0, WEBHOOK_PROTOCOL_TAGS_SHOWN).map((label) => html`
            <span key=${label} className="pb-wh-proto-tag">${label}</span>
          `)}
        </div>
        ${props.webhookControls !== null && webhookActions(addon.installationId, webhook, props.webhookControls)}
      `}
      ${card.takesActions && !props.isAdmin && html`
        <span className="pb-subtle-note">액션 연결은 운영자 전용</span>
      `}
    </div>
  `
  const bayEl = html`
    <${JackBay} shelf=${shelf} module=${card.name} inPorts=${shownIn.visible} outPorts=${shownOut.visible} jacks=${jacks} />
  `

  return html`
    <article
      className=${`pb-strip-card pb-strip-card--${shelf} pb-strip-card--addon ${webhook !== null ? 'pb-strip-card--webhook' : ''}`}
      data-testid=${`pb-mod-addon-${addon.runId}-${addon.installationId}`}
      data-dimmed=${look.dimmed ? 'true' : 'false'}
      data-unused=${look.unused ? 'true' : 'false'}
      data-pulsed=${props.pulsed ? 'true' : 'false'}
      ...${props.summaryTrigger}
    >
      ${shelf === 'top' ? html`${bodyEl}${bayEl}` : html`${bayEl}${bodyEl}`}
    </article>
  `
}
