import { graphql } from 'relay-runtime'
import type { LaneAddonDeclarationRelayQuery } from '../../__generated__/LaneAddonDeclarationRelayQuery.graphql'
import { fetchRelaySnapshot } from '../../core/relay-environment'
import { apiMutate, apiReadOnce, decodeFailed, isMoot, type ApiError } from '../../core/transport'
import { err, ok, type Result } from '../../lib/result'
import { expectWireRecord } from '../../lib/wire-decode'
import {
  DECLARATION_PATH, declarationRequest, decodeDeclarationDocument, decodeDeclarationReceipt,
  type DeclarationDocument, type DeclarationReceipt, type DeclarationWrite, type WebhookPort,
} from './addon-declaration'
import { failureOutcome } from './write-outcome'

const laneAddonDeclarationRelayQuery = graphql`
  query LaneAddonDeclarationRelayQuery($sourcePath: String!) {
    laneAddonDeclaration(sourcePath: $sourcePath) {
      __typename
      ... on LaneAddonDeclarationDocument {
        fileName
        sourcePath
        sourceText
        sourceRevision
        installationId
        enabled
        runId
        bindingJson
        webhookPorts {
          portId
          direction
          port
        }
        valid
        messages
      }
      ... on LaneAddonDeclarationError {
        code
        message
      }
    }
  }
`

function mapDeclarationError(code: string, message: string): ApiError {
  switch (code) {
    case 'INVALID_REQUEST':
      return { kind: 'validation', status: 400, code: 'invalid_request', message, retryable: false }
    case 'NOT_FOUND':
      return { kind: 'not_found', status: 404, code: 'not_found', message, retryable: false }
    case 'REVISION_CONFLICT':
      return { kind: 'conflict_cas', status: 409, code: 'revision_conflict', message, retryable: false }
    case 'INVALID_DECLARATION':
      return { kind: 'validation', status: 400, code: 'invalid_declaration', message, retryable: false }
    case 'IO_ERROR':
      return { kind: 'server', status: 500, code: 'io_error', message, retryable: true }
    default:
      return decodeFailed(`laneAddonDeclaration: 알 수 없는 오류 코드: ${code}`)
  }
}

function mapWebhookDirection(direction: string, path: string): WebhookPort['direction'] {
  switch (direction) {
    case 'INBOUND':
      return 'inbound'
    case 'OUTBOUND':
      return 'outbound'
    default:
      throw new Error(`${path}: 알 수 없는 Webhook 방향입니다.`)
  }
}

type RelayDeclarationDoc = Extract<
  LaneAddonDeclarationRelayQuery['response']['laneAddonDeclaration'],
  { readonly __typename: 'LaneAddonDeclarationDocument' }
>

function decodeRelayDeclarationDocument(doc: RelayDeclarationDoc, expectedPath: string): DeclarationDocument {
  const { fileName, sourcePath, sourceRevision, sourceText, valid } = doc
  if (
    !fileName.endsWith('.toml')
    || fileName.includes('\\')
    || sourcePath.includes('\0')
    || fileName !== sourcePath.slice(sourcePath.lastIndexOf('/') + 1)
    || sourcePath !== expectedPath
  ) {
    throw new Error('선택한 선언 파일과 응답의 파일 경로가 다릅니다.')
  }
  if (!sourceRevision.trim()) {
    throw new Error('선언 파일의 버전을 확인할 수 없습니다.')
  }
  const messages = [...doc.messages]
  if (valid !== (messages.length === 0)) {
    throw new Error('선언 검증 결과와 오류 목록이 서로 다릅니다.')
  }
  let binding: Readonly<Record<string, unknown>> | null = null
  if (doc.bindingJson !== null && doc.bindingJson !== undefined) {
    let parsed: unknown
    try {
      parsed = JSON.parse(doc.bindingJson) as unknown
    } catch {
      throw new Error('laneAddonDeclaration: bindingJson을 해석할 수 없습니다.')
    }
    binding = expectWireRecord(parsed, 'laneAddonDeclaration.binding')
  }
  const webhookPorts: readonly WebhookPort[] | null =
    doc.webhookPorts === null || doc.webhookPorts === undefined
      ? null
      : doc.webhookPorts.map((port, index) => ({
          id: port.portId,
          direction: mapWebhookDirection(port.direction, `laneAddonDeclaration webhookPorts[${index}]`),
          port: port.port,
        }))
  return {
    fileName,
    sourcePath,
    sourceText,
    sourceRevision,
    installationId: doc.installationId ?? null,
    messages,
    enabled: doc.enabled ?? null,
    runId: doc.runId ?? null,
    binding,
    webhookPorts,
  }
}

/** Each editor and confirmation reads its own revision, including after a mutation. */
export async function readDeclaration(
  sourcePath: string,
  signal?: AbortSignal,
): Promise<Result<DeclarationDocument, ApiError>> {
  const res = await fetchRelaySnapshot<LaneAddonDeclarationRelayQuery>(
    laneAddonDeclarationRelayQuery,
    { sourcePath },
    { signal, noStore: true },
  )
  if (!res.ok) return res
  const root = res.value.laneAddonDeclaration
  if (root.__typename === 'LaneAddonDeclarationError') {
    return err(mapDeclarationError(root.code, root.message))
  }
  if (root.__typename !== 'LaneAddonDeclarationDocument') {
    return err(decodeFailed('선언 파일 응답 형식을 확인할 수 없습니다.'))
  }
  try {
    return ok(decodeRelayDeclarationDocument(root, sourcePath))
  } catch (error) {
    return err(decodeFailed(error instanceof Error ? error.message : '선언 파일 응답을 해석할 수 없습니다.'))
  }
}

/**
 * A create can lose its reply before the wizard learns an absolute path.
 * Deferred on REST: `Query.laneAddonDeclaration` takes `sourcePath` only, not `fileName`.
 */
export function readCreatedDeclaration(fileName: string) {
  return apiReadOnce({
    method: 'GET', cache: 'no-store',
    path: `${DECLARATION_PATH}?file_name=${encodeURIComponent(fileName)}`,
  }, {
    decode: raw => {
      const document = decodeDeclarationDocument(raw, `GET ${DECLARATION_PATH}`)
      if (document.fileName !== fileName) throw new Error('요청한 선언과 다른 파일입니다.')
      return document
    },
  })
}

export type DeclarationOutcome = DeclarationReceipt
  | { readonly kind: 'stale' }
  | { readonly kind: 'refused'; readonly error: ApiError }
  | { readonly kind: 'unknown'; readonly message: string }

export async function writeDeclaration(change: DeclarationWrite): Promise<DeclarationOutcome> {
  const result = await apiMutate('POST', DECLARATION_PATH, declarationRequest(change), {
    decode: raw => decodeDeclarationReceipt(raw, change),
  })
  if (result.ok) return result.value
  if (isMoot(result.error)) return { kind: 'stale' }
  if (failureOutcome(result.error.kind) === 'refused') return { kind: 'refused', error: result.error }
  return { kind: 'unknown', message: `선언 변경 결과를 확인하지 못했습니다. ${result.error.message} 모듈 목록에서 현재 파일을 확인하세요.` }
}
