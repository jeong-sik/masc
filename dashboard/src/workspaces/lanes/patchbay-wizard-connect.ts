/**
 * Saves a trigger the operator set up: the declaration, its signing key, then the cable.
 *
 * The three have separate outcomes. A declaration that is saved stays saved
 * when the key is refused or the cable cannot be drawn.
 */

import { apiGet, apiMutate, type ApiError } from '../../core'
import type { Result } from '../../lib/result'
import {
  decodeDeclarationDocument,
  decodeDeclarationReceipt,
  type DeclarationDocument,
  type DeclarationReceipt,
} from '../runtime/addon-declaration'
import {
  requestEditedText,
  type DeclarationEditChange,
  type WebhookIdentity,
  type WebhookProtocol,
  type WebhookSpec,
} from '../runtime/addon-inputs'
import {
  isSafeWebhookComponent,
  matchesWebhookSource,
  provisionInstallationWebhookKey,
  provisionKeeperWebhookKey,
  signalArgumentError,
  signalTransportForBinding,
  validateWebhookDraft,
  validateWebhookKey,
  webhookJack,
  webhookSelectionKey,
  type WebhookDeclarationInventory,
  type WebhookSource,
} from '../runtime/addon-webhooks'
import type { WizardTriggerChoice } from './patchbay-trigger-choices'
import {
  awaitsServiceKey,
  draftInstallation,
  isUrlTokenOutbound,
  lockedIdentity,
  newInstallationId,
  plannedJacks,
  targetIsListed,
  type TriggerDirection,
  type WizardDraft,
  type WizardGroupOption,
  type WizardInventory,
  type WizardTarget,
} from './patchbay-wizard-draft'
import { sameWiringTarget, type WizardPatchTarget, type WizardWireOutcome } from './patchbay-wizard-wire'

const DECLARATION_PATH = '/api/v1/lane-addons/declaration'

export const BINDING_CHANGED = '연결 설정이나 권한이 바뀌었습니다. 저장된 모듈을 확인하고 다시 선택해 주세요.'

/** A trigger whose declaration is saved. */
export interface WizardCompletion extends WebhookSource {
  /** The module as the inventory last had it, before or after this save. */
  readonly previousKey: string | null
  /** The inventory read asked for after the save. */
  readonly refreshId?: number
  readonly createdEpoch: number
  readonly choice: WizardTriggerChoice
  readonly direction: TriggerDirection
  readonly protocol: WebhookProtocol
  readonly customSender: boolean
  readonly runId: string
  readonly bindingId: string
  readonly port: string
  readonly patchbayJack: string
  readonly endpointPath: string | null
  readonly destination: string | null
  readonly toleranceSeconds: number | null
  readonly signalArg: string
  readonly identity: WebhookIdentity
  readonly keyProvisioned: boolean
  readonly providerKeyPending: boolean
  readonly keyCanRetry: boolean
  readonly keyError: string | null
  readonly wireOutcome: WizardWireOutcome
}

/** The keys the last step can still show. The server never gives them back. */
export interface HeldKeys {
  readonly secret: string
  readonly bridgeToken: string
}

export const NO_KEYS: HeldKeys = { secret: '', bridgeToken: '' }

/** Why the form was not saved. `advanced`: the field to change is under the advanced settings. */
export interface WizardRefusal {
  readonly message: string
  readonly advanced: boolean
}

export type ConnectResult =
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

type CredentialFailure = 'ignore' | 'retry' | 'edit' | 'reselect'

/** What the operator can do about a key the server did not take. */
export function credentialFailure(error: ApiError): CredentialFailure {
  if (error.kind === 'aborted' || error.kind === 'epoch_stale') return 'ignore'
  if (error.retryable || error.status === 408 || error.status === 429) return 'retry'
  return error.kind === 'validation' ? 'edit' : 'reselect'
}

export function credentialInputNotice(error: ApiError): string {
  return error.status === 413
    ? '서명 키 등록 요청이 너무 큽니다. 키 길이를 확인해 주세요.'
    : '서명 키를 등록할 수 없습니다. 입력한 값을 확인해 주세요.'
}

/** Registers the signing key with whoever owns it. */
export function provisionWebhookKey(
  identity: WebhookIdentity,
  binding: Pick<WebhookSource, 'installationId' | 'sourceRevision'> & { readonly bindingId: string },
  key: string,
) {
  const request = {
    installationId: binding.installationId,
    bindingId: binding.bindingId,
    expectedSourceRevision: binding.sourceRevision,
    key,
  }
  return identity.kind === 'keeper'
    ? provisionKeeperWebhookKey(identity.keeper, request)
    : provisionInstallationWebhookKey(request)
}

/** The declaration file as it is on the server now. */
export function readDeclaration(sourcePath: string): Promise<Result<DeclarationDocument, ApiError>> {
  return apiGet<DeclarationDocument>(
    `${DECLARATION_PATH}?source_path=${encodeURIComponent(sourcePath)}`,
    { decode: (raw) => decodeDeclarationDocument(raw, `GET ${DECLARATION_PATH}`) },
  )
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
  readonly key: string
  readonly identity: WebhookIdentity
  readonly webhookId: string
  readonly spec: WebhookSpec
  /** `null` makes a new module. */
  readonly installation: WebhookDeclarationInventory | null
}

const CONTROL_CHARACTERS = /[\x00-\x1f\x7f]/

/** What is wrong with a signing key as typed. `null` when it can be registered. */
export function keyProblem(protocol: WebhookProtocol, key: string): string | null {
  if (CONTROL_CHARACTERS.test(key)) {
    return '서명 키에 줄바꿈이나 제어문자가 포함되어 있습니다. 공백·줄바꿈을 제거한 키를 입력해 주세요.'
  }
  return validateWebhookKey(protocol, key)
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
  const key = draft.secret.trim()
  const problem = keyProblem(protocol, key)
  if (problem !== null) return refuse(problem)

  const installation = draftInstallation(draft, inventory)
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
    },
    installation?.bindings ?? [],
    null,
  )
  if (!checked.ok) return refuse(checked.error)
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
  return { ok: true, value: { draft, key, identity, webhookId, spec, installation } }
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

async function writeDeclaration(body: Readonly<Record<string, unknown>>, what: string, wanted: () => boolean) {
  const result = await apiMutate<DeclarationReceipt>('POST', DECLARATION_PATH, body, { decode: decodeDeclarationReceipt })
  if (!wanted()) return dropped(result.ok)
  if (result.ok) return { kind: 'written' as const, document: result.value.document }
  return failed(what, result.error, result.error.kind === 'conflict_cas' || result.error.status === 409)
}

/** One write makes the module with its trigger in it, so a failure leaves no empty module behind. */
async function createModule(
  checked: CheckedDraft,
  inventory: WizardInventory,
  wanted: () => boolean,
  say: (stage: string) => void,
): Promise<Saved | Stopped> {
  const { choice } = checked.draft
  const installationId = newInstallationId(choice, inventory)
  const runId = 'default'
  say('2/4 트리거 잭 선언 생성 중...')
  const text = await edited(
    newDeclarationToml(installationId, runId, choice),
    { kind: 'add_webhook', webhookId: checked.webhookId, webhook: checked.spec },
    '연결 구성', wanted,
  )
  if (text.kind !== 'text') return text
  const written = await writeDeclaration(
    { mode: 'create', file_name: `${installationId}.toml`, source_text: text.text },
    '트리거 모듈 생성', wanted,
  )
  return written.kind === 'written' ? { kind: 'saved', document: written.document, installationId, runId } : written
}

/** Adds the trigger to a module, switching the module on when it is off. */
async function addToModule(
  checked: CheckedDraft,
  installation: WebhookDeclarationInventory,
  wanted: () => boolean,
  say: (stage: string) => void,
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
  const written = await writeDeclaration({
    mode: 'save',
    file_name: current.fileName,
    source_text: added.text,
    expected_source_revision: current.sourceRevision,
  }, '선언 저장', wanted)
  return written.kind === 'written'
    ? { kind: 'saved', document: written.document, installationId: installation.installationId, runId: installation.runId }
    : written
}

/** The rack around the wizard. */
export interface WizardSurroundings {
  readonly inventory: WizardInventory
  readonly keepers: readonly string[]
  readonly groups: readonly WizardGroupOption[]
  readonly patch: WizardPatchTarget | undefined
  readonly wireCable: ((fromJack: string, toJack: string) => Promise<WizardWireOutcome>) | undefined
}

export async function connectTrigger(
  checked: CheckedDraft,
  target: WizardTarget,
  run: {
    readonly epoch: number
    readonly wanted: () => boolean
    /** The rack as it is now. The saves take long enough for it to change. */
    readonly around: () => WizardSurroundings
    readonly say: (stage: string) => void
  },
): Promise<ConnectResult> {
  const { draft, key, identity, webhookId, spec, installation } = checked
  const { wanted, around, say } = run
  const asked = around()
  say('1/4 트리거 모듈 준비 중...')
  const saved = installation === null
    ? await createModule(checked, asked.inventory, wanted, say)
    : await addToModule(checked, installation, wanted, say)
  if (saved.kind !== 'saved') return saved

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
  if ((document.installationId !== undefined && document.installationId !== installationId)
    || (installation && document.sourcePath !== installation.sourcePath) || replaced()) return startOver()

  say('3/4 서명 키 등록 중...')
  const provisioned = await provisionWebhookKey(identity, { ...source, bindingId: webhookId }, key)
  if (!wanted()) return dropped(true)
  if (replaced()) return startOver()
  let keyError: string | null = null
  if (!provisioned.ok) {
    switch (credentialFailure(provisioned.error)) {
      case 'ignore': return dropped(true)
      case 'reselect': return startOver()
      case 'edit':
        return startOver(`모듈 설정은 저장했습니다. ${credentialInputNotice(provisioned.error)} 저장한 모듈에서 키를 다시 등록하세요.`)
      case 'retry': keyError = provisioned.error.message
    }
  }

  const port = spec.direction === 'inbound' ? spec.outputId : spec.actionId
  const runId = document.runId ?? saved.runId
  const jacks = plannedJacks(draft, target, { runId, installationId, port })
  let wireOutcome: WizardWireOutcome = { state: 'skipped', reason: '직접 연결 선택' }
  const now = around()
  if (jacks !== null && (!targetIsListed(target, now.keepers, now.groups) || !sameWiringTarget(asked.patch, now.patch))) {
    wireOutcome = { state: 'skipped', reason: '저장 중 패치 또는 대상이 바뀌어 자동 연결을 건너뛰었습니다.' }
  } else if (jacks !== null && now.wireCable !== undefined) {
    say('4/4 Patchbay 케이블 자동 연결 중...')
    wireOutcome = await now.wireCable(jacks.fromJack, jacks.toJack)
    if (!wanted()) return dropped(true)
    if (replaced()) return startOver()
  }

  const keyProvisioned = keyError === null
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
      endpointPath: draft.direction === 'inbound'
        ? `/api/v1/lane-webhooks/${encodeURIComponent(installationId)}/${encodeURIComponent(webhookId)}`
        : null,
      destination: spec.direction === 'outbound' ? spec.destination : null,
      toleranceSeconds: spec.direction === 'inbound' ? (spec.timestampToleranceSeconds ?? null) : null,
      signalArg: draft.signalArg,
      identity,
      keyProvisioned,
      providerKeyPending,
      keyCanRetry: !keyProvisioned,
      keyError,
      wireOutcome,
    },
  }
}
