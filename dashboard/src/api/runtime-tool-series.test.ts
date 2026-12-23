import { currentSessionEpoch } from '../core/auth'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { resourceCache } from '../core/resource-cache'
import { resetRelayEnvironmentForTest } from '../core/relay-environment'
import { setServerBoot } from '../core/server-boot'
import { toolFailurePercent } from '../lib/tool-series'
import { graphqlVariables } from '../test-support/graphql-request'
import { toolSeriesGqlBody, toolSeriesStreamBody } from '../test-support/tool-series-graphql'
import { runtimeToolSeries } from './runtime-tool-series'

afterEach(() => {
  resourceCache.clearAll()
  resetRelayEnvironmentForTest()
  setServerBoot({ kind: 'serving' })
  vi.unstubAllGlobals()
})

describe('runtime tool series', () => {
  it('joins identical reads, partitions offsets and invalidates both tabs together', async () => {
    const fetcher = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) =>
      Response.json(toolSeriesGqlBody(graphqlVariables(input, init), 4, 1, 2)))
    vi.stubGlobal('fetch', fetcher)
    const tools = runtimeToolSeries('30d', 345)
    const efficiency = runtimeToolSeries('30d', 345)
    const [a, b] = await Promise.all([tools.load('mount'), efficiency.load('mount')])
    expect(fetcher).toHaveBeenCalledTimes(1)
    expect(a.kind).toBe('value')
    expect(a).toEqual(b)
    if (a.kind !== 'value') throw new Error('measurement missing')
    expect(a.data.window.utc_offset_min).toBe(345)
    expect(a.data.buckets).toHaveLength(30)
    expect(toolFailurePercent(a.data.total)).toBe(50)
    expect(toolFailurePercent(a.data.buckets[1]!)).toBeNull()
    expect(toolFailurePercent({ call_count: 4, failure_count: 0, deferred_count: 4 })).toBeNull()
    await efficiency.load('route')
    expect(fetcher).toHaveBeenCalledTimes(1)
    const other = await runtimeToolSeries('30d', -210).load('mount')
    expect(other).toMatchObject({ kind: 'value', data: { window: { utc_offset_min: -210 } } })
    expect(fetcher).toHaveBeenCalledTimes(2)
    resourceCache.invalidateTopics(['tool_metrics'])
    await Promise.all([tools.load('sse'), efficiency.load('sse')])
    expect(fetcher).toHaveBeenCalledTimes(3)
  })

  it('keeps a deadline-only expiry across tabs and accepts both partial edge buckets', async () => {
    const fetcher = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) =>
      Response.json(toolSeriesGqlBody(graphqlVariables(input, init), 1, 0, 0, 2)))
    vi.stubGlobal('fetch', fetcher)
    const tools = runtimeToolSeries('24h', 345)
    const first = await tools.load('mount')
    if (first.kind !== 'value') throw new Error('measurement missing')
    expect(first.data.buckets).toHaveLength(25)
    const expired = tools.decodeFrame(toolSeriesStreamBody(345, 0, 10))
    if (!expired) throw new Error('expiry missing')
    expect(resourceCache.acceptFrame(tools.key, currentSessionEpoch(), expired, tools.observedAt)).toBe(true)
    const later = await runtimeToolSeries('24h', 345).load('route')
    expect(later).toMatchObject({ kind: 'value', data: { total: { call_count: 0 } } })
    expect(fetcher).toHaveBeenCalledTimes(1)
  })

  it.each(['incomplete', 'out-of-order', 'wrong offset', 'wrong span', 'overstated', 'deferred failure'])(
    'refuses %s buckets without repairing observations', async fault => {
      vi.stubGlobal('fetch', async (input: RequestInfo | URL, init?: RequestInit) => {
        const body = toolSeriesGqlBody(graphqlVariables(input, init), 4, 1, 2)
        const data = body.data.toolSeries
        switch (fault) {
          case 'incomplete': data.buckets.pop(); break
          case 'out-of-order': data.buckets.reverse(); break
          case 'wrong offset': for (const b of data.buckets) b.start += 60
            break
          case 'wrong span': data.windowSince -= 1; break
          case 'overstated': data.buckets[0]!.callCount++; break
          case 'deferred failure': data.buckets[0]!.deferredCount = 4; break
        }
        return Response.json(body)
      })
      const result = await runtimeToolSeries('7d', 330).load('mount')
      expect(result).toMatchObject({ kind: 'failed', error: { code: 'invalid_tool_series' } })
    })
})
