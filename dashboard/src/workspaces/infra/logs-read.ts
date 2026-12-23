/**
 * The Logs snapshot (`Query.dashboardLogs`): the newest rows of the live ring,
 * or, with an installation id, that installation's rows from the daily files.
 *
 * A row the screen cannot read fails the whole read. Dropping it or giving it
 * another level or time would leave a log list that looks complete and is not.
 * Only `details` has a way out: it is free-form JSON, so text that is not an
 * object stays in the row under `detailsJson` as the server sent it.
 */

import { graphql } from 'relay-runtime'
import type { LogsReadQuery } from '../../__generated__/LogsReadQuery.graphql'
import { fetchRelaySnapshot, type FetchRelayQueryOptions } from '../../core/relay-environment'
import type { ApiError } from '../../core/transport'
import { err, ok, type Result } from '../../lib/result'
import { isRecord } from '../../lib/type-guards'
import type { TimelineEntry, TimelineLevel } from './types'

/** Rows asked of the live ring. */
export const LOGS_SNAPSHOT_LIMIT = 200

const logsReadQuery = graphql`
  query LogsReadQuery($limit: Int!, $installation: String) {
    dashboardLogs(limit: $limit, installation: $installation) {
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

type LogRow = LogsReadQuery['response']['dashboardLogs']['entries'][number]

function decodeFailure(message: string): ApiError {
  return { kind: 'decode', status: 200, code: 'decode_failed', message, retryable: false }
}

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

/** The details object of a row; any other JSON, or text that is not JSON, stays whole. */
function detailsOf(detailsJson: string): Readonly<Record<string, unknown>> {
  let parsed: unknown
  try {
    parsed = JSON.parse(detailsJson)
  } catch {
    return { detailsJson }
  }
  if (parsed === null) return {}
  return isRecord(parsed) ? parsed : { detailsJson }
}

function timelineEntryOf(row: LogRow): Result<TimelineEntry, ApiError> {
  const level = timelineLevel(row.level)
  if (level === null) {
    return err(decodeFailure(`로그 ${row.seq}번의 수준(${String(row.level)})을 알 수 없습니다.`))
  }
  const at = Date.parse(row.ts)
  if (!Number.isFinite(at)) {
    return err(decodeFailure(`로그 ${row.seq}번의 시각(${row.ts})을 읽을 수 없습니다.`))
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
    details: detailsOf(row.detailsJson),
  })
}

export async function readLogsSnapshot(
  request: LogsSnapshotRequest,
  opts: FetchRelayQueryOptions,
): Promise<Result<readonly TimelineEntry[], ApiError>> {
  const variables = request.installation === undefined
    ? { limit: request.limit }
    : { limit: request.limit, installation: request.installation }
  const res = await fetchRelaySnapshot<LogsReadQuery>(logsReadQuery, variables, opts)
  if (!res.ok) return res
  // An answer without the rows is a broken contract, not a quiet server. The
  // check reads an `unknown` alias so the loop below keeps the generated type.
  const answered: unknown = res.value.dashboardLogs
  if (!isRecord(answered) || !Array.isArray(answered.entries) || !answered.entries.every(isRecord)) {
    return err(decodeFailure('로그 응답에서 행 목록을 확인할 수 없습니다.'))
  }
  const rows: TimelineEntry[] = []
  for (const row of res.value.dashboardLogs.entries) {
    const entry = timelineEntryOf(row)
    if (!entry.ok) return entry
    rows.push(entry.value)
  }
  return ok(rows)
}
