/**
 * The secret values of a move between servers, sealed by the server under a
 * passphrase. This client never sees a value.
 */

import { apiMutate, apiReadOnce } from '../core/transport'
import { isRecord } from '../components/common/normalize'
import { decodeList, decodeOutcome, decodeText, type Outcome } from './settings-transfer'

export const SECRET_GROUPS = ['keeper_values', 'provider_keys', 'connector_tokens'] as const
export type SecretGroup = (typeof SECRET_GROUPS)[number]

export interface SecretLeftOut {
  readonly name: string
  readonly reason: string
}

export interface SealedSecrets {
  /** What is written to disk, as the server made it. */
  readonly file: unknown
  readonly names: readonly string[]
  readonly leftOut: readonly SecretLeftOut[]
}

export type SecretStanding =
  | { readonly kind: 'add' }
  | { readonly kind: 'same' }
  | { readonly kind: 'refused'; readonly reason: string }

export interface SecretRow {
  readonly group: SecretGroup
  readonly name: string
  readonly standing: SecretStanding
  /** The server reads it when it starts. */
  readonly restartRequired: boolean
}

export interface AppliedSecret {
  readonly name: string
  readonly outcome: Outcome
}

function decodeSealed(raw: unknown): SealedSecrets {
  if (!isRecord(raw) || !isRecord(raw.file)) throw new Error('Expected a sealed file')
  return {
    file: raw.file,
    names: decodeList(raw.names, 'the names', (name) => decodeText(name, 'a name')),
    leftOut: decodeList(raw.left_out, 'what stays', (row) => {
      if (!isRecord(row)) throw new Error('Expected what stays')
      return { name: decodeText(row.name, 'a name'), reason: decodeText(row.reason, 'a reason') }
    }),
  }
}

function decodeStanding(raw: unknown): SecretStanding {
  if (!isRecord(raw)) throw new Error('Expected what an import would do')
  switch (raw.kind) {
    case 'add':
    case 'same':
      return { kind: raw.kind }
    case 'refused':
      return { kind: raw.kind, reason: decodeText(raw.reason, 'why it is refused') }
    default:
      throw new Error('Expected a known answer for a secret')
  }
}

function decodeRow(raw: unknown): SecretRow {
  if (!isRecord(raw)) throw new Error('Expected a secret')
  const group = SECRET_GROUPS.find((known) => known === raw.group)
  if (group === undefined) throw new Error('Expected a group this dashboard knows')
  return {
    group,
    name: decodeText(raw.name, 'a name'),
    standing: decodeStanding(raw.standing),
    restartRequired: raw.restart_required === true,
  }
}

function decodeRows(raw: unknown): readonly SecretRow[] {
  if (!isRecord(raw)) throw new Error('Expected the preview')
  return decodeList(raw.rows, 'the rows of the preview', decodeRow)
}

function decodeApplied(raw: unknown): readonly AppliedSecret[] {
  if (!isRecord(raw)) throw new Error('Expected the outcomes')
  return decodeList(raw.rows, 'the outcomes', (row) => {
    if (!isRecord(row)) throw new Error('Expected an outcome')
    return { name: decodeText(row.name, 'a name'), outcome: decodeOutcome(row.outcome) }
  })
}

export function sealSecrets(groups: readonly SecretGroup[], passphrase: string, signal?: AbortSignal) {
  return apiReadOnce<SealedSecrets>(
    { method: 'POST', path: '/api/v1/settings/transfer/secrets/export', body: { groups, passphrase }, cache: 'no-store' },
    { decode: decodeSealed, signal },
  )
}

export function previewSecrets(file: unknown, passphrase: string, signal?: AbortSignal) {
  return apiReadOnce<readonly SecretRow[]>(
    { method: 'POST', path: '/api/v1/settings/transfer/secrets/preview', body: { file, passphrase }, cache: 'no-store' },
    { decode: decodeRows, signal },
  )
}

export function applySecrets(file: unknown, passphrase: string, selected: readonly string[], signal?: AbortSignal) {
  return apiMutate<readonly AppliedSecret[]>(
    'POST',
    '/api/v1/settings/transfer/secrets/apply',
    { file, passphrase, selected },
    { decode: decodeApplied, signal },
  )
}
