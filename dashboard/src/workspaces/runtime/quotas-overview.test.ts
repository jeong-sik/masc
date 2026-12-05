// @vitest-environment happy-dom
import { html } from 'htm/preact'
import { render } from 'preact'
import { act } from 'preact/test-utils'
import { afterEach, beforeEach, describe, expect, it } from 'vitest'
import type { ProviderAdmissionPool } from '../../api/schemas/runtime-resolved'
import { QuotasOverview } from './quotas-overview'
import type { OverviewRead } from './quotas-overview-parts'
import type { RuntimeResolvedPayload } from './types'

const pool = (name: string, active: number, queue: number): ProviderAdmissionPool => ({
  pool: name,
  scope: 'process_endpoint_credential',
  runtime_ids: [`${name}-rt`],
  snapshot: { max_slots: 4, active, available: 4 - active, queue_length: queue },
})

const resolved = (pools: readonly ProviderAdmissionPool[]): OverviewRead<RuntimeResolvedPayload> => ({
  kind: 'ready',
  data: {
    config_path: null,
    default_route: null,
    default_runtime: null,
    runtimes: [],
    lanes: [],
    assignments: [],
    provider_admission_pools: pools,
  },
})

describe('QuotasOverview requests running now', () => {
  let host: HTMLElement

  beforeEach(() => {
    host = document.createElement('div')
    document.body.appendChild(host)
  })

  afterEach(() => {
    render(null, host)
    host.remove()
  })

  const draw = (pools: readonly ProviderAdmissionPool[]) => act(() => {
    render(html`
      <${QuotasOverview}
        resolved=${resolved(pools)}
        accounts=${{ kind: 'loading' }}
        accountsRefreshNote=${null}
        metrics=${{ kind: 'loading' }}
        nowUnix=${1_700_000_000}
        onInspect=${() => {}}
        onOpenAccount=${() => {}}
      />
    `, host)
  })
  const shown = () => [...host.querySelectorAll('[data-testid^="qo-pool-pool"]')].map((row) => row.getAttribute('data-testid'))

  it('shows the pools that run or wait and folds the idle ones behind one line', () => {
    draw([pool('pool:a', 0, 0), pool('pool:b', 2, 0), pool('pool:c', 0, 0), pool('pool:d', 0, 1)])

    expect(shown()).toEqual(['qo-pool-pool:d', 'qo-pool-pool:b'])
    const toggle = host.querySelector<HTMLButtonElement>('[data-testid="qo-pools-idle"]')!
    expect(toggle.textContent?.trim()).toBe('쉬는 풀 2개')

    act(() => toggle.click())
    expect(shown()).toEqual(['qo-pool-pool:d', 'qo-pool-pool:b', 'qo-pool-pool:a', 'qo-pool-pool:c'])
    expect(toggle.textContent?.trim()).toBe('접기')
  })

  it('says nothing runs when every pool is idle and keeps them one press away', () => {
    draw([pool('pool:a', 0, 0), pool('pool:b', 0, 0)])

    const section = host.querySelector('[data-testid="qo-pools"]')!
    expect(section.textContent).toContain('도는 요청도 기다리는 요청도 없어요.')
    expect(shown()).toEqual([])
    expect(host.querySelector('[data-testid="qo-pools-idle"]')?.textContent?.trim()).toBe('쉬는 풀 2개')
  })
})
