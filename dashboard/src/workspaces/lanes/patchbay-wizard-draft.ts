/** What the trigger wizard's setup form holds, and how each choice in it changes the rest. */

import type { WebhookIdentity, WebhookProtocol } from '../runtime/addon-inputs'
import type { ConditionDraft } from '../runtime/webhook-condition'
import type { ContextDraft } from '../runtime/webhook-turn-context'
import {
  freeWebhookPort,
  generateBridgeToken,
  generateWebhookKey,
  needsWebhookKey,
  uniqueWebhookName,
  WEBHOOK_PROTOCOL_INFO,
  webhookDefaults,
  webhookJack,
  webhookSelectionKey,
  webhookTolerance,
  type WebhookDeclarationInventory,
  type WebhookInventoryRead,
} from '../runtime/addon-webhooks'
import { inJack, moduleAddrKey, outJack } from '../../lib/patchbay-address'
import type { WizardTriggerChoice } from '../runtime/addon-trigger-choices'

export type TriggerDirection = 'inbound' | 'outbound'

export interface WizardGroupOption {
  readonly id: string
  readonly name: string
}

/** Who hears the trigger, or whose work sets it off. */
export type WizardTarget =
  | { readonly kind: 'none' }
  | { readonly kind: 'keeper'; readonly name: string }
  | { readonly kind: 'group'; readonly id: string }

export function groupLabel(group: WizardGroupOption): string {
  return group.name && group.name !== group.id ? `${group.name} (${group.id})` : group.id
}

export function defaultTarget(
  keepers: readonly string[],
  groups: readonly WizardGroupOption[],
  preferredKeeper: string | null,
): WizardTarget {
  if (preferredKeeper) return { kind: 'keeper', name: preferredKeeper }
  if (keepers.length + groups.length !== 1) return { kind: 'none' }
  const [keeper] = keepers
  if (keeper !== undefined) return { kind: 'keeper', name: keeper }
  const [group] = groups
  return group === undefined ? { kind: 'none' } : { kind: 'group', id: group.id }
}

export function targetIsListed(
  target: WizardTarget,
  keepers: readonly string[],
  groups: readonly WizardGroupOption[],
): boolean {
  switch (target.kind) {
    case 'none': return true
    case 'keeper': return keepers.includes(target.name)
    case 'group': return groups.some((g) => g.id === target.id)
  }
}

/** The declarations as last read. */
export interface WizardInventory {
  readonly declarations: readonly WebhookDeclarationInventory[]
  /** The ones a trigger can be added to. */
  readonly open: readonly WebhookDeclarationInventory[]
  readonly loading: boolean
  readonly read: WebhookInventoryRead | undefined
}

export function wizardInventory(
  declarations: readonly WebhookDeclarationInventory[],
  loading: boolean,
  read: WebhookInventoryRead | undefined,
): WizardInventory {
  const rank = (d: WebhookDeclarationInventory) =>
    d.packageId === 'signal-triggers' ? 0 : d.packageId === 'webhook' ? 1 : 2
  return {
    declarations,
    open: declarations.filter((d) => d.allowDynamicPorts).sort((a, b) => rank(a) - rank(b)),
    loading,
    read,
  }
}

export interface WizardDraft {
  /** A recovered request must still target this installation after a late refresh. */
  readonly retry?: { readonly mode: 'create' | 'save'; readonly id: string } | null
  readonly choice: WizardTriggerChoice
  readonly direction: TriggerDirection
  readonly protocol: WebhookProtocol
  /** The module the trigger is added to, as it was when picked. `null` makes a new one. */
  readonly installation: { readonly id: string; readonly key: string } | null
  /** The list that may hold the right module is still loading. A new one stands in until then. */
  readonly waiting: { readonly requestedId: string | null } | null
  /** Why the module is not the one that was asked for. */
  readonly notice: string | null
  readonly bindingId: string
  readonly port: string
  readonly tolerance: string
  readonly conditions: readonly ConditionDraft[]
  readonly turnContext: ContextDraft
  readonly identity: WebhookIdentity
  readonly destination: string
  readonly signalArg: string
  readonly secret: string
  /** The operator typed the key, so it is the one the service signs with. */
  readonly secretTyped: boolean
  /** The sender is the operator's own and signs with the key made here. */
  readonly customSender: boolean
  /** The token a local signal bridge asks of its callers. */
  readonly bridgeToken: string
  readonly groupInPort: 'dispatch_one' | 'broadcast'
  readonly outboundEvent: 'turn_closed' | 'task_submitted' | 'all'
}

/** The parts of a draft that must not outlive the page. */
export const NO_SECRETS = { secret: '', bridgeToken: '', destination: '' } as const

export function newKey(protocol: WebhookProtocol): Pick<WizardDraft, 'secret' | 'secretTyped'> {
  return { secret: generateWebhookKey(protocol), secretTyped: false }
}

function newSecrets(choice: WizardTriggerChoice, protocol: WebhookProtocol) {
  return {
    ...newKey(protocol),
    bridgeToken: choice.signalKind === 'websocket' || choice.signalKind === 'call_poke' ? generateBridgeToken() : '',
    signalArg: choice.argDefault ?? '',
    destination: '',
  }
}

export function isUrlTokenOutbound(direction: TriggerDirection, protocol: WebhookProtocol): boolean {
  return direction === 'outbound' && WEBHOOK_PROTOCOL_INFO[protocol].urlToken
}

/** The key made here only holds the place of one the service issues. */
export function awaitsServiceKey(draft: WizardDraft): boolean {
  return draft.direction === 'inbound' && draft.choice.source === 'webhook' && !draft.secretTyped
    && needsWebhookKey(WEBHOOK_PROTOCOL_INFO[draft.protocol].keyMode, draft.customSender)
}

function pinned(declaration: WebhookDeclarationInventory) {
  return { id: declaration.installationId, key: webhookSelectionKey(declaration) }
}

function uniqueId(base: string, taken: Iterable<string>): string {
  return uniqueWebhookName(base, new Set(taken), '-')
}

/** The names a trigger gets in `installation`. */
function namesIn(
  choice: WizardTriggerChoice,
  direction: TriggerDirection,
  installation: WebhookDeclarationInventory | null,
) {
  const protocol = choice.defaultProtocol
  const defaults = direction === choice.defaultDirection
    ? { id: choice.defaultBindingId, port: choice.defaultPort }
    : webhookDefaults(protocol, direction)
  const bindings = installation?.bindings ?? []
  return {
    direction,
    protocol,
    bindingId: uniqueId(defaults.id, bindings.map((b) => b.id)),
    // A webhook can use a fresh port. A device needs the canonical port, even
    // when its binding ID is given a suffix.
    port: choice.source === 'signal' ? defaults.port : freeWebhookPort(defaults.port, direction, bindings),
    tolerance: webhookTolerance(protocol, direction),
  }
}

/** Every trigger of a module signs with keys of one owner: the first one's. */
export function lockedIdentity(installation: WebhookDeclarationInventory | null): WebhookIdentity | null {
  return installation?.bindings[0]?.identity ?? null
}

export function newDraft(choice: WizardTriggerChoice, installation: WebhookDeclarationInventory | null): WizardDraft {
  const names = namesIn(choice, choice.defaultDirection, installation)
  return {
    choice,
    ...names,
    ...newSecrets(choice, names.protocol),
    installation: installation && pinned(installation),
    waiting: null,
    notice: null,
    identity: lockedIdentity(installation) ?? { kind: 'installation' },
    conditions: [],
    turnContext: { kind: 'none' },
    customSender: false,
    groupInPort: 'dispatch_one',
    outboundEvent: 'turn_closed',
  }
}

// An ambiguous match must not silently attach to the first installation
// returned by the server. Never assume a private or disabled module is shared.
export function suggestedInstallation(
  candidates: readonly WebhookDeclarationInventory[],
  choice: WizardTriggerChoice,
  preferred: string | null,
): WebhookDeclarationInventory | undefined {
  const shared = candidates.filter((d) => d.bindings.every((b) => b.identity.kind === 'installation'))
  if (preferred) return shared.find((d) => d.installationId === preferred)
  const ready = shared.filter((d) => d.enabled && d.operatorAuthority)
  const packageId = choice.source === 'signal' ? 'signal-triggers' : 'webhook'
  const matches = ready.filter((d) => d.packageId === packageId)
  const only = matches.length === 1 ? matches[0] : ready.length === 1 ? ready[0] : undefined
  // The Signal Hub recovers a device's transport from its canonical port.
  // Without an explicit installation, offer a separate module instead of
  // routing a new device down another binding's cable.
  if (choice.source === 'signal' && only?.bindings.some((b) => b.direction === 'inbound' && b.port === choice.defaultPort)) {
    return undefined
  }
  return only
}

function unavailableNotice(candidates: readonly WebhookDeclarationInventory[], requestedId: string): string {
  const isPrivate = candidates.find((d) => d.installationId === requestedId)?.bindings.some((b) => b.identity.kind === 'keeper')
  return isPrivate
    ? `요청한 모듈(${requestedId})은 Keeper 전용입니다. 새 모듈을 선택했습니다.`
    : `연결 가능한 목록에서 요청한 모듈(${requestedId})을 찾을 수 없습니다. 새 모듈을 선택했습니다.`
}

/** The form as it opens for a trigger. */
export function openDraft(choice: WizardTriggerChoice, inventory: WizardInventory, requestedId: string | null): WizardDraft {
  // A cached inventory can omit a newly requested module or show its device port as free.
  const waiting = inventory.loading && (inventory.declarations.length === 0 || choice.source === 'signal'
    || (requestedId !== null && !inventory.open.some((d) => d.installationId === requestedId)))
  if (waiting) return { ...newDraft(choice, null), waiting: { requestedId } }
  const suggested = suggestedInstallation(inventory.open, choice, requestedId)
  if (suggested) return newDraft(choice, suggested)
  return { ...newDraft(choice, null), notice: requestedId && unavailableNotice(inventory.open, requestedId) }
}

/**
 * Ends the wait for a module when the operator edits the form.
 *
 * A module that was asked for by name still arrives after a change of route.
 * After an edit to what the module itself holds, the new module keeps the edit.
 */
export function endWait(draft: WizardDraft, edit: 'route' | 'module'): WizardDraft {
  if (draft.waiting === null) return draft
  const { requestedId } = draft.waiting
  if (requestedId === null) return { ...draft, waiting: null }
  if (edit === 'route') return draft
  return {
    ...draft,
    waiting: null,
    notice: `${requestedId} 확인 중 설정을 수정했습니다. 변경한 내용은 새 모듈에 유지됩니다.`,
  }
}

/** Moves the trigger to another module. A key made for one module does not follow it to the next. */
export function inInstallation(draft: WizardDraft, installation: WebhookDeclarationInventory | null): WizardDraft {
  const names = namesIn(draft.choice, draft.direction, installation)
  const moved = {
    ...draft,
    ...names,
    retry: null,
    installation: installation && pinned(installation),
    waiting: null,
    notice: null,
    identity: lockedIdentity(installation) ?? { kind: 'installation' as const },
  }
  if (installation?.installationId !== draft.installation?.id) return { ...moved, ...newSecrets(draft.choice, names.protocol) }
  return draft.direction === 'inbound' ? { ...moved, destination: '' } : moved
}

/** Turns the trigger around. The owner of the keys belongs to the module and stays. */
export function inDirection(
  draft: WizardDraft,
  direction: TriggerDirection,
  installation: WebhookDeclarationInventory | null,
): WizardDraft {
  const names = namesIn(draft.choice, direction, installation)
  const turned = { ...draft, ...names, destination: direction === 'inbound' ? '' : draft.destination }
  // A key pasted for one sender must not follow a different destination.
  return direction === draft.direction ? turned : { ...turned, ...newKey(names.protocol), customSender: false }
}

/** The module the draft names, as the inventory has it now. */
export function draftInstallation(draft: WizardDraft, inventory: WizardInventory): WebhookDeclarationInventory | null {
  return inventory.open.find((d) => d.installationId === draft.installation?.id) ?? null
}

export type DraftAgainstInventory =
  | { readonly kind: 'stands'; readonly draft: WizardDraft }
  | { readonly kind: 'start_over'; readonly notice: string }

/** Settles a draft against a newer inventory. A draft that still fits comes back as it is. */
export function reconcileDraft(draft: WizardDraft, inventory: WizardInventory): DraftAgainstInventory {
  if (draft.installation === null) {
    if (draft.waiting === null || inventory.loading) return { kind: 'stands', draft }
    const { requestedId } = draft.waiting
    const arrived = { ...draft, waiting: null }
    const found = suggestedInstallation(inventory.open, draft.choice, requestedId)
    if (found === undefined) {
      const notice = requestedId ? unavailableNotice(inventory.open, requestedId) : draft.notice
      return { kind: 'stands', draft: { ...arrived, notice } }
    }
    const ids = found.bindings.map((b) => b.id)
    return {
      kind: 'stands',
      draft: {
        ...arrived,
        notice: null,
        installation: pinned(found),
        identity: { kind: 'installation' },
        bindingId: uniqueId(draft.bindingId || draft.choice.defaultBindingId, ids),
        port: draft.choice.source === 'signal'
          ? draft.choice.defaultPort
          : freeWebhookPort(draft.port || draft.choice.defaultPort, draft.direction, found.bindings),
      },
    }
  }
  const current = draftInstallation(draft, inventory)
  if (current !== null) {
    return webhookSelectionKey(current) === draft.installation.key
      ? { kind: 'stands', draft }
      : { kind: 'start_over', notice: '선택한 모듈이 바뀌어 입력한 키와 주소를 지웠습니다. 연결을 다시 선택해 주세요.' }
  }
  if (inventory.loading) return { kind: 'stands', draft }
  if (draft.retry?.mode === 'save') return {
    kind: 'start_over', notice: '원래 파일을 찾지 못했습니다. 새 모듈을 만들기 전에 기존 모듈을 확인하세요.',
  }
  if (inventory.read?.complete === false) {
    return { kind: 'start_over', notice: '목록을 일부만 불러와 선택한 모듈을 확인할 수 없습니다. 목록을 새로고침하고 다시 선택해 주세요.' }
  }
  return {
    kind: 'stands',
    draft: {
      ...draft,
      ...newSecrets(draft.choice, draft.protocol),
      installation: null,
      waiting: null,
      identity: { kind: 'installation' },
      notice: '선택했던 설치 모듈이 목록에서 사라져 새 모듈 자동 생성으로 전환했습니다.',
    },
  }
}

/** The ID a new module gets. */
export function newInstallationId(choice: WizardTriggerChoice, inventory: WizardInventory): string {
  return uniqueId(choice.source === 'signal' ? 'signal-hub' : 'webhook-hub', inventory.declarations.map((d) => d.installationId))
}

/** The two ends of the cable, or `null` when the operator wires it later. */
export function plannedJacks(
  draft: Pick<WizardDraft, 'direction' | 'groupInPort' | 'outboundEvent'>,
  target: WizardTarget,
  module: { readonly runId: string; readonly installationId: string; readonly port: string },
): { readonly fromJack: string; readonly toJack: string } | null {
  if (target.kind === 'none') return null
  const address = moduleAddrKey(target)
  const webhook = webhookJack(draft.direction, module.runId, module.installationId, module.port)
  return draft.direction === 'inbound'
    ? { fromJack: webhook, toJack: inJack(address, target.kind === 'keeper' ? 'inbox' : draft.groupInPort) }
    : { fromJack: outJack(address, draft.outboundEvent), toJack: webhook }
}
