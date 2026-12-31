/**
 * The GraphQL Hive part of the settings about records and metrics. Hive is one more place the server sends them to, and
 * `[graphql_hive]` in the settings file switches it on. Here a person sees whether the server reads those settings, whether
 * this start sent its schema and the Dashboard's documents, and how the usage report stands (graphql-hive-status-read.ts,
 * graphql-hive-usage-lines.ts). Nothing here changes the publish or the report.
 */

import { useEffect, type ReactNode } from 'react'
import { sessionEpoch } from '../../core/auth'
import { useUnnamedReads } from '../../core/followed-reads'
import type { Observed } from '../../core/resource-cache'
import { html } from '../../lib/html'
import { RUNTIME_TOML_PATH } from '../../routes/paths'
import type { GraphqlHiveDeployment } from './graphql-hive-deployment-read'
import type {
  GraphqlHiveOffReason,
  GraphqlHivePublish,
  GraphqlHiveRetryReason,
  GraphqlHiveStopReason,
} from './graphql-hive-publish-read'
import { loadGraphqlHiveStatus, readGraphqlHiveStatus, type GraphqlHiveSettingsState, type GraphqlHiveStatus } from './graphql-hive-status-read'
import { graphqlHiveUsageLines, type HiveFact } from './graphql-hive-usage-lines'
import { formatUnixTime } from './types'
import '../../styles/features/settings-surface.css'
import './graphql-hive-status-card.css'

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
  publish_busy: 'Hive가 다른 등록을 처리하는 중',
}

export const GRAPHQL_HIVE_STOP_REASON_LABEL: Record<GraphqlHiveStopReason, string> = {
  refused_status: '요청 거절',
  errors_in_body: '응답에 오류가 있음',
  rejected: 'Hive가 등록을 거절함',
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
        headline: publish.valid ? '등록됨' : '등록됨 · Hive가 유효하지 않다고 봤습니다',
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
        headline: 'Hive에서 은퇴시킨 버전이라 올리지 않음',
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
  if (facts.length === 0) return null
  return html`
    <dl className="hive-facts tnum">
      ${facts.map((fact) => html`
        <div key=${fact.label}>
          <dt>${fact.label}</dt>
          <dd>${fact.value}</dd>
        </div>
      `)}
    </dl>
  `
}

function Step({ name, lines, testId, detailTestId, children }: {
  readonly name: string
  readonly lines: GraphqlHiveStepLines
  readonly testId: string
  readonly detailTestId: string
  readonly children?: ReactNode
}) {
  return html`
    <div className="hive-step">
      <h4>${name}</h4>
      <div>
        <p data-failed=${lines.failed ? 'true' : undefined} data-testid=${testId}>${lines.headline}</p>
        <${Facts} facts=${lines.facts} />
        ${lines.detail !== null && html`<p className="hive-detail mono" data-testid=${detailTestId}>${lines.detail}</p>`}
        ${children}
      </div>
    </div>
  `
}

function Body({ status }: { readonly status: GraphqlHiveStatus }) {
  if (status.settings === 'absent') return html`<p className="hive-rest">지금은 꺼져 있습니다.</p>`
  const usage = graphqlHiveUsageLines(status.usage)
  const failure = usage.lastFailure
  return html`
    <div className="hive-step">
      <h4>설정</h4>
      <div>
        <p data-failed=${status.settings === 'refused' ? 'true' : undefined}>${GRAPHQL_HIVE_SETTINGS_LABEL[status.settings]}</p>
        <${Facts} facts=${status.target === null ? [] : [{ label: '대상', value: status.target }]} />
        ${status.settingsProblems.map((problem) => html`
          <p key=${problem} className="hive-detail mono" data-testid="graphql-hive-settings-problem">${problem}</p>
        `)}
      </div>
    </div>
    <${Step} name="스키마 등록" lines=${graphqlHivePublishLines(status.publish)} testId="graphql-hive-publish" detailTestId="graphql-hive-detail" />
    <${Step} name="Dashboard 문서" lines=${graphqlHiveDeploymentLines(status.deployment, status.publish.kind)}
      testId="graphql-hive-deployment" detailTestId="graphql-hive-deployment-detail" />
    <${Step} name="사용량 보고" lines=${usage} testId="graphql-hive-usage" detailTestId="graphql-hive-usage-detail">
      ${failure !== null && html`
        <p data-testid="graphql-hive-usage-failure">${failure.headline}</p>
        <${Facts} facts=${failure.facts} />
        <p className="hive-detail mono" data-testid="graphql-hive-usage-failure-detail">${failure.detail}</p>
      `}
    <//>
  `
}

function readBody(read: Exclude<Observed<GraphqlHiveStatus>, { readonly kind: 'absent' }>) {
  switch (read.kind) {
    case 'loading':
      return html`<p className="hive-rest">불러오는 중</p>`
    case 'unreported':
      return html`<p className="hive-rest">서버가 알려 주지 않았습니다</p>`
    case 'failed':
      return html`<p className="hive-rest" data-failed="true" role="alert">조회 실패: ${read.error.message}</p>`
    case 'value':
      return html`<${Body} status=${read.data} />`
  }
}

const TITLE_ID = 'graphql-hive-title'

/** Draws nothing for a session that may not read it. */
export function GraphqlHiveStatusCard({ read }: { readonly read: Observed<GraphqlHiveStatus> }) {
  if (read.kind === 'absent') return null
  return html`
    <section className="set-section hive" data-testid="graphql-hive-status" aria-labelledby=${TITLE_ID}>
      <div className="set-section-head"><h3 id=${TITLE_ID}>GraphQL Hive로 보내기</h3></div>
      <div className="set-field-desc set-section-note">
        서버의 GraphQL 스키마와 사용 기록을 Hive에 올립니다. <a href=${`#${RUNTIME_TOML_PATH}`}>설정 파일</a>의 <code>[graphql_hive]</code>에서 켭니다.
      </div>
      ${readBody(read)}
    </section>
  `
}

/** The same, read when it opens. */
export function GraphqlHivePanel() {
  const epoch = sessionEpoch.value
  useEffect(() => { void loadGraphqlHiveStatus('mount') }, [epoch])
  useUnnamedReads(() => { void loadGraphqlHiveStatus('mount') })
  return html`<${GraphqlHiveStatusCard} read=${readGraphqlHiveStatus()} />`
}
