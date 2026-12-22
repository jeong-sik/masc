/**
 * Quotas · 한도: the GraphQL Hive card under the operator accounts. Hive is one
 * more outgoing connection the operator checks there: whether the server reads
 * its settings, whether this start sent its schema and the Dashboard's documents, and how the usage
 * report stands (graphql-hive-status-read.ts, graphql-hive-usage-lines.ts). It only
 * shows; nothing here changes the publish or the report.
 */

import { html } from '../../lib/html'
import type { Observed } from '../../core/resource-cache'
import type { GraphqlHiveDeployment } from './graphql-hive-deployment-read'
import type {
  GraphqlHiveOffReason,
  GraphqlHivePublish,
  GraphqlHiveRetryReason,
  GraphqlHiveStopReason,
} from './graphql-hive-publish-read'
import type { GraphqlHiveSettingsState, GraphqlHiveStatus } from './graphql-hive-status-read'
import { graphqlHiveUsageLines, type HiveFact } from './graphql-hive-usage-lines'
import { formatUnixTime } from './types'

const TITLE = 'GraphQL Hive'

export const GRAPHQL_HIVE_SETTINGS_LABEL: Record<GraphqlHiveSettingsState, string> = {
  not_read: '아직 안 읽음',
  absent: '설정 없음',
  refused: '설정 거절됨',
  configured: '설정됨',
}

export const GRAPHQL_HIVE_OFF_REASON_LABEL: Record<GraphqlHiveOffReason, string> = {
  settings: '설정에서 꺼짐',
  no_stamped_commit: '빌드에 커밋이 찍혀 있지 않아 꺼짐',
  not_started: '아직 시작 전',
}

export const GRAPHQL_HIVE_RETRY_REASON_LABEL: Record<GraphqlHiveRetryReason, string> = {
  no_response: '응답 없음',
  server_error: 'Hive 서버 오류',
  rate_limited: '요청이 너무 많음',
  publish_busy: 'Hive 가 다른 등록을 처리하는 중',
}

export const GRAPHQL_HIVE_STOP_REASON_LABEL: Record<GraphqlHiveStopReason, string> = {
  refused_status: '요청 거절',
  errors_in_body: '응답에 오류가 있음',
  rejected: 'Hive 가 등록을 거절함',
  unknown_typename: '모르는 응답 종류',
  unreadable_body: '읽을 수 없는 응답',
  answer_too_large: '응답이 너무 큼',
  not_sent: '요청을 보내지 못함',
}

/** What the card says about the publish or the upload: one headline, its facts, and the
 *  server's text, which the server already cut to length. */
export interface GraphqlHiveStepLines {
  readonly headline: string
  readonly failed: boolean
  readonly facts: readonly HiveFact[]
  readonly detail: string | null
}

function httpFact(status: number | null): readonly HiveFact[] {
  return status === null ? [] : [{ label: 'HTTP', value: String(status) }]
}

export function graphqlHivePublishLines(publish: GraphqlHivePublish): GraphqlHiveStepLines {
  switch (publish.kind) {
    case 'off':
      return { headline: `꺼짐 · ${GRAPHQL_HIVE_OFF_REASON_LABEL[publish.reason]}`, failed: false, facts: [], detail: null }
    case 'waiting':
      return {
        headline: '토큰을 기다리는 중',
        failed: false,
        facts: [{ label: '시각', value: formatUnixTime(publish.at) }],
        detail: publish.detail,
      }
    case 'skipped':
      return {
        headline: '이미 등록한 스키마라 건너뜀',
        failed: false,
        facts: [{ label: 'SDL sha256', value: publish.sdlSha256 }],
        detail: null,
      }
    case 'published':
      return {
        headline: publish.valid ? '등록됨' : '등록됨 · Hive 가 유효하지 않다고 봤습니다',
        failed: !publish.valid,
        facts: [
          { label: '시각', value: formatUnixTime(publish.at) },
          ...(publish.initial ? [{ label: '버전', value: '첫 버전' }] : []),
          ...(publish.link !== null ? [{ label: '링크', value: publish.link }] : []),
        ],
        detail: publish.pairWriteError !== null
          ? `등록 기록을 저장하지 못해 다음 시작 때 다시 등록합니다: ${publish.pairWriteError}`
          : null,
      }
    case 'retrying':
      return {
        headline: `다시 시도 대기 · ${GRAPHQL_HIVE_RETRY_REASON_LABEL[publish.reason]}`,
        failed: false,
        facts: [
          ...httpFact(publish.httpStatus),
          { label: '시각', value: formatUnixTime(publish.at) },
          { label: '다음 시도', value: `${Math.round(publish.nextInSeconds)}초 뒤` },
        ],
        detail: publish.detail,
      }
    case 'stopped':
      return {
        headline: `멈춤 · ${GRAPHQL_HIVE_STOP_REASON_LABEL[publish.reason]}`,
        failed: true,
        facts: [...httpFact(publish.httpStatus), { label: '시각', value: formatUnixTime(publish.at) }],
        detail: publish.detail,
      }
    case 'ended':
      return {
        headline: '멈춤 · 오류로 끝남 · 재시작해야 다시 등록',
        failed: true,
        facts: [{ label: '시각', value: formatUnixTime(publish.at) }],
        detail: publish.detail,
      }
  }
}

export function graphqlHiveDeploymentLines(
  deployment: GraphqlHiveDeployment | null,
  publish: GraphqlHivePublish['kind'],
): GraphqlHiveStepLines {
  if (deployment === null) {
    if (publish === 'off') {
      return { headline: '꺼짐', failed: false, facts: [], detail: null }
    }
    if (publish === 'ended') {
      return { headline: '멈춤 · 서버를 재시작해야 올릴 수 있음', failed: true, facts: [], detail: null }
    }
    const schemaIsUp = publish === 'published' || publish === 'skipped'
    return { headline: schemaIsUp ? '올리는 중' : '스키마 등록을 기다리는 중', failed: false, facts: [], detail: null }
  }
  switch (deployment.kind) {
    case 'no_documents':
      return { headline: '올릴 문서 파일이 없음', failed: true, facts: [], detail: deployment.detail }
    case 'waiting':
      return {
        headline: '토큰을 기다리는 중',
        failed: false,
        facts: [{ label: '시각', value: formatUnixTime(deployment.at) }],
        detail: deployment.detail,
      }
    case 'skipped':
      return {
        headline: '이미 올린 문서라 건너뜀',
        failed: false,
        facts: [{ label: '묶음 해시', value: deployment.appVersion }],
        detail: null,
      }
    case 'deployed':
      return {
        headline: '올림',
        failed: false,
        facts: [
          { label: '시각', value: formatUnixTime(deployment.at) },
          { label: '문서', value: `${deployment.documents}개` },
          { label: '묶음 해시', value: deployment.appVersion },
        ],
        detail: deployment.pairWriteError !== null
          ? `올린 기록을 저장하지 못해 다음 시작 때 다시 확인합니다: ${deployment.pairWriteError}`
          : null,
      }
    case 'retired':
      return {
        headline: 'Hive 에서 은퇴시킨 버전이라 올리지 않음',
        failed: true,
        facts: [
          { label: '시각', value: formatUnixTime(deployment.at) },
          { label: '묶음 해시', value: deployment.appVersion },
        ],
        detail: null,
      }
    case 'retrying':
      return {
        headline: `다시 시도 대기 · ${GRAPHQL_HIVE_RETRY_REASON_LABEL[deployment.reason]}`,
        failed: false,
        facts: [
          ...httpFact(deployment.httpStatus),
          { label: '시각', value: formatUnixTime(deployment.at) },
          { label: '다음 시도', value: `${Math.round(deployment.nextInSeconds)}초 뒤` },
        ],
        detail: deployment.detail,
      }
    case 'stopped':
      return {
        headline: `멈춤 · ${GRAPHQL_HIVE_STOP_REASON_LABEL[deployment.reason]}`,
        failed: true,
        facts: [...httpFact(deployment.httpStatus), { label: '시각', value: formatUnixTime(deployment.at) }],
        detail: deployment.detail,
      }
  }
}

function Facts({ facts }: { readonly facts: readonly HiveFact[] }) {
  return html`
    <dl className="qo-kv-row mono tnum">
      ${facts.map((fact) => html`
        <div key=${fact.label}>
          <dt>${fact.label}</dt>
          <dd>${fact.value}</dd>
        </div>
      `)}
    </dl>
  `
}

function Usage({ status }: { readonly status: GraphqlHiveStatus }) {
  const lines = graphqlHiveUsageLines(status.usage)
  const failure = lines.lastFailure
  return html`
    <span className="qo-card-kicker">사용량 보고</span>
    <p className=${lines.failed ? 'qo-card-sub qo-note-failed' : 'qo-card-sub'} data-testid="graphql-hive-usage">
      ${lines.headline}
    </p>
    ${lines.facts.length > 0 && html`<${Facts} facts=${lines.facts} />`}
    ${lines.detail !== null && html`<p className="qo-note mono" data-testid="graphql-hive-usage-detail">${lines.detail}</p>`}
    ${failure !== null && html`
      <p className="qo-card-sub" data-testid="graphql-hive-usage-failure">${failure.headline}</p>
      <${Facts} facts=${failure.facts} />
      <p className="qo-note mono" data-testid="graphql-hive-usage-failure-detail">${failure.detail}</p>
    `}
  `
}

function Deployment({ status }: { readonly status: GraphqlHiveStatus }) {
  const lines = graphqlHiveDeploymentLines(status.deployment, status.publish.kind)
  return html`
    <span className="qo-card-kicker">Dashboard 문서</span>
    <p className=${lines.failed ? 'qo-card-sub qo-note-failed' : 'qo-card-sub'} data-testid="graphql-hive-deployment">
      ${lines.headline}
    </p>
    ${lines.facts.length > 0 && html`<${Facts} facts=${lines.facts} />`}
    ${lines.detail !== null && html`<p className="qo-note mono" data-testid="graphql-hive-deployment-detail">${lines.detail}</p>`}
  `
}

function Body({ status }: { readonly status: GraphqlHiveStatus }) {
  const lines = graphqlHivePublishLines(status.publish)
  const settingsFacts: readonly HiveFact[] = [
    { label: '설정', value: GRAPHQL_HIVE_SETTINGS_LABEL[status.settings] },
    ...(status.target !== null ? [{ label: '대상', value: status.target }] : []),
  ]
  return html`
    <${Facts} facts=${settingsFacts} />
    ${status.settingsProblems.map((problem, index) => html`
      <p key=${index} className="qo-note qo-note-failed" data-testid="graphql-hive-settings-problem">${problem}</p>
    `)}
    <span className="qo-card-kicker">스키마 등록</span>
    <p className=${lines.failed ? 'qo-card-sub qo-note-failed' : 'qo-card-sub'} data-testid="graphql-hive-publish">
      ${lines.headline}
    </p>
    ${lines.facts.length > 0 && html`<${Facts} facts=${lines.facts} />`}
    ${lines.detail !== null && html`<p className="qo-note mono" data-testid="graphql-hive-detail">${lines.detail}</p>`}
    <${Deployment} status=${status} />
    <${Usage} status=${status} />
  `
}

function readBody(read: Exclude<Observed<GraphqlHiveStatus>, { readonly kind: 'absent' }>) {
  switch (read.kind) {
    case 'loading':
      return html`<p className="qo-note">불러오는 중</p>`
    case 'unreported':
      return html`<p className="qo-note">서버가 알려 주지 않았습니다</p>`
    case 'failed':
      return html`<p className="qo-note qo-note-failed" role="alert">조회 실패: ${read.error.message}</p>`
    case 'value':
      return html`<${Body} status=${read.data} />`
  }
}

/** Draws nothing for a session that may not read it. */
export function GraphqlHiveStatusCard({ read }: { readonly read: Observed<GraphqlHiveStatus> }) {
  if (read.kind === 'absent') return null
  return html`
    <section className="qo-card" data-testid="graphql-hive-status" aria-label=${TITLE}>
      <div className="qo-card-head"><span className="qo-card-kicker">${TITLE}</span></div>
      ${readBody(read)}
    </section>
  `
}
