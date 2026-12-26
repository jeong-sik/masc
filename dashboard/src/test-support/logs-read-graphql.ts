/**
 * Test fixture builders for `LogsReadQuery` (`Query.dashboardLogs`).
 *
 * `logsReadFromLegacy` takes the rows the REST route used to send (`keeper_name`,
 * `details`) and builds the GraphQL answer, so a test keeps the row it always wrote.
 */
import { graphqlVariables, parseGraphqlRequest } from './graphql-request'

export const LOGS_READ_GQL_OP = 'LogsReadQuery'

export function isLogsReadGqlUrl(url: string): boolean {
  return parseGraphqlRequest(url)?.op === LOGS_READ_GQL_OP
}

/** The variables a read sent, or `null` when the URL carries none. */
export function logsReadVariables(url: string): Record<string, unknown> | null {
  return graphqlVariables(url)
}

export interface LogRowFixture {
  readonly seq?: number
  readonly ts?: string
  readonly level?: string
  readonly source?: string
  readonly module?: string
  readonly keeperName?: string
  readonly turnId?: number
  readonly message?: string
  /** The text of the details JSON exactly as the server sends it. */
  readonly detailsJson?: string
}

export function logsReadData(
  rows: readonly LogRowFixture[],
  daily?: { readonly installation: string; readonly unreadableRows: number },
) {
  return {
    dashboardLogs: {
      source: daily ? 'SYSTEM_LOG_DAILY_FILES' : 'MASC_LOG_RING',
      query: daily ?? { installation: null, unreadableRows: null },
      entries: rows.map((row, index) => ({
        seq: row.seq ?? index + 1,
        ts: row.ts ?? '2026-11-25T00:00:00Z',
        level: row.level ?? 'INFO',
        source: row.source ?? 'structured',
        module: row.module ?? '',
        keeperName: row.keeperName ?? 'system',
        turnId: row.turnId ?? null,
        message: row.message ?? '',
        detailsJson: row.detailsJson ?? '{}',
      })),
    },
  }
}

/** The answer envelope for rows written in the REST route's shape. */
export function logsReadFromLegacy(legacy: { readonly entries: readonly Record<string, unknown>[] }): { data: ReturnType<typeof logsReadData> } {
  const text = (value: unknown): string | undefined => (typeof value === 'string' ? value : undefined)
  return {
    data: logsReadData(
      legacy.entries.map((row) => ({
        seq: typeof row.seq === 'number' ? row.seq : undefined,
        ts: text(row.ts),
        level: text(row.level)?.toUpperCase(),
        source: text(row.source),
        module: text(row.module),
        keeperName: text(row.keeper_name),
        turnId: typeof row.turn_id === 'number' ? row.turn_id : undefined,
        message: text(row.message),
        detailsJson: row.details === undefined ? undefined : JSON.stringify(row.details),
      })),
    ),
  }
}
