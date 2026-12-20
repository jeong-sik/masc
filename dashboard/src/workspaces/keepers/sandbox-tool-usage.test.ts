import { cleanup, render } from '@testing-library/react'
import { afterEach, describe, expect, it } from 'vitest'
import { fetchKeeperSandbox } from '../../api/sandboxes-relay'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { html } from '../../lib/html'
import { keeperSandboxFoundGqlBody, ZERO_TOOL_METRICS } from '../../test-support/sandboxes-graphql'
import { SandboxToolUsage } from './sandbox-tool-usage'

afterEach(() => {
  cleanup()
  resetRelayEnvironmentForTest()
})

async function showMetrics(toolMetrics: Record<string, unknown>) {
  const body = keeperSandboxFoundGqlBody({ keeper: 'alpha', backend: 'ssh_bound', toolMetrics })
  const res = await fetchKeeperSandbox('alpha', { fetchImpl: async () => Response.json(body) })
  if (!res.ok || !res.value || res.value === 'pending') throw new Error('Expected a resolved Keeper observation')
  return render(html`<${SandboxToolUsage} observation=${res.value.toolMetrics} />`)
}

describe('Keeper sandbox tool outcomes', () => {
  it('separates deferred calls, classified failures and the known share of the traffic', async () => {
    const panel = await showMetrics({
      ...ZERO_TOOL_METRICS, coverage: 'ATTRIBUTED_ONLY',
      stats: {
        callCount: 6, failureCount: 2, deferredCount: 2, failureUnclassifiedCount: 1,
        failureClasses: { ...ZERO_TOOL_METRICS.stats.failureClasses, runtimeFailure: 1 },
        totalMs: 18, p50Ms: 0.245, p95Ms: 10, maxMs: 10,
      },
    })
    expect(panel.getByRole('status').textContent).toContain('확인된 건만')
    const region = panel.getByRole('region')
    for (const value of ['6건', '완료 2건', '실패 2건', '보류 2건', '4건 중 실패율 50.0%',
      '실행 오류 1건', '분류 없음 1건', '0.245ms', '10ms']) {
      expect(region.textContent).toContain(value)
    }
    expect(region.textContent).not.toContain('운영자 취소')
  })

  it('does not report a failure rate when no calls have settled', async () => {
    const panel = await showMetrics({
      ...ZERO_TOOL_METRICS,
      stats: {
        ...ZERO_TOOL_METRICS.stats, callCount: 2, deferredCount: 2,
        totalMs: 5000, p50Ms: 2000, p95Ms: 3000, maxMs: 3000,
      },
    })
    expect(panel.getByRole('region').textContent).toContain('보류 2건')
    expect(panel.getByRole('region').textContent).not.toContain('%')
    expect(panel.queryByRole('status')).toBeNull()
  })

  it.each([
    ['READ_FAILED', '읽지 못했습니다'],
    ['CALLER_OMITTED', '호출자 목록'],
    ['NOT_REQUESTED', '이번 조회'],
  ])('does not turn %s into idle traffic', async (reason, explanation) => {
    const panel = await showMetrics({ __typename: 'SandboxToolUnobserved', reason })
    expect(panel.getByRole('status').textContent).toContain(explanation)
    expect(panel.getByRole('region').textContent).not.toMatch(/건|%|ms/)
  })

  it('distinguishes measured idle from unavailable and unknown latency', async () => {
    const panel = await showMetrics(ZERO_TOOL_METRICS)
    expect(panel.getByRole('region').textContent).toContain('0건')
    expect(panel.getByRole('region').textContent).not.toMatch(/%|ms/)
    expect(panel.queryByRole('status')).toBeNull()
  })
})
