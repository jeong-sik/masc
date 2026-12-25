import { describe, expect, it } from 'vitest'
import { mapGraphqlHiveDeployment } from './graphql-hive-deployment-read'
import { graphqlHiveDeploymentLines } from './graphql-hive-status-card'

type Raw = Parameters<typeof mapGraphqlHiveDeployment>[0]

function linesFor(raw: Raw, publish: 'published' | 'waiting' = 'published') {
  const mapped = mapGraphqlHiveDeployment(raw)
  if (!mapped.ok) throw new Error(mapped.error)
  return graphqlHiveDeploymentLines(mapped.value, publish)
}

describe('graphql-hive-deployment-read', () => {
  it('marks document upload off as non-failed and ended as failed', () => {
    expect(graphqlHiveDeploymentLines(null, 'off').failed).toBe(false)
    expect(graphqlHiveDeploymentLines(null, 'ended').failed).toBe(true)
  })

  it('maps every known deployment state with distinct titles and failure flags', () => {
    const cases: ReadonlyArray<readonly [Raw, 'published' | 'waiting', boolean]> = [
      [null, 'waiting', false],
      [null, 'published', false],
      [{ __typename: 'GraphqlHiveDeploymentNoDocuments', detail: 'no file' }, 'published', true],
      [{ __typename: 'GraphqlHiveDeploymentWaiting', at: 1, detail: 'no record' }, 'published', false],
      [{ __typename: 'GraphqlHiveDeploymentSkipped', appVersion: 'v1' }, 'published', false],
      [{ __typename: 'GraphqlHiveDeploymentDeployed', at: 1, appVersion: 'v1', documents: 1, pairWriteError: null }, 'published', false],
      [{ __typename: 'GraphqlHiveDeploymentRetired', at: 1, appVersion: 'v1' }, 'published', true],
      [{ __typename: 'GraphqlHiveDeploymentRetrying', at: 1, retryReason: 'SERVER_ERROR', httpStatus: 503, nextInSeconds: 300, detail: 'HTTP 503' }, 'published', false],
      [{ __typename: 'GraphqlHiveDeploymentStopped', at: 1, stopReason: 'REFUSED_STATUS', httpStatus: 401, detail: 'HTTP 401' }, 'published', true],
    ]
    const titles: string[] = []
    for (const [raw, publish, expectedFailed] of cases) {
      const lines = linesFor(raw, publish)
      expect(lines.headline.length).toBeGreaterThan(0)
      expect(lines.failed).toBe(expectedFailed)
      titles.push(lines.headline)
    }
    expect(new Set(titles).size).toBe(cases.length)
  })

  it('shows how many documents went up and a record that did not save', () => {
    const mapped = mapGraphqlHiveDeployment({
      __typename: 'GraphqlHiveDeploymentDeployed', at: 1_700_000_000, appVersion: 'v1', documents: 150, pairWriteError: 'disk full',
    })
    if (!mapped.ok) throw new Error(mapped.error)
    const lines = graphqlHiveDeploymentLines(mapped.value, 'published')
    expect(lines.failed).toBe(false)
    expect(lines.facts.some((f) => f.value.includes('150'))).toBe(true)
    expect(lines.detail).toContain('disk full')
  })

  it('refuses a member or reason this build does not know', () => {
    expect(mapGraphqlHiveDeployment({ __typename: 'GraphqlHiveDeploymentPaused' as '%other' }).ok).toBe(false)
    expect(mapGraphqlHiveDeployment({
      __typename: 'GraphqlHiveDeploymentStopped', at: 1, stopReason: 'QUEUE_FULL' as '%future added value', httpStatus: null, detail: 'x',
    }).ok).toBe(false)
  })
})
