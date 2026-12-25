import { describe, expect, it } from 'vitest'
import { mapGraphqlHiveDeployment } from './graphql-hive-deployment-read'
import { graphqlHiveDeploymentLines } from './graphql-hive-status-card'

type Raw = Parameters<typeof mapGraphqlHiveDeployment>[0]

function headline(raw: Raw, publish: 'published' | 'waiting' = 'published'): string {
  const mapped = mapGraphqlHiveDeployment(raw)
  if (!mapped.ok) throw new Error(mapped.error)
  return graphqlHiveDeploymentLines(mapped.value, publish).headline
}

describe('graphql-hive-deployment-read', () => {
  it('shows that the document upload is off when schema publishing is off', () => {
    expect(graphqlHiveDeploymentLines(null, 'off')).toMatchObject({ headline: '꺼짐', failed: false })
  })

  it('shows that a restart is required when schema publishing has ended', () => {
    expect(graphqlHiveDeploymentLines(null, 'ended')).toMatchObject({
      headline: '멈춤 · 서버를 재시작해야 올릴 수 있음',
      failed: true,
    })
  })

  it('maps every member to one headline', () => {
    expect(headline(null, 'waiting')).toBe('스키마 등록을 기다리는 중')
    expect(headline(null)).toBe('올리는 중')
    expect(headline({ __typename: 'GraphqlHiveDeploymentNoDocuments', detail: 'no file' })).toBe('올릴 문서 파일이 없음')
    expect(headline({ __typename: 'GraphqlHiveDeploymentWaiting', at: 1, detail: 'no record' })).toBe('토큰을 기다리는 중')
    expect(headline({ __typename: 'GraphqlHiveDeploymentSkipped', appVersion: 'v1' })).toBe('이미 올린 문서라 건너뜀')
    expect(headline({ __typename: 'GraphqlHiveDeploymentRetired', at: 1, appVersion: 'v1' })).toBe('Hive 에서 은퇴시킨 버전이라 올리지 않음')
    expect(headline({
      __typename: 'GraphqlHiveDeploymentRetrying', at: 1, retryReason: 'SERVER_ERROR', httpStatus: 503, nextInSeconds: 300, detail: 'HTTP 503',
    })).toBe('다시 시도 대기 · Hive 서버 오류')
    expect(headline({
      __typename: 'GraphqlHiveDeploymentStopped', at: 1, stopReason: 'REFUSED_STATUS', httpStatus: 401, detail: 'HTTP 401',
    })).toBe('멈춤 · 요청 거절')
  })

  it('shows how many documents went up and a record that did not save', () => {
    const mapped = mapGraphqlHiveDeployment({
      __typename: 'GraphqlHiveDeploymentDeployed', at: 1_700_000_000, appVersion: 'v1', documents: 150, pairWriteError: 'disk full',
    })
    if (!mapped.ok) throw new Error(mapped.error)
    const lines = graphqlHiveDeploymentLines(mapped.value, 'published')
    expect(lines.headline).toBe('올림')
    expect(lines.facts).toContainEqual({ label: '문서', value: '150개' })
    expect(lines.detail).toContain('disk full')
  })

  it('refuses a member or reason this build does not know', () => {
    expect(mapGraphqlHiveDeployment({ __typename: 'GraphqlHiveDeploymentPaused' as '%other' }).ok).toBe(false)
    expect(mapGraphqlHiveDeployment({
      __typename: 'GraphqlHiveDeploymentStopped', at: 1, stopReason: 'QUEUE_FULL' as '%future added value', httpStatus: null, detail: 'x',
    }).ok).toBe(false)
  })
})
