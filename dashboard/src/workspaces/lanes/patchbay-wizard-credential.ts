/** Credential ownership, fresh inventory and registration for the trigger wizard. */

import { apiReadOnce, isMoot, type ApiError } from '../../core/transport'
import type { WebhookIdentity, WebhookProtocol } from '../runtime/addon-inputs'
import {
  decodeWebhookInventoryPayload,
  LANE_ADDON_WEBHOOKS_PATH,
  provisionInstallationWebhookKey,
  provisionKeeperWebhookKey,
  webhookSelectionKey,
  type WebhookKey,
  type WebhookSource,
} from '../runtime/addon-webhooks'
import type { TriggerDirection } from './patchbay-wizard-draft'

export type KeyRegistration =
  | { readonly kind: 'registered'; readonly replaced?: true }
  | { readonly kind: 'replacement_unconfirmed' }
  | { readonly kind: 'retry' | 'occupied' | 'missing'; readonly notice: string }

export const KEY_EXISTS = '이미 키가 있습니다. 기존 키를 변경하지 않았습니다. 앞선 요청이 저장한 키이거나 예전 키일 수 있습니다. 값을 모르면 이 화면의 키로 교체하세요.'
export const KEY_MISSING = '지금은 등록된 키가 없습니다. 키와 배선은 변경하지 않았습니다.'
export const KEY_RECEIPT_UNKNOWN = '응답에서 요청한 연결의 키 등록을 확인하지 못했습니다. 키 상태를 먼저 확인하세요.'
export const KEY_ACCESS_DENIED = '서명 키를 관리할 수 없습니다. 로그인 상태와 이 연결의 키 관리 권한을 확인하세요.'

export interface KeyTarget extends WebhookSource {
  readonly direction: TriggerDirection
  readonly protocol: WebhookProtocol
  readonly runId: string
  readonly bindingId: string
  readonly port: string
  readonly identity: WebhookIdentity
  readonly secretName: string
}

type CredentialFailure = 'ignore' | 'denied' | 'occupied' | 'unconfirmed' | 'retry' | 'edit' | 'reselect'

function denied(error: ApiError) {
  return error.kind === 'unauthorized' || error.kind === 'forbidden' || error.kind === 'csrf_rejected'
}

/** An unusable receipt can follow a successful write to the original binding. */
export function credentialFailure(error: ApiError): CredentialFailure {
  if (isMoot(error)) return 'ignore'
  if (denied(error)) return 'denied'
  if (error.status === 409 && error.code === 'credential_exists') return 'occupied'
  if (error.kind === 'decode') return 'unconfirmed'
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
  key: WebhookKey,
  intent: 'create' | 'replace',
) {
  const request = {
    createOnly: intent === 'create',
    installationId: binding.installationId,
    bindingId: binding.bindingId,
    expectedSourceRevision: binding.sourceRevision,
    key,
  }
  return identity.kind === 'keeper'
    ? provisionKeeperWebhookKey(identity.keeper, request)
    : provisionInstallationWebhookKey(request)
}

/** An interrupted key write may already have published the file. Check the
 * current binding before retrying. Only create_only protects the write itself. */
export async function checkKeyTarget(target: KeyTarget): Promise<'missing' | 'occupied' | 'denied' | 'changed' | 'unknown' | 'stale'> {
  const { installationId, identity, bindingId } = target
  const current = await apiReadOnce({
    method: 'GET', cache: 'no-store',
    path: `${LANE_ADDON_WEBHOOKS_PATH}?installation_id=${encodeURIComponent(installationId)}`,
  }, { decode: raw => decodeWebhookInventoryPayload(raw) })
  if (!current.ok) return isMoot(current.error) ? 'stale' : denied(current.error) ? 'denied' : 'unknown'
  if (!current.value.complete) return 'unknown'
  const matches = current.value.declarations.filter(d => d.installationId === installationId)
  const module = matches[0]
  if (!module || matches.length !== 1 || webhookSelectionKey(target) !== webhookSelectionKey(module)
    || module.fileName !== target.fileName || module.runId !== target.runId
    || !module.operatorAuthority || !module.enabled) return 'changed'
  const bindings = module.bindings.filter(b => b.id === bindingId)
  const binding = bindings[0]
  if (!binding || bindings.length !== 1 || binding.direction !== target.direction || binding.port !== target.port
    || binding.identity.kind !== identity.kind
    || (binding.identity.kind === 'keeper' && identity.kind === 'keeper' && binding.identity.keeper !== identity.keeper)
    || binding.secretName !== target.secretName || binding.protocol !== target.protocol) return 'changed'
  if (!binding.canProvision) return 'denied'
  if (binding.credentialStatus === 'ready' || binding.credentialStatus === 'needs_reapproval'
    || binding.credentialStatus === 'invalid_key') return 'occupied'
  if (binding.credentialStatus === 'storage_unavailable') return 'unknown'
  return binding.credentialStatus === 'missing' ? 'missing' : 'changed'
}

export const KEY_UNCONFIRMED = '현재 키 상태를 확인할 수 없어 등록과 배선을 멈췄습니다. 잠시 뒤 다시 확인하세요.'
