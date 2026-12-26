/**
 * The Logs snapshot (`Query.dashboardLogs`): the newest rows of the live ring,
 * or, with an installation id, that installation's rows from the daily files.
 * And the frames of the live stream, which hold the same rows.
 *
 * A row the screen cannot read fails the whole read. Dropping it or giving it
 * another level or time would leave a log list that looks complete and is not.
 * Only `details` has a way out: it is free-form JSON, so anything that is not
 * an object stays in the row as text under `detailsJson`.
 */

import { graphql } from 'relay-runtime'
import type { LogsReadQuery } from '../../__generated__/LogsReadQuery.graphql'
import { fetchRelaySnapshot, type FetchRelayQueryOptions } from '../../core/relay-environment'
import type { ApiError } from '../../core/transport'
import { err, ok, type Result } from '../../lib/result'
import { isRecord } from '../../lib/type-guards'
import {
  describeWireType,
  expectRecordElements,
  expectRequiredArrayField,
  expectRequiredNumberField,
  expectRequiredStringField,
  expectWireRecord,
} from '../../lib/wire-decode'
import type { TimelineEntry, TimelineLevel } from './types'
import { decodeFailed } from '../../core/transport'

/** Rows asked of the live ring. */
export const LOGS_SNAPSHOT_LIMIT = 200

const logsReadQuery = graphql`
  query LogsReadQuery($limit: Int!, $installation: String) {
    dashboardLogs(limit: $limit, installation: $installation) {
      source
      query {
        installation
        unreadableRows
      }
      entries {
        seq
        ts
        level
        source
        module
        keeperName
        turnId
        message
        detailsJson
      }
    }
  }
`

export interface LogsSnapshotRequest {
  readonly limit: number
  /** Only this installation's rows, read from yesterday's and today's daily files. */
  readonly installation?: string
}

export interface LogsSnapshot {
  readonly entries: readonly TimelineEntry[]
  /** The live ring has no file read. A daily-file snapshot always names its missed rows. */
  readonly unreadableRows: number | null
}

type LogRow = LogsReadQuery['response']['dashboardLogs']['entries'][number]

function timelineLevel(level: LogRow['level']): TimelineLevel | null {
  switch (level) {
    case 'DEBUG':
    case 'INFO':
    case 'WARN':
    case 'ERROR':
      return level
    default: {
      const unnamed: '%future added value' = level
      void unnamed
      return null
    }
  }
}

/** The details object of a row; any other JSON stays whole. */
function detailsOf(details: unknown): TimelineEntry['details'] {
  if (details === null) return {}
  return isRecord(details) ? details : { detailsJson: JSON.stringify(details) }
}

/** The snapshot sends the details as text; text that is not JSON stays whole too. */
function detailsOfText(detailsJson: string): TimelineEntry['details'] {
  let details: unknown
  try {
    details = JSON.parse(detailsJson)
  } catch {
    return { detailsJson }
  }
  return detailsOf(details)
}

function timelineEntryOf(
  row: Omit<LogRow, 'detailsJson'>,
  details: TimelineEntry['details'],
): Result<TimelineEntry, ApiError> {
  const level = timelineLevel(row.level)
  if (level === null) {
    return err(decodeFailed(`로그 ${row.seq}번의 수준(${String(row.level)})을 알 수 없습니다.`))
  }
  const at = Date.parse(row.ts)
  if (!Number.isFinite(at)) {
    return err(decodeFailed(`로그 ${row.seq}번의 시각(${row.ts})을 읽을 수 없습니다.`))
  }
  return ok({
    id: `log:${row.seq}`,
    kind: 'LOG',
    seq: row.seq,
    tsUnix: at / 1000,
    level,
    source: row.source,
    module: row.module,
    keeper: row.keeperName === '' ? null : row.keeperName,
    turnId: row.turnId ?? null,
    message: row.message,
    details,
  })
}

const LOGS_STREAM = 'GET /api/v1/dashboard/logs/stream'

/** One frame of the live stream. `reset` puts its rows in place of those the
 *  client holds; without it they are newer than the last frame. */
export function decodeLogsFrame(raw: unknown): {
  readonly reset: boolean
  readonly entries: readonly TimelineEntry[]
} {
  const frame = expectWireRecord(raw, LOGS_STREAM)
  if (typeof frame.reset !== 'boolean') {
    throw new Error(`${LOGS_STREAM}: "reset" 필드는 필수 불리언입니다 (${describeWireType(frame.reset)} 수신).`)
  }
  const lines = expectRecordElements(
    expectRequiredArrayField(frame, 'entries', LOGS_STREAM),
    'entries',
    LOGS_STREAM,
  )
  const entries = lines.map((line, index) => {
    const where = `${LOGS_STREAM} entries[${index}]`
    const entry = timelineEntryOf({
      seq: expectRequiredNumberField(line, 'seq', where),
      ts: expectRequiredStringField(line, 'ts', where),
      // Relay's type calls a level it does not know '%future added value'; `timelineLevel` refuses it.
      level: expectRequiredStringField(line, 'level', where) as LogRow['level'],
      source: expectRequiredStringField(line, 'source', where),
      module: expectRequiredStringField(line, 'module', where),
      keeperName: expectRequiredStringField(line, 'keeper_name', where),
      turnId: line.turn_id === null ? null : expectRequiredNumberField(line, 'turn_id', where),
      message: expectRequiredStringField(line, 'message', where),
    }, detailsOf(line.details))
    if (!entry.ok) throw new Error(entry.error.message)
    return entry.value
  })
  return { reset: frame.reset, entries }
}

export async function readLogsSnapshot(
  request: LogsSnapshotRequest,
  opts: FetchRelayQueryOptions,
): Promise<Result<LogsSnapshot, ApiError>> {
  const variables = request.installation === undefined
    ? { limit: request.limit }
    : { limit: request.limit, installation: request.installation }
  const res = await fetchRelaySnapshot<LogsReadQuery>(logsReadQuery, variables, opts)
  if (!res.ok) return res
  // An answer without the rows is a broken contract, not a quiet server. The
  // check reads an `unknown` alias so the loop below keeps the generated type.
  const answered: unknown = res.value.dashboardLogs
  if (!isRecord(answered) || !Array.isArray(answered.entries) || !answered.entries.every(isRecord)) {
    return err(decodeFailed('로그 응답에서 행 목록을 확인할 수 없습니다.'))
  }
  if (!isRecord(answered.query)) return err(decodeFailed('로그 응답에서 조회 범위를 확인할 수 없습니다.'))
  const { source, query } = res.value.dashboardLogs
  let unreadableRows: number | null = null
  if (request.installation !== undefined) {
    if (source !== 'SYSTEM_LOG_DAILY_FILES' || query.installation !== request.installation) {
      return err(decodeFailed('요청한 설치의 로그 파일인지 확인할 수 없습니다.'))
    }
    const missed = query.unreadableRows
    if (typeof missed !== 'number' || !Number.isSafeInteger(missed) || missed < 0) {
      return err(decodeFailed('설치 로그에서 읽지 못한 줄 수를 확인할 수 없습니다.'))
    }
    unreadableRows = missed
  } else if (source !== 'MASC_LOG_RING' || query.installation !== null || query.unreadableRows !== null) {
    return err(decodeFailed('실시간 로그 응답의 조회 범위가 다릅니다.'))
  }
  const rows: TimelineEntry[] = []
  for (const row of res.value.dashboardLogs.entries) {
    const entry = timelineEntryOf(row, detailsOfText(row.detailsJson))
    if (!entry.ok) return entry
    if (request.installation !== undefined && entry.value.details.installation_id !== request.installation) {
      return err(decodeFailed('요청한 설치의 로그인지 확인할 수 없습니다.'))
    }
    rows.push(entry.value)
  }
  return ok({ entries: rows, unreadableRows })
}
