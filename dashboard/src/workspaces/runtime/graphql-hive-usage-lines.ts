/**
 * What the GraphQL Hive card says about layer 3, the usage report
 * (graphql-hive-usage-read.ts). The reviewer reads here which records Hive may
 * not have yet: from when the counts run, the counts, the oldest record not
 * sent, the last success and the last failure (RFC
 * the-registry-knows-who-reads-each-field §3.4 "상태").
 */

import type {
  GraphqlHiveUsage,
  GraphqlHiveUsageFailure,
  GraphqlHiveUsageFailureReason,
  GraphqlHiveUsageMode,
  GraphqlHiveUsageOffReason,
} from './graphql-hive-usage-read'
import { formatUnixTime } from './types'

export interface HiveFact {
  readonly label: string
  readonly value: string
}

export const GRAPHQL_HIVE_USAGE_OFF_REASON_LABEL: Record<GraphqlHiveUsageOffReason, string> = {
  settings: '설정에서 꺼짐',
  not_started: '아직 시작 전',
}

export const GRAPHQL_HIVE_USAGE_MODE_LABEL: Record<GraphqlHiveUsageMode, string> = {
  sending: '보내는 중',
  retrying: '다음 주기에 다시 보냄',
  rate_limited: '월 한도를 넘어 한 주기 쉼',
  waiting_for_token: 'hive_usage 기록을 기다리는 중',
  stopped_until_new_record: '멈춤 · hive_usage 기록을 바꾸면 다시 보냄',
  stopped_until_restart: '멈춤 · 재시작해야 다시 보냄',
}

export const GRAPHQL_HIVE_USAGE_FAILURE_REASON_LABEL: Record<GraphqlHiveUsageFailureReason, string> = {
  no_response: '응답 없음',
  server_error: 'Hive 서버 오류',
  rate_limited: '월 한도 넘음',
  refused_status: '요청 거절',
  answer_too_large: '응답이 너무 큼',
  not_sent: '요청을 보내지 못함',
  unreadable_answer: '읽을 수 없는 200 응답',
  count_mismatch: '200 응답의 수가 묶음과 다름',
}

function stopped(mode: GraphqlHiveUsageMode): boolean {
  switch (mode) {
    case 'stopped_until_new_record':
    case 'stopped_until_restart':
      return true
    case 'sending':
    case 'retrying':
    case 'rate_limited':
    case 'waiting_for_token':
      return false
  }
}

export interface GraphqlHiveFailureLines {
  readonly headline: string
  readonly facts: readonly HiveFact[]
  readonly detail: string
}

export interface GraphqlHiveUsageLines {
  readonly headline: string
  readonly failed: boolean
  readonly facts: readonly HiveFact[]
  readonly detail: string | null
  readonly lastFailure: GraphqlHiveFailureLines | null
}

function failureLines(failure: GraphqlHiveUsageFailure): GraphqlHiveFailureLines {
  return {
    headline: `마지막 실패 · ${GRAPHQL_HIVE_USAGE_FAILURE_REASON_LABEL[failure.reason]}`,
    facts: [
      ...(failure.httpStatus === null ? [] : [{ label: 'HTTP', value: String(failure.httpStatus) }]),
      { label: '시각', value: formatUnixTime(failure.at) },
    ],
    detail: failure.detail,
  }
}

export function graphqlHiveUsageLines(usage: GraphqlHiveUsage): GraphqlHiveUsageLines {
  switch (usage.kind) {
    case 'off':
      return {
        headline: `꺼짐 · ${GRAPHQL_HIVE_USAGE_OFF_REASON_LABEL[usage.reason]}`,
        failed: false,
        facts: [],
        detail: null,
        lastFailure: null,
      }
    case 'token_unread':
      return {
        headline: '꺼짐 · 시작할 때 hive_usage 기록을 읽지 못함',
        failed: true,
        facts: [],
        detail: usage.detail,
        lastFailure: null,
      }
    case 'running':
      return {
        headline: GRAPHQL_HIVE_USAGE_MODE_LABEL[usage.mode],
        failed: stopped(usage.mode),
        facts: [
          { label: '모으기 시작', value: formatUnixTime(usage.startedAt) },
          { label: '보냄', value: String(usage.sent) },
          { label: '버퍼 참', value: String(usage.bufferFull) },
          { label: 'Hive 거절', value: String(usage.hiveRejected) },
          { label: '결과 모름', value: String(usage.resultUnknown) },
          { label: '들고 있음', value: String(usage.buffered) },
          { label: '가장 오래된 미전송', value: formatUnixTime(usage.oldestUnsentAt) },
          { label: '마지막 성공', value: formatUnixTime(usage.lastSuccessAt) },
        ],
        detail: usage.waitingReason,
        lastFailure: usage.lastFailure === null ? null : failureLines(usage.lastFailure),
      }
    case 'ended':
      return {
        headline: '멈춤 · 오류로 끝남 · 재시작해야 다시 보냄',
        failed: true,
        facts: [{ label: '시각', value: formatUnixTime(usage.at) }],
        detail: usage.detail,
        lastFailure: null,
      }
  }
}
