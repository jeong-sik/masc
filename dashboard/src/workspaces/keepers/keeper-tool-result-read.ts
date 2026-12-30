/** The full result of one tool call. */

import { DEFAULT_GET_TIMEOUT_MS } from '../../config/constants'
import type { Result } from '../../lib/result'
import { currentSessionEpoch } from '../../core/auth'
import { type ApiError, apiGet } from '../../core/transport'
import { decodeToolPresentation } from './tool-result-presentation'
import type { KeeperToolResultResponse } from './types'
import { isRecord } from '../../lib/type-guards'
import { asFiniteNumber, asNonEmptyString } from '../../lib/json-coerce'

export interface FetchKeeperToolResultOptions {
  readonly cache?: 'no-store'
  readonly offset?: number
  readonly sourceId?: string
  /** `artifact` asks the operator route for the artifact a recorded stored
   *  reference names. The request still names only the execution. */
  readonly original?: 'artifact'
}

const KEEPER_TOOL_RESULT_ROUTE = '/tool-result'

const KEEPER_TOOL_RESULT_ARTIFACT_ROUTE = '/api/v1/keeper-tool-result-artifacts/'

export function fetchKeeperToolResultApi(
  keeper: string,
  executionId: string,
  maxBytes = 16_384,
  signal?: AbortSignal,
  opts?: FetchKeeperToolResultOptions,
): Promise<Result<KeeperToolResultResponse, ApiError>> {
  const epoch = currentSessionEpoch()
  const params = new URLSearchParams({
    execution_id: executionId,
    max_bytes: String(maxBytes),
  })
  const requestedOffset = opts?.offset !== undefined && Number.isFinite(opts.offset) && opts.offset >= 0
    ? Math.trunc(opts.offset) : undefined
  if (requestedOffset !== undefined) params.set('offset', String(requestedOffset))
  if (opts?.sourceId && opts.sourceId.trim().length > 0) {
    params.set('source_id', opts.sourceId.trim())
  }
  const route = opts?.original === 'artifact'
    ? `${KEEPER_TOOL_RESULT_ARTIFACT_ROUTE}${encodeURIComponent(keeper)}`
    : `/api/v1/keepers/${encodeURIComponent(keeper)}${KEEPER_TOOL_RESULT_ROUTE}`
  return apiGet<KeeperToolResultResponse>(
    `${route}?${params.toString()}`,
    {
      signal,
      cache: opts?.cache,
      timeoutMs: DEFAULT_GET_TIMEOUT_MS,
      decode: (raw) => {
        const body = isRecord(raw) && isRecord(raw.data) ? raw.data : raw
        if (!isRecord(body)) throw new Error('Invalid tool-result payload')
        const state = asNonEmptyString(body.state)
        if (body.keeper !== keeper || body.execution_id !== executionId) {
          throw new Error('다른 Keeper 또는 실행의 결과가 반환되었습니다.')
        }
        if (state === 'pending') {
          return { state: 'pending', executionId }
        }
        if (state === 'unavailable') {
          const reason = body.reason
          if (reason !== 'turn_untraced' && reason !== 'original_not_retained') {
            throw new Error(`Unknown unavailable reason: ${String(reason)}`)
          }
          return { state: 'unavailable', executionId, reason }
        }
        if (state === 'page' && isRecord(body.page)) {
          if (body.page.ok === false) throw new Error('Original result page is not successful')
          const rawContent = typeof body.page.content === 'string' ? body.page.content : ''
          const encoding = asNonEmptyString(body.page.encoding) ?? 'utf-8'
          const recordedBytes = asFiniteNumber(body.recorded_bytes) ?? rawContent.length
          const offset = body.page.offset
          if (offset !== (requestedOffset ?? 0)) throw new Error('요청한 결과 페이지의 위치가 다릅니다.')
          if (params.has('source_id') && body.source_id !== opts?.sourceId) {
            throw new Error('요청한 원본 결과가 변경되었습니다.')
          }
          const totalBytes = asFiniteNumber(body.page.total_bytes) ?? recordedBytes
          const nextOffset = asFiniteNumber(body.page.next_offset) ?? (offset + rawContent.length)
          const sourceId = asNonEmptyString(body.source_id) ?? undefined
          const bodySha256 = asNonEmptyString(body.body_sha256) ?? asNonEmptyString(body.page.sha256) ?? undefined
          const content =
            encoding === 'base64'
              ? `[binary/base64 · ${recordedBytes.toLocaleString('en-US')}B]`
              : rawContent
          return {
            state: 'page',
            executionId,
            sourceId,
            bodySha256,
            presentationPage: decodeToolPresentation(body, keeper, executionId, epoch, opts?.offset ?? 0),
            offset,
            nextOffset,
            encoding,
            content,
            isError: body.is_error === true,
            recordedBytes,
            totalBytes,
            eof: body.page.eof !== false,
          }
        }
        throw new Error(`Unknown tool-result state: ${String(state)}`)
      },
    },
  )
}
