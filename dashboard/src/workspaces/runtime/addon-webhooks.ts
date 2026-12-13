/**
 * Webhook connector inventory, credential status, client-side validation,
 * cryptographic signing key generation, and write-only key provisioning for
 * both Add-ons (`GET /api/v1/lane-addons/webhooks`,
 * `POST /api/v1/lane-addons/webhook-credentials`) and Keeper Config
 * (`GET /api/v1/keepers/:keeper/webhooks`,
 * `POST /api/v1/keepers/:keeper/webhook-credentials`).
 *
 * Key bytes are write-only: nothing read from the server ever carries a secret,
 * and submitted keys are never cached or logged.
 */

import { apiGet, apiMutate, type ApiError } from '../../core'
import { err, ok, type Result } from '../../lib/result'
import {
  describeWireType,
  expectRequiredArrayField,
  expectRequiredRecordField,
  expectRequiredStringField,
  expectStringElements,
  expectWireRecord,
} from '../../lib/wire-decode'
import type { WebhookPort } from './addon-declaration'
import type { WebhookIdentity, WebhookProtocol, WebhookSpec } from './addon-inputs'

export const LANE_ADDON_WEBHOOKS_PATH = '/api/v1/lane-addons/webhooks'
export const INSTALLATION_WEBHOOK_CREDENTIAL_PATH = '/api/v1/lane-addons/webhook-credentials'
export const DEFAULT_STANDARD_TOLERANCE_SECONDS = 300

const WEBHOOK_KEY_BYTES = 32
const STANDARD_KEY_MIN_BYTES = 24
const STANDARD_KEY_MAX_BYTES = 64

export const WEBHOOK_CREDENTIAL_STATUSES = [
  'ready',
  'missing',
  'needs_reapproval',
  'invalid_key',
  'identity_unavailable',
  'operator_authority_required',
  'declaration_disabled',
  'storage_unavailable',
] as const

export type WebhookCredentialStatus = (typeof WEBHOOK_CREDENTIAL_STATUSES)[number]

export interface CredentialStatusDisplay {
  readonly label: string
  readonly tone: 'ok' | 'warn' | 'err'
  readonly detail: string
}

export const WEBHOOK_CREDENTIAL_STATUS_INFO: Readonly<Record<WebhookCredentialStatus, CredentialStatusDisplay>> = {
  ready: {
    label: '키 준비됨',
    tone: 'ok',
    detail: '호스트가 서명 키와 선언 승인 상태를 확인했습니다.',
  },
  missing: {
    label: '키 미설정',
    tone: 'err',
    detail: '서명 키가 아직 등록되지 않았습니다. 수신 요청은 503으로 거부되고 발신은 실행되지 않습니다.',
  },
  needs_reapproval: {
    label: '재승인 필요',
    tone: 'warn',
    detail: '선언의 대상 주소·프로토콜·시크릿 이름이 바뀌어 소유자가 키를 다시 저장해 승인해야 합니다.',
  },
  invalid_key: {
    label: '키 형식 오류',
    tone: 'err',
    detail: '저장된 키가 프로토콜 형식과 맞지 않습니다. 새 키를 저장해 교체하세요.',
  },
  identity_unavailable: {
    label: 'Keeper 미인정',
    tone: 'err',
    detail: '대상 Keeper가 등록되지 않았거나 소유자가 비활성 상태입니다.',
  },
  operator_authority_required: {
    label: '운영자 권한 필요',
    tone: 'warn',
    detail: 'Webhook 연결은 선언에 operator_authority = true 가 켜져 있어야 동작합니다.',
  },
  declaration_disabled: {
    label: '선언 꺼짐',
    tone: 'warn',
    detail: '선언이 enabled = false 상태입니다. 선언을 켜면 키를 사용할 수 있습니다.',
  },
  storage_unavailable: {
    label: '저장소 오류',
    tone: 'err',
    detail: '호스트 시크릿 저장소에 접근할 수 없습니다. 디렉터리 권한을 확인하세요.',
  },
}

export interface WebhookBindingInventory {
  readonly id: string
  readonly identity: WebhookIdentity
  readonly direction: 'inbound' | 'outbound'
  readonly port: string
  readonly destination: string | null
  readonly endpointPath: string | null
  readonly patchbayJack: string
  readonly protocol: WebhookProtocol
  readonly secretName: string
  readonly timestampToleranceSeconds: number | null
  readonly credentialStatus: WebhookCredentialStatus
  readonly canProvision: boolean
}

export interface WebhookDeclarationInventory {
  readonly installationId: string
  readonly runId: string
  readonly packageId: string
  readonly fileName: string
  readonly sourcePath: string
  readonly sourceRevision: string
  readonly enabled: boolean
  readonly operatorAuthority: boolean
  readonly forbidsBindingSources: boolean
  readonly forbidsBindingRecords: boolean
  readonly availableOutputs: readonly string[]
  readonly availableActions: readonly string[]
  readonly bindings: readonly WebhookBindingInventory[]
}

export interface WebhookInventoryPayload {
  readonly complete: boolean
  readonly declarations: readonly WebhookDeclarationInventory[]
}

export interface KeeperWebhookConnection {
  readonly installationId: string
  readonly runId: string
  readonly fileName: string
  readonly sourcePath: string
  readonly sourceRevision: string
  readonly enabled: boolean
  readonly operatorAuthority: boolean
  readonly bindingId: string
  readonly direction: 'inbound' | 'outbound'
  readonly port: string
  readonly destination: string | null
  readonly endpointPath: string | null
  readonly patchbayJack: string
  readonly protocol: WebhookProtocol
  readonly secretName: string
  readonly timestampToleranceSeconds: number | null
  readonly credentialStatus: WebhookCredentialStatus
  readonly canProvision: boolean
}

export interface KeeperWebhooksPayload {
  readonly keeper: string
  readonly complete: boolean
  readonly connections: readonly KeeperWebhookConnection[]
}

export interface ProvisionWebhookKeyRequest {
  readonly installationId: string
  readonly bindingId: string
  readonly expectedSourceRevision: string
  readonly key: string
}

export interface ProvisionWebhookKeyReceipt {
  readonly state: 'provisioned'
  readonly installationId: string
  readonly bindingId: string
}

function expectBooleanField(record: Record<string, unknown>, field: string, context: string): boolean {
  const value = record[field]
  if (typeof value !== 'boolean') {
    throw new Error(`${context}: "${field}" 필드는 필수 boolean 입니다 (${describeWireType(value)} 수신).`)
  }
  return value
}

function expectNullableStringField(record: Record<string, unknown>, field: string, context: string): string | null {
  const value = record[field]
  if (value === null) return null
  if (typeof value !== 'string') {
    throw new Error(`${context}: "${field}" 필드는 문자열이나 null 이어야 합니다 (${describeWireType(value)} 수신).`)
  }
  return value
}

function expectNullableIntField(record: Record<string, unknown>, field: string, context: string): number | null {
  const value = record[field]
  if (value === null) return null
  if (typeof value !== 'number' || !Number.isSafeInteger(value)) {
    throw new Error(`${context}: "${field}" 필드는 정수나 null 이어야 합니다 (${describeWireType(value)} 수신).`)
  }
  return value
}

function decodeDirection(raw: string, context: string): 'inbound' | 'outbound' {
  if (raw === 'inbound' || raw === 'outbound') return raw
  throw new Error(`${context}: 알 수 없는 Webhook 방향 "${raw}" 입니다.`)
}

function decodeProtocol(raw: string, context: string): WebhookProtocol {
  if (raw === 'masc_v1' || raw === 'standard_v1') return raw
  throw new Error(`${context}: 알 수 없는 Webhook 프로토콜 "${raw}" 입니다.`)
}

function decodeCredentialStatus(raw: string, context: string): WebhookCredentialStatus {
  const found = WEBHOOK_CREDENTIAL_STATUSES.find((status) => status === raw)
  if (found === undefined) {
    throw new Error(`${context}: 알 수 없는 Webhook 키 상태 "${raw}" 입니다.`)
  }
  return found
}

function decodeIdentity(raw: unknown, context: string): WebhookIdentity {
  const rec = expectWireRecord(raw, context)
  const kind = expectRequiredStringField(rec, 'kind', context)
  if (kind === 'installation') return { kind: 'installation' }
  if (kind === 'keeper') {
    return { kind: 'keeper', keeper: expectRequiredStringField(rec, 'keeper', context) }
  }
  throw new Error(`${context}: 알 수 없는 Webhook 소유 주체 "${kind}" 입니다.`)
}

function decodeBindingInventory(raw: unknown, context: string): WebhookBindingInventory {
  const rec = expectWireRecord(raw, context)
  return {
    id: expectRequiredStringField(rec, 'id', context),
    identity: decodeIdentity(expectRequiredRecordField(rec, 'identity', context), `${context}.identity`),
    direction: decodeDirection(expectRequiredStringField(rec, 'direction', context), context),
    port: expectRequiredStringField(rec, 'port', context),
    destination: expectNullableStringField(rec, 'destination', context),
    endpointPath: expectNullableStringField(rec, 'endpoint_path', context),
    patchbayJack: expectRequiredStringField(rec, 'patchbay_jack', context),
    protocol: decodeProtocol(expectRequiredStringField(rec, 'protocol', context), context),
    secretName: expectRequiredStringField(rec, 'secret_name', context),
    timestampToleranceSeconds: expectNullableIntField(rec, 'timestamp_tolerance_seconds', context),
    credentialStatus: decodeCredentialStatus(expectRequiredStringField(rec, 'credential_status', context), context),
    canProvision: expectBooleanField(rec, 'can_provision', context),
  }
}

export function decodeWebhookInventoryPayload(raw: unknown, context = `GET ${LANE_ADDON_WEBHOOKS_PATH}`): WebhookInventoryPayload {
  const rec = expectWireRecord(raw, context)
  return {
    complete: expectBooleanField(rec, 'complete', context),
    declarations: expectRequiredArrayField<unknown>(rec, 'declarations', context).map((item, idx) => {
      const path = `${context} declarations[${idx}]`
      const d = expectWireRecord(item, path)
      return {
        installationId: expectRequiredStringField(d, 'installation_id', path),
        runId: expectRequiredStringField(d, 'run_id', path),
        packageId: expectRequiredStringField(d, 'package_id', path),
        fileName: expectRequiredStringField(d, 'file_name', path),
        sourcePath: expectRequiredStringField(d, 'source_path', path),
        sourceRevision: expectRequiredStringField(d, 'source_revision', path),
        enabled: expectBooleanField(d, 'enabled', path),
        operatorAuthority: expectBooleanField(d, 'operator_authority', path),
        forbidsBindingSources: expectBooleanField(d, 'forbids_binding_sources', path),
        forbidsBindingRecords: expectBooleanField(d, 'forbids_binding_records', path),
        availableOutputs: expectStringElements(
          expectRequiredArrayField<unknown>(d, 'available_outputs', path),
          'available_outputs',
          path,
        ),
        availableActions: expectStringElements(
          expectRequiredArrayField<unknown>(d, 'available_actions', path),
          'available_actions',
          path,
        ),
        bindings: expectRequiredArrayField<unknown>(d, 'bindings', path).map((b, bIdx) =>
          decodeBindingInventory(b, `${path} bindings[${bIdx}]`),
        ),
      }
    }),
  }
}

export function decodeKeeperWebhooksPayload(raw: unknown, context = 'GET /api/v1/keepers/:keeper/webhooks'): KeeperWebhooksPayload {
  const rec = expectWireRecord(raw, context)
  return {
    keeper: expectRequiredStringField(rec, 'keeper', context),
    complete: expectBooleanField(rec, 'complete', context),
    connections: expectRequiredArrayField<unknown>(rec, 'connections', context).map((item, idx) => {
      const path = `${context} connections[${idx}]`
      const c = expectWireRecord(item, path)
      return {
        installationId: expectRequiredStringField(c, 'installation_id', path),
        runId: expectRequiredStringField(c, 'run_id', path),
        fileName: expectRequiredStringField(c, 'file_name', path),
        sourcePath: expectRequiredStringField(c, 'source_path', path),
        sourceRevision: expectRequiredStringField(c, 'source_revision', path),
        enabled: expectBooleanField(c, 'enabled', path),
        operatorAuthority: expectBooleanField(c, 'operator_authority', path),
        bindingId: expectRequiredStringField(c, 'binding_id', path),
        direction: decodeDirection(expectRequiredStringField(c, 'direction', path), path),
        port: expectRequiredStringField(c, 'port', path),
        destination: expectNullableStringField(c, 'destination', path),
        endpointPath: expectNullableStringField(c, 'endpoint_path', path),
        patchbayJack: expectRequiredStringField(c, 'patchbay_jack', path),
        protocol: decodeProtocol(expectRequiredStringField(c, 'protocol', path), path),
        secretName: expectRequiredStringField(c, 'secret_name', path),
        timestampToleranceSeconds: expectNullableIntField(c, 'timestamp_tolerance_seconds', path),
        credentialStatus: decodeCredentialStatus(expectRequiredStringField(c, 'credential_status', path), path),
        canProvision: expectBooleanField(c, 'can_provision', path),
      }
    }),
  }
}

export function decodeProvisionReceipt(raw: unknown, context: string): ProvisionWebhookKeyReceipt {
  const rec = expectWireRecord(raw, context)
  const state = expectRequiredStringField(rec, 'state', context)
  if (state !== 'provisioned') {
    throw new Error(`${context}: 예상치 못한 응답 상태 "${state}" 입니다.`)
  }
  return {
    state,
    installationId: expectRequiredStringField(rec, 'installation_id', context),
    bindingId: expectRequiredStringField(rec, 'binding_id', context),
  }
}

export function fetchLaneAddonWebhooks(
  installationId?: string,
  signal?: AbortSignal,
): Promise<Result<WebhookInventoryPayload, ApiError>> {
  const query = installationId ? `?installation_id=${encodeURIComponent(installationId)}` : ''
  const path = `${LANE_ADDON_WEBHOOKS_PATH}${query}`
  return apiGet<WebhookInventoryPayload>(path, {
    signal,
    decode: (raw) => decodeWebhookInventoryPayload(raw, `GET ${path}`),
  })
}

export function fetchKeeperWebhooks(
  keeperName: string,
  signal?: AbortSignal,
): Promise<Result<KeeperWebhooksPayload, ApiError>> {
  const path = `/api/v1/keepers/${encodeURIComponent(keeperName)}/webhooks`
  return apiGet<KeeperWebhooksPayload>(path, {
    signal,
    decode: (raw) => decodeKeeperWebhooksPayload(raw, `GET ${path}`),
  })
}

export function provisionInstallationWebhookKey(
  req: ProvisionWebhookKeyRequest,
): Promise<Result<ProvisionWebhookKeyReceipt, ApiError>> {
  return apiMutate<ProvisionWebhookKeyReceipt>('POST', INSTALLATION_WEBHOOK_CREDENTIAL_PATH, {
    installation_id: req.installationId,
    binding_id: req.bindingId,
    expected_source_revision: req.expectedSourceRevision,
    key: req.key,
  }, {
    decode: (raw) => decodeProvisionReceipt(raw, `POST ${INSTALLATION_WEBHOOK_CREDENTIAL_PATH}`),
  })
}

export function provisionKeeperWebhookKey(
  keeperName: string,
  req: ProvisionWebhookKeyRequest,
): Promise<Result<ProvisionWebhookKeyReceipt, ApiError>> {
  const path = `/api/v1/keepers/${encodeURIComponent(keeperName)}/webhook-credentials`
  return apiMutate<ProvisionWebhookKeyReceipt>('POST', path, {
    installation_id: req.installationId,
    binding_id: req.bindingId,
    expected_source_revision: req.expectedSourceRevision,
    key: req.key,
  }, {
    decode: (raw) => decodeProvisionReceipt(raw, `POST ${path}`),
  })
}

/** Safe path component matching `Lane_webhook_config.component`. */
export function isSafeWebhookComponent(value: string): boolean {
  return value !== '' && value !== '.' && value !== '..' && /^[a-zA-Z0-9._-]+$/.test(value)
}

/** Outbound destination check matching `Lane_webhook_config.destination`. */
export function isValidWebhookDestination(raw: string): boolean {
  try {
    const url = new URL(raw)
    return url.protocol === 'https:'
      && url.hostname !== ''
      && url.username === ''
      && url.password === ''
      && url.hash === ''
  } catch {
    return false
  }
}

/** Validate a key string before sending it, mirroring `Lane_webhook_grant.decode_key`. */
export function validateWebhookKey(protocol: WebhookProtocol, rawKey: string): string | null {
  if (protocol === 'masc_v1') {
    return rawKey.length === 0 ? '서명 키를 입력해 주세요.' : null
  }
  const trimmed = rawKey.endsWith('\n') ? rawKey.slice(0, -1) : rawKey
  const parts = trimmed.split('_')
  const encoded = parts[1]
  if (parts.length !== 2 || parts[0] !== 'whsec' || encoded === undefined || encoded === '') {
    return 'standard_v1 키는 whsec_<base64> 형식이어야 합니다.'
  }
  try {
    const decoded = atob(encoded)
    if (decoded.length < STANDARD_KEY_MIN_BYTES || decoded.length > STANDARD_KEY_MAX_BYTES) {
      return `standard_v1 키는 디코딩 후 ${STANDARD_KEY_MIN_BYTES}~${STANDARD_KEY_MAX_BYTES}바이트(192~512비트)여야 합니다.`
    }
    if (btoa(decoded) !== encoded) {
      return 'standard_v1 키의 Base64 인코딩이 표준 형식이 아닙니다.'
    }
  } catch {
    return 'standard_v1 키의 Base64 부분이 올바르지 않습니다.'
  }
  return null
}

/** Generate a cryptographically random signing key matching the selected protocol. */
export function generateWebhookKey(protocol: WebhookProtocol): string {
  const bytes = new Uint8Array(WEBHOOK_KEY_BYTES)
  globalThis.crypto.getRandomValues(bytes)
  if (protocol === 'masc_v1') {
    return Array.from(bytes, (b) => b.toString(16).padStart(2, '0')).join('')
  }
  let binary = ''
  for (const byte of bytes) binary += String.fromCharCode(byte)
  return `whsec_${btoa(binary)}`
}

export interface WebhookDraft {
  readonly id: string
  readonly direction: 'inbound' | 'outbound'
  readonly port: string
  readonly destination: string
  readonly identityKind: 'installation' | 'keeper'
  readonly keeperName: string
  readonly protocol: WebhookProtocol
  readonly secretName: string
  readonly timestampToleranceSeconds: string
}

/** Validate a Webhook add/edit form draft against `Lane_webhook_config` rules. */
export function validateWebhookDraft(
  draft: WebhookDraft,
  existingBindings: readonly WebhookBindingInventory[],
  editingId: string | null,
): Result<{ readonly webhookId: string; readonly spec: WebhookSpec }, string> {
  const webhookId = draft.id.trim()
  if (!isSafeWebhookComponent(webhookId)) {
    return err('연결 ID는 영문·숫자·._- 만 사용할 수 있으며 비어 있거나 . / .. 일 수 없습니다.')
  }
  if (editingId === null && existingBindings.some((b) => b.id === webhookId)) {
    return err(`이미 "${webhookId}" 이름의 Webhook 연결이 있습니다.`)
  }
  const secretName = draft.secretName.trim()
  if (!isSafeWebhookComponent(secretName)) {
    return err('시크릿 이름은 영문·숫자·._- 만 사용할 수 있습니다.')
  }
  const port = draft.port.trim()
  if (!isSafeWebhookComponent(port)) {
    return err(draft.direction === 'inbound' ? '수신 출력 포트(output_id)를 선택해 주세요.' : '발신 동작 포트(action_id)를 선택해 주세요.')
  }
  let identity: WebhookIdentity
  if (draft.identityKind === 'installation') {
    identity = { kind: 'installation' }
  } else {
    const keeper = draft.keeperName.trim()
    if (!isSafeWebhookComponent(keeper)) {
      return err('대상 Keeper 이름을 입력해 주세요 (영문·숫자·._-).')
    }
    identity = { kind: 'keeper', keeper }
  }

  // Enforce Lane_webhook_config.keeper_owner: one installation must use one identity.
  const siblings = existingBindings.filter((b) => b.id !== editingId)
  if (siblings.length > 0) {
    const first = siblings[0]!.identity
    const mismatch = first.kind !== identity.kind
      || (first.kind === 'keeper' && identity.kind === 'keeper' && first.keeper !== identity.keeper)
    if (mismatch) {
      const ownerLabel = first.kind === 'installation' ? '설치 공용(installation)' : `Keeper @${first.keeper}`
      return err(`이 선언의 다른 연결이 이미 ${ownerLabel} 주체를 사용 중입니다. 다른 소유 주체는 새 Webhook 선언 파일을 만들어 분리하세요.`)
    }
  }

  if (draft.direction === 'inbound') {
    if (draft.protocol === 'standard_v1') {
      const rawTol = draft.timestampToleranceSeconds.trim()
      if (!/^\d+$/.test(rawTol)) {
        return err('standard_v1 수신 연결은 양의 정수 타임스탬프 허용 오차(초)가 필요합니다.')
      }
      const seconds = Number(rawTol)
      if (!Number.isSafeInteger(seconds) || seconds <= 0) {
        return err('타임스탬프 허용 오차는 1초 이상의 정수여야 합니다.')
      }
      return ok({
        webhookId,
        spec: {
          direction: 'inbound',
          outputId: port,
          identity,
          protocol: draft.protocol,
          secretName,
          timestampToleranceSeconds: seconds,
        },
      })
    }
    return ok({
      webhookId,
      spec: {
        direction: 'inbound',
        outputId: port,
        identity,
        protocol: draft.protocol,
        secretName,
      },
    })
  }

  if (siblings.some((b) => b.direction === 'outbound' && b.port === port)) {
    return err(`발신 동작 포트 "${port}" 는 이미 다른 발신 연결이 사용 중입니다.`)
  }
  const destination = draft.destination.trim()
  if (!isValidWebhookDestination(destination)) {
    return err('발신 대상 URL은 인증정보(user:pass@)나 프래그먼트(#)가 없는 HTTPS 주소여야 합니다.')
  }
  return ok({
    webhookId,
    spec: {
      direction: 'outbound',
      actionId: port,
      destination,
      identity,
      protocol: draft.protocol,
      secretName,
    },
  })
}

export function fullEndpointUrl(endpointPath: string): string {
  if (typeof window !== 'undefined' && window.location?.origin && window.location.origin !== 'null') {
    return `${window.location.origin}${endpointPath}`
  }
  return endpointPath
}

export function protocolSignatureGuide(protocol: WebhookProtocol, toleranceSeconds: number | null): string {
  if (protocol === 'standard_v1') {
    const tol = toleranceSeconds !== null ? ` · 허용 오차 ${toleranceSeconds}초` : ''
    return `Standard Webhooks (webhook-id, webhook-timestamp, webhook-signature)${tol}`
  }
  return 'MASC HMAC-SHA256 (X-MASC-Signature: sha256=<hex>)'
}

export interface FallbackWebhookPortRow {
  readonly id: string
  readonly direction: 'inbound' | 'outbound'
  readonly port: string
  readonly endpointPath: string | null
  readonly patchbayJack: string | null
}

/** Graceful read-only projection when the server only sends `webhook_ports` from `/declaration`. */
export function fallbackWebhookRows(
  installationId: string | null,
  runId: string | null,
  ports: readonly WebhookPort[],
): readonly FallbackWebhookPortRow[] {
  return ports.map((item) => {
    const endpointPath = item.direction === 'inbound' && installationId !== null
      ? `/api/v1/lane-webhooks/${encodeURIComponent(installationId)}/${encodeURIComponent(item.id)}`
      : null
    const patchbayJack = installationId !== null && runId !== null
      ? item.direction === 'inbound'
        ? `addon:${runId}/${installationId}.out.${item.port}`
        : `addon:${runId}/${installationId}.in.act:${item.port}`
      : null
    return {
      id: item.id,
      direction: item.direction,
      port: item.port,
      endpointPath,
      patchbayJack,
    }
  })
}
