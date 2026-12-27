import { isEpochCurrent } from '../../core/auth'
import { decodeFailed, type ApiError } from '../../core/transport'
import { err, ok, type Result } from '../../lib/result'
import { isRecord } from '../../lib/type-guards'
import { askOperator } from './addon-operator'
import type { StudyAddress } from './types'

export interface StudyPages {
  readonly revision: string
  readonly limit: number
}

export function studyPages(instance: Record<string, unknown>, rows: readonly unknown[], address: StudyAddress): StudyPages | null {
  const lane = `${address.instance_id}/${address.measures_lane}`
  const row = rows.find(value => isRecord(value) && value.lane_id === lane)
  if (!isRecord(row) || !isRecord(row.fields) || !Object.hasOwn(row.fields, 'study_pages')) return null
  const marker = row.fields.study_pages
  const pkg = instance.package
  const resources = isRecord(pkg) ? pkg.resources : null
  const limit = isRecord(resources) ? resources.max_reply_bytes : null
  if (!isRecord(marker) || Object.keys(marker).length !== 1 || typeof marker.revision !== 'string'
    || marker.revision.trim() === '' || typeof limit !== 'number' || !Number.isSafeInteger(limit) || limit <= 0) {
    throw new Error('학습 기록의 버전과 응답 크기를 확인할 수 없습니다.')
  }
  return { revision: marker.revision, limit }
}

const invalid = () => err(decodeFailed('학습 기록이 온전히 도착하지 않았습니다. 다시 읽어 주세요.'))

/** Each page belongs to a single worker, revision and question. Never reserve
 *  storage based on a worker's reported total. A UTF-8 character can cross
 *  the boundary, so decode the joined stream before parsing the row array. */
export async function readStudyPages(
  address: StudyAddress, pages: StudyPages, askId: string | null, epoch: number, signal: AbortSignal,
): Promise<Result<readonly Record<string, unknown>[], ApiError>> {
  const instance = address.instance_id
  const original = { instance_id: instance, expected_incarnation: instance }
  const decoder = new TextDecoder('utf-8', { fatal: true })
  const chunks: string[] = []
  let offset = 0
  let total: number | null = null
  do {
    const response = await askOperator(epoch, original, {
      mode: 'invoke',
      arguments: { kind: 'study_page', revision: pages.revision, offset, ...(askId === null ? {} : { ask_id: askId }) },
    }, signal)
    if (!response) return err({
      kind: signal.aborted ? 'aborted' : isEpochCurrent(epoch) ? 'forbidden' : 'epoch_stale',
      status: null, code: null, message: '이 계정과 작업 공간에서 학습 기록을 열 수 없습니다.', retryable: false,
    })
    if (!response.ok) return response
    const page = response.value
    if (!isRecord(page)) return invalid()
    if (page.kind === 'study_changed') {
      return err(decodeFailed('학습 기록이 바뀌었습니다. 새 기록을 다시 읽어 주세요.', 'study_changed'))
    }
    if (page.kind === 'study_unavailable') {
      return err(decodeFailed('워커가 이 기록을 제공할 수 없습니다. 설치 상태를 확인하고 다시 읽어 주세요.', 'study_unavailable'))
    }
    if (page.kind !== 'study_page' || page.revision !== pages.revision || page.offset !== offset
      || (askId === null ? Object.hasOwn(page, 'ask_id') : page.ask_id !== askId)
      || typeof page.bytes !== 'number' || !Number.isSafeInteger(page.bytes) || page.bytes <= offset
      || (total !== null && page.bytes !== total) || typeof page.data_base64 !== 'string'
      || !page.data_base64 || page.data_base64.length > pages.limit) return invalid()
    total = page.bytes
    try {
      const chunk = atob(page.data_base64)
      if (!chunk.length || chunk.length > total - offset || btoa(chunk) !== page.data_base64) return invalid()
      const bytes = new Uint8Array(chunk.length)
      for (let i = 0; i < chunk.length; i++) bytes[i] = chunk.charCodeAt(i)
      offset += bytes.length
      chunks.push(decoder.decode(bytes, { stream: offset < total }))
    } catch {
      return invalid()
    }
  } while (offset < total)

  let raw: unknown
  try {
    raw = JSON.parse(chunks.join(''))
  } catch {
    return invalid()
  }
  if (!Array.isArray(raw)) return invalid()
  const round = new Set([address.sessions_lane, address.questions_lane, address.review_lane, address.measures_lane])
  const rows: Record<string, unknown>[] = []
  let totals = 0
  const candidates: readonly unknown[] = raw
  for (const row of candidates) {
    if (!isRecord(row) || typeof row.lane_id !== 'string' || !isRecord(row.fields)) return invalid()
    if (askId !== null && (!round.has(row.lane_id)
      || (row.lane_id === address.questions_lane && row.fields.ask_id !== askId))) return invalid()
    if (row.lane_id === address.measures_lane) {
      totals++
      if (Object.hasOwn(row.fields, 'study_pages')) return invalid()
    }
    rows.push({ ...row, lane_id: `${instance}/${row.lane_id}` })
  }
  return totals === 1 ? ok(rows) : invalid()
}
