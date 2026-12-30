/**
 * Saves a trigger the operator set up: the declaration, its signing key, then the cable.
 *
 * The three have separate outcomes. A declaration that is saved stays saved
 * when the key is refused or the cable cannot be drawn.
 */

import type { ApiError } from '../../core/transport'
import type { DeclarationDocument, DeclarationWrite } from '../runtime/addon-declaration'
import { readDeclaration, writeDeclaration } from '../runtime/addon-declaration-api'
import {
  requestEditedText,
  type DeclarationEditChange,
  type WebhookIdentity,
  type WebhookSpec,
} from '../runtime/addon-inputs'
import {
  isSafeWebhookComponent,
  matchesWebhookSource,
  parseWebhookKey,
  signalArgumentError,
  signalTransportForBinding,
  validateWebhookDraft,
  webhookEndpointPath,
  webhookJack,
  webhookSelectionKey,
  type WebhookDeclarationInventory,
  type WebhookKey,
  type WebhookSource,
} from '../runtime/addon-webhooks'
import type { WizardTriggerChoice } from '../runtime/addon-trigger-choices'
import {
  awaitsServiceKey,
  draftInstallation,
  isUrlTokenOutbound,
  lockedIdentity,
  newInstallationId,
  plannedJacks,
  targetIsListed,
  type WizardDraft,
  type WizardGroupOption,
  type WizardInventory,
  type WizardTarget,
} from './patchbay-wizard-draft'
import {
  KEY_ACCESS_DENIED,
  KEY_EXISTS,
  KEY_RECEIPT_UNKNOWN,
  KEY_UNCONFIRMED,
  checkKeyTarget,
  credentialFailure,
  credentialInputNotice,
  provisionWebhookKey,
  type KeyRegistration,
  type KeyTarget,
} from './patchbay-wizard-credential'
import { readTriggerFile } from './patchbay-wizard-write-ticket'
import { sameWiringTarget, type CableAwaitingKey, type WizardCable, type WizardPatchTarget, type WizardWireOutcome } from './patchbay-wizard-wire'

export const BINDING_CHANGED = '연결 설정이나 권한이 바뀌었습니다. 저장된 모듈을 확인하고 다시 선택해 주세요.'

/** A trigger whose declaration is saved. */
export interface WizardCompletion extends KeyTarget {
  /** The module as the inventory last had it, before or after this save. */
  readonly previousKey: string | null
  /** The inventory read asked for after the save. */
  readonly refreshId?: number
  readonly createdEpoch: number
  readonly choice: WizardTriggerChoice
  readonly customSender: boolean
  readonly patchbayJack: string
  readonly endpointPath: string | null
  readonly destination: string | null
  readonly toleranceSeconds: number | null
  readonly signalArg: string
  readonly registration: KeyRegistration
  readonly providerKeyPending: boolean
  readonly wireOutcome: WizardCable
}

/** The keys the last step can still show. The server never gives them back. */
export interface HeldKeys {
  readonly secret: WebhookKey | ''
  readonly bridgeToken: string
}

export const NO_KEYS: HeldKeys = { secret: '', bridgeToken: '' }

/** Why the form was not saved. `advanced`: the field to change is under the advanced settings. */
export interface WizardRefusal {
  readonly message: string
  readonly advanced: boolean
}

export type TriggerWrite = Exclude<DeclarationWrite, { readonly mode: 'remove' }>

export interface PendingTrigger {
  readonly change: TriggerWrite
  readonly installationId: string
  readonly runId: string
  readonly notice: string
}

export type ConnectResult =
  | ({ readonly kind: 'pending' } & PendingTrigger)
  | { readonly kind: 'connected'; readonly completion: WizardCompletion; readonly held: HeldKeys }
  /** Nothing was saved. `reread`: the inventory is out of date. */
  | { readonly kind: 'refused'; readonly refusal: WizardRefusal; readonly reread: boolean }
  /** The declaration is saved, and is no longer the one this form was made for. */
  | { readonly kind: 'start_over'; readonly notice: string }
  /** Nobody waits for the answer. */
  | { readonly kind: 'dropped'; readonly saved: boolean }

type Stopped = Exclude<ConnectResult, { readonly kind: 'connected' }>

const dropped = (saved: boolean): Stopped => ({ kind: 'dropped', saved })

function refused(message: string, reread = false): Stopped {
  return { kind: 'refused', refusal: { message, advanced: false }, reread }
}

/** `what` could not be done. An answer from an ended session says nothing. */
function failed(what: string, error: ApiError, reread = false): Stopped {
  if (error.kind === 'aborted' || error.kind === 'epoch_stale') return dropped(false)
  return refused(`${what} 실패: ${error.message}`, reread)
}

// A read started before the save can still report the old revision. Once
// the post-save read lands, an old revision means a rollback, even if the
// client never saw the intervening version in the inventory.
export function replacedBinding(
  inventory: WizardInventory,
  source: WebhookSource,
  previousKey: string | null,
  refreshId?: number,
): boolean {
  const current = inventory.declarations.find((d) => d.installationId === source.installationId)
  const fresh = refreshId !== undefined && inventory.read !== undefined && inventory.read.id >= refreshId
  if (!current) {
    if (inventory.read?.complete === false) return false
    return fresh || (!inventory.loading && previousKey !== null)
  }
  const key = webhookSelectionKey(current)
  return key !== webhookSelectionKey(source) && (fresh || key !== previousKey)
}

/** A form with nothing left to correct. */
export interface CheckedDraft {
  readonly draft: WizardDraft
  readonly key: WebhookKey
  readonly identity: WebhookIdentity
  readonly webhookId: string
  readonly spec: WebhookSpec
  /** `null` makes a new module. */
  readonly installation: WebhookDeclarationInventory | null
}

export function checkDraft(
  draft: WizardDraft,
  inventory: WizardInventory,
): { readonly ok: true; readonly value: CheckedDraft } | { readonly ok: false; readonly refusal: WizardRefusal } {
  const refuse = (message: string, advanced = false) => ({ ok: false as const, refusal: { message, advanced } })
  const { choice, direction, protocol } = draft
  if (choice.signalKind !== undefined) {
    const error = signalArgumentError(choice.signalKind, draft.signalArg)
    if (error !== null) return refuse(error)
  }
  const key = parseWebhookKey(protocol, draft.secret)
  if (!key.ok) return refuse(key.error)

  const installation = draftInstallation(draft, inventory)
  if (draft.retry?.mode === 'save' && (installation === null
    || installation.installationId !== draft.retry.id || webhookSelectionKey(installation) !== draft.installation?.key)) {
    return refuse(BINDING_CHANGED)
  }
  const typed = draft.identity
  const identity: WebhookIdentity = lockedIdentity(installation)
    ?? (typed.kind === 'keeper' ? { kind: 'keeper', keeper: typed.keeper.trim() } : typed)
  const secretName = `${draft.bindingId.trim().replace(/[^a-zA-Z0-9._-]/g, '_') || 'trigger'}_key`
  const checked = validateWebhookDraft(
    {
      id: draft.bindingId,
      direction,
      port: draft.port,
      destination: draft.destination,
      identityKind: identity.kind,
      keeperName: identity.kind === 'keeper' ? identity.keeper : '',
      protocol,
      secretName: isSafeWebhookComponent(secretName) ? secretName : 'trigger_key',
      timestampToleranceSeconds: draft.tolerance,
      eventKey: '',
      conditions: draft.conditions,
      turnContext: draft.turnContext,
    },
    installation?.bindings ?? [],
    null,
  )
  if (!checked.ok) return refuse(checked.error, direction === 'inbound' &&
    (draft.conditions.length > 0 || draft.turnContext.kind !== 'none'))
  const { webhookId, spec } = checked.value

  if (choice.signalKind !== undefined) {
    const transport = spec.direction === 'inbound'
      ? signalTransportForBinding({ id: webhookId, port: spec.outputId, direction: spec.direction })
      : null
    if (transport?.id !== choice.signalKind) {
      const reason = transport === null
        ? '이 연결 ID와 포트만으로는 신호 종류를 확인할 수 없습니다.'
        : `이 포트와 연결 ID는 ${transport.shortLabel} 신호로 열립니다.`
      return refuse(`${reason} ${choice.shortLabel} 연결을 유지하려면 Patchbay 포트 이름을 ${choice.defaultPort}로 바꾸세요.`, true)
    }
  }
  return { ok: true, value: { draft, key: key.value, identity, webhookId, spec, installation } }
}

// The server carries both packages, so a new installation names one and
// never a folder.
function newDeclarationToml(id: string, runId: string, choice: WizardTriggerChoice): string {
  const packageName = choice.source === 'signal' ? 'signal-triggers' : 'webhook'
  return [
    `id = ${JSON.stringify(id)}`,
    `run_id = ${JSON.stringify(runId)}`,
    `package = ${JSON.stringify(packageName)}`,
    'enabled = true',
    'operator_authority = true',
    '',
    '[binding]',
    'sources = []',
    '',
  ].join('\n')
}

interface Saved {
  readonly kind: 'saved'
  readonly keyPresent?: boolean
  readonly change: TriggerWrite
  readonly document: DeclarationDocument
  readonly installationId: string
  readonly runId: string
}

/** Applies `change` to the declaration text. The server owns the text, so it makes the edit. */
async function edited(
  text: string,
  change: DeclarationEditChange,
  what: string,
  wanted: () => boolean,
): Promise<{ readonly kind: 'text'; readonly text: string } | Stopped> {
  const result = await requestEditedText(text, change)
  if (!wanted()) return dropped(false)
  if (result.ok) return { kind: 'text', text: result.value }
  return result.error.stale ? dropped(false) : refused(`${what} 실패: ${result.error.message}`)
}

type BeforeTriggerWrite = (pending: PendingTrigger) => Promise<boolean>

async function saveTrigger(
  change: TriggerWrite, installationId: string, runId: string, what: string, wanted: () => boolean,
  beforeWrite: BeforeTriggerWrite,
): Promise<Saved | Stopped> {
  const prepared = await beforeWrite({
    change, installationId, runId, notice: '저장 응답을 확인하기 전에는 같은 선언을 다시 읽으세요.',
  })
  if (!prepared || !wanted()) return dropped(false)
  const result = await writeDeclaration(change)
  if (!wanted() || result.kind === 'stale') return dropped(result.kind !== 'refused' && result.kind !== 'stale')
  if (result.kind === 'refused') {
    return failed(what, result.error, result.error.kind === 'conflict_cas' || result.error.status === 409)
  }
  // The server may already have published the change. Stop before installing
  // a key or attaching a cable to an unverified declaration.
  if (result.kind !== 'confirmed') return { kind: 'pending', change, installationId, runId, notice: result.message }
  return { kind: 'saved', change, document: result.document, installationId, runId }
}

/** One write makes the module with its trigger in it, so a failure leaves no empty module behind. */
async function createModule(
  checked: CheckedDraft,
  inventory: WizardInventory,
  wanted: () => boolean,
  say: (stage: string) => void,
  beforeWrite: BeforeTriggerWrite,
): Promise<Saved | Stopped> {
  const { choice } = checked.draft
  const installationId = checked.draft.retry?.id ?? newInstallationId(choice, inventory)
  const runId = 'default'
  say('2/4 트리거 잭 선언 생성 중...')
  const text = await edited(
    newDeclarationToml(installationId, runId, choice),
    { kind: 'add_webhook', webhookId: checked.webhookId, webhook: checked.spec },
    '연결 구성', wanted,
  )
  if (text.kind !== 'text') return text
  return saveTrigger(
    { mode: 'create', fileName: `${installationId}.toml`, sourceText: text.text },
    installationId, runId, '트리거 모듈 생성', wanted, beforeWrite,
  )
}

/** Adds the trigger to a module, switching the module on when it is off. */
async function addToModule(
  checked: CheckedDraft,
  installation: WebhookDeclarationInventory,
  wanted: () => boolean,
  say: (stage: string) => void,
  beforeWrite: BeforeTriggerWrite,
): Promise<Saved | Stopped> {
  const read = await readDeclaration(installation.sourcePath)
  if (!wanted()) return dropped(false)
  if (!read.ok) return failed('선언 파일 읽기', read.error)
  const current = read.value
  if (!matchesWebhookSource(current, installation)) {
    return refused('선언 파일이 그사이 바뀌었습니다. 최신 상태를 확인한 뒤 다시 시도해 주세요.', true)
  }
  say('2/4 트리거 잭 선언 저장 중...')
  let text = current.sourceText
  if (!installation.enabled || current.enabled === false) {
    const next = await edited(text, { kind: 'set_enabled', enabled: true }, '선언 활성화', wanted)
    if (next.kind !== 'text') return next
    text = next.text
  }
  if (!installation.operatorAuthority) {
    const next = await edited(text, { kind: 'set_operator_authority', operatorAuthority: true }, 'operator_authority 활성화', wanted)
    if (next.kind !== 'text') return next
    text = next.text
  }
  const added = await edited(
    text, { kind: 'add_webhook', webhookId: checked.webhookId, webhook: checked.spec }, '연결 추가', wanted,
  )
  if (added.kind !== 'text') return added
  return saveTrigger(
    { mode: 'save', from: current, sourceText: added.text },
    installation.installationId, installation.runId, '선언 저장', wanted, beforeWrite,
  )
}

/** Only the active wizard owns this draft, key and original wiring choice. */
export interface TriggerPlan {
  readonly checked: CheckedDraft
  readonly target: WizardTarget
  readonly patch: WizardPatchTarget | undefined
  readonly epoch: number
}

export interface ObservedTrigger {
  readonly pending: PendingTrigger
  readonly file: DeclarationDocument
}

export type TriggerObservation =
  | { readonly kind: 'observed'; readonly trigger: ObservedTrigger }
  | { readonly kind: 'not_applied' | 'changed' | 'unknown' }

/** A complete webhook list can omit a file with an invalid declaration or a
 * duplicate id. Only a direct file observation can authorize another create. */
export async function observePendingTrigger(
  pending: PendingTrigger, checked: Pick<CheckedDraft, 'spec' | 'webhookId'>,
  inventory: WizardInventory,
): Promise<TriggerObservation> {
  const { change, installationId, runId } = pending
  const fileName = change.mode === 'create' ? change.fileName : change.from.fileName
  const sourcePath = change.mode === 'save' ? change.from.sourcePath : null
  const document = await readTriggerFile({ fileName, sourcePath, installationId, runId }, inventory)
  if (typeof document === 'string') return { kind: document }
  const { spec, webhookId } = checked
  const port = spec.direction === 'inbound' ? spec.outputId : spec.actionId
  if (document.sourceText === change.sourceText && document.enabled === true
    && document.webhookPorts?.some(binding =>
      binding.id === webhookId && binding.direction === spec.direction && binding.port === port,
    ) === true) return { kind: 'observed', trigger: { pending, file: document } }
  if (change.mode === 'save' && document.sourceRevision === change.from.sourceRevision
    && document.sourceText === change.from.sourceText) return { kind: 'not_applied' }
  return { kind: 'changed' }
}

export async function retryPendingTrigger(pending: PendingTrigger): Promise<string> {
  const outcome = await writeDeclaration(pending.change)
  switch (outcome.kind) {
    case 'confirmed': return '서버가 다시 보낸 저장을 확인했습니다. 현재 선언을 확인해 주세요.'
    case 'refused': return outcome.error.message
    case 'recheck':
    case 'unknown': return outcome.message
    case 'stale': return '현재 선언을 다시 확인해 주세요.'
  }
}

/** Read again before using an in-memory key. A peer may have edited the
 * declaration or registered a key after the operator inspected the file. */
async function confirmTrigger(
  checked: CheckedDraft, observed: ObservedTrigger, wanted: () => boolean, beforeWrite: BeforeTriggerWrite,
): Promise<Saved | Stopped> {
  const { pending, file } = observed
  const { installationId, runId } = pending
  const { identity, spec, webhookId } = checked
  const hold = (notice: string): Stopped => ({ ...pending, kind: 'pending', notice })
  const status = await checkKeyTarget({
    installationId, runId, bindingId: webhookId, identity,
    fileName: file.fileName, sourcePath: file.sourcePath, sourceRevision: file.sourceRevision,
    direction: spec.direction, protocol: spec.protocol, secretName: spec.secretName,
    port: spec.direction === 'inbound' ? spec.outputId : spec.actionId,
  })
  if (!wanted() || status === 'stale') return dropped(false)
  if (status === 'denied') return { kind: 'start_over', notice: KEY_ACCESS_DENIED }
  if (status === 'unknown') return hold(KEY_UNCONFIRMED)
  if (status === 'changed') return hold(BINDING_CHANGED)
  // An unchanged CAS syncs the file and verifies ownership. It cannot append
  // another binding or replace an intervening edit, even after a lost create.
  const saved = await saveTrigger({ mode: 'save', from: file, sourceText: file.sourceText },
    installationId, runId, '기존 설정 확인', wanted, beforeWrite)
  if (saved.kind === 'refused') return hold(saved.refusal.message)
  return saved.kind === 'saved' ? { ...saved, keyPresent: status === 'occupied' } : saved
}

/** The rack around the wizard. */
export interface WizardSurroundings {
  readonly inventory: WizardInventory
  readonly keepers: readonly string[]
  readonly groups: readonly WizardGroupOption[]
  readonly patch: WizardPatchTarget | undefined
  readonly wireCable: ((fromJack: string, toJack: string) => Promise<WizardWireOutcome>) | undefined
}

export function wiringStillSelected(cable: CableAwaitingKey, now: WizardSurroundings): boolean {
  return targetIsListed(cable.target, now.keepers, now.groups) && sameWiringTarget(cable.patch, now.patch)
}

/** Check the rack at the time of the key receipt, including after a retry. */
export async function wireAfterKey(cable: CableAwaitingKey, now: WizardSurroundings): Promise<WizardWireOutcome> {
  const { jacks } = cable
  if (!now.wireCable || !wiringStillSelected(cable, now)) {
    return { state: 'skipped', reason: '저장 중 패치 또는 대상이 바뀌어 자동 연결을 건너뛰었습니다.' }
  }
  return now.wireCable(jacks.fromJack, jacks.toJack)
}

export async function connectTrigger(
  plan: TriggerPlan,
  run: {
    readonly epoch: number
    readonly wanted: () => boolean
    /** The rack as it is now. The saves take long enough for it to change. */
    readonly around: () => WizardSurroundings
    readonly say: (stage: string) => void
    readonly beforeWrite: BeforeTriggerWrite
  },
  observed?: ObservedTrigger,
): Promise<ConnectResult> {
  const { checked, target } = plan
  const { draft, key, identity, webhookId, spec, installation } = checked
  const { wanted, around, say } = run
  if (plan.epoch !== run.epoch || !wanted()) return dropped(false)
  say(observed ? '저장한 트리거 확인 중…' : '1/4 트리거 모듈 준비 중...')
  const saved = observed
    ? await confirmTrigger(checked, observed, wanted, run.beforeWrite)
    : installation === null
      ? await createModule(checked, around().inventory, wanted, say, run.beforeWrite)
      : await addToModule(checked, installation, wanted, say, run.beforeWrite)
  if (saved.kind !== 'saved') return saved
  if (!wanted()) return dropped(true)

  const { document, installationId } = saved
  const source: WebhookSource = {
    installationId,
    fileName: document.fileName,
    sourcePath: document.sourcePath,
    sourceRevision: document.sourceRevision,
  }
  const previousKey = installation && webhookSelectionKey(installation)
  const startOver = (notice = BINDING_CHANGED): ConnectResult => ({ kind: 'start_over', notice })
  const replaced = () => replacedBinding(around().inventory, source, previousKey)
  const port = spec.direction === 'inbound' ? spec.outputId : spec.actionId
  const runId = saved.runId
  // Provision only the target named by the saved declaration. An older
  // server may omit the port projection, but a supplied one must agree.
  if (document.enabled !== true || document.runId !== runId
    || (document.installationId !== undefined && document.installationId !== installationId)
    || (document.webhookPorts !== null && !document.webhookPorts.some(binding =>
      binding.id === webhookId && binding.direction === spec.direction && binding.port === port))
    || (installation && document.sourcePath !== installation.sourcePath) || replaced()) {
    return { kind: 'pending', change: saved.change, installationId, runId, notice: BINDING_CHANGED }
  }

  say('3/4 서명 키 등록 중...')
  const recovering = observed !== undefined || draft.retry != null
  const provisioned = saved.keyPresent ? null
    : await provisionWebhookKey(identity, { ...source, bindingId: webhookId }, key, 'create')
  if (!wanted()) return dropped(true)
  if (replaced()) return startOver()
  let registration: KeyRegistration
  if (provisioned === null) {
    registration = { kind: 'occupied', notice: KEY_EXISTS }
  } else if (provisioned.ok) {
    registration = { kind: 'registered' }
  } else {
    const error = provisioned.error
    switch (credentialFailure(error)) {
      case 'ignore': return dropped(true)
      case 'denied': return startOver(KEY_ACCESS_DENIED)
      case 'occupied':
        registration = { kind: 'occupied', notice: KEY_EXISTS }
        break
      case 'unconfirmed':
        registration = { kind: 'retry', notice: KEY_RECEIPT_UNKNOWN }
        break
      case 'retry':
        registration = { kind: 'retry', notice: error.message }
        break
      case 'reselect':
        if (recovering) return {
          kind: 'pending', change: saved.change, installationId, runId,
          notice: error.code === 'declaration_changed' ? BINDING_CHANGED : KEY_UNCONFIRMED,
        }
        return startOver()
      case 'edit':
        return startOver(`모듈 설정은 저장했습니다. ${credentialInputNotice(error)} 저장한 모듈에서 키를 다시 등록하세요.`)
    }
  }

  const jacks = plannedJacks(draft, target, { runId, installationId, port })
  const keyProvisioned = registration.kind === 'registered'
  let wireOutcome: WizardCable = { state: 'skipped', reason: '직접 연결 선택' }
  const now = around()
  if (jacks !== null && now.wireCable !== undefined) {
    wireOutcome = { state: 'awaiting_key', target, patch: plan.patch, jacks }
    if (keyProvisioned) {
      say('4/4 Patchbay 케이블 자동 연결 중...')
      wireOutcome = await wireAfterKey(wireOutcome, now)
      if (!wanted()) return dropped(true)
      if (replaced()) return startOver()
    }
  }

  const providerKeyPending = awaitsServiceKey(draft)
  // The service's setup and automatic registration only use the host copy.
  // A failed write keeps the key for the explicit retry.
  const spent = keyProvisioned && (providerKeyPending || isUrlTokenOutbound(draft.direction, draft.protocol))
  return {
    kind: 'connected',
    held: spent ? NO_KEYS : { secret: key, bridgeToken: draft.bridgeToken },
    completion: {
      ...source,
      previousKey,
      createdEpoch: run.epoch,
      choice: draft.choice,
      direction: draft.direction,
      protocol: draft.protocol,
      customSender: draft.customSender,
      runId,
      bindingId: webhookId,
      port,
      patchbayJack: webhookJack(draft.direction, runId, installationId, port),
      endpointPath: draft.direction === 'inbound' ? webhookEndpointPath(installationId, webhookId) : null,
      destination: spec.direction === 'outbound' ? spec.destination : null,
      toleranceSeconds: spec.direction === 'inbound' ? (spec.timestampToleranceSeconds ?? null) : null,
      signalArg: draft.signalArg,
      identity,
      secretName: spec.secretName,
      registration,
      providerKeyPending,
      wireOutcome,
    },
  }
}
