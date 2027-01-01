// The trend window is empty. The independent 24h runtime and Keeper
// queries both have measurements. Neither needs a model bucket to display.
import assert from 'node:assert/strict'
import { ROUTE } from '../src/routes/paths.ts'
import { graphqlOperation } from '../src/test-support/graphql-request.ts'

export async function checkRuntimeCache({ page, origin, size, capture }) {
  const readings = [
    ['ridge', 99740, '99.74%'],
    ['coast', 99999, '>99.99%'],
    ['forest', 100000, '100%'],
    ['lake', 0, '0%'],
  ]
  const inputTokens = 100000
  const runtimes = readings.map(([runtimeId, cacheReadTokens]) => ({
    runtimeId, entryCount: 1, readingCount: 1, errorCount: 0, totalInputTokens: inputTokens,
    totalOutputTokens: 10, p50LatencyMs: 105, p95LatencyMs: 105, buckets: [],
    cachedInput: { inputTokens, cacheReadTokens, sampleCount: 1 },
  }))
  const keepers = readings.map(([keeperName, read]) => ({
    keeperName, recordsRead: 'COMPLETE', sampleCount: 1, totalTokens: inputTokens + 10,
    totalCostUsd: null, p95LatencyMs: 105, cacheHitPct: read / inputTokens * 100,
    tokensSamples: { reported: 1, unreported: 0, unread: 0 },
    costSamples: { reported: 0, unreported: 1, unread: 0 },
  }))
  await page.route(url => url.origin === origin && url.pathname === '/graphql', route => {
    const req = route.request()
    switch (graphqlOperation(req.url(), { body: req.postData() })) {
      case 'RuntimeMetricsReadQuery':
        return route.fulfill({ json: { data: { runtimeMetrics: {
          __typename: 'RuntimeMetricsReady', observedAt: Date.now() / 1000,
          windowMinutes: 1440, bucketMinutes: 60, attributedEntries: readings.length,
          attributedReadings: readings.length, unattributedEntries: 0, runtimes,
        } } } })
      case 'UsageKeepersCostsQuery':
        return route.fulfill({ json: { data: { keeperCosts: { windowMinutes: 1440, keepers } } } })
      default:
        return route.fallback()
    }
  })
  await page.goto(origin + '/dashboard/#' + ROUTE.runtimeUsage)
  const usage = page.getByTestId('runtime-usage-tab')
  await usage.getByText('선택한 기간에 집계된 요청이 없습니다.', { exact: true }).waitFor()
  const table = usage.getByTestId('usage-keepers')
  for (const [name, , percent] of readings) {
    const rank = usage.getByTestId('qo-runtime-' + name)
    await rank.waitFor()
    assert.match(await rank.innerText(), new RegExp('캐시 ' + percent.replace('.', '[.]') + '(?:\\s|$)'))
    const cell = table.locator('tbody tr').filter({ hasText: name }).getByText(percent, { exact: true })
    await cell.waitFor()
  }
  await usage.getByTestId('qo-runtime-coast').scrollIntoViewIfNeeded()
  await capture(page, size + '-runtime-cache')
  await table.scrollIntoViewIfNeeded()
  await capture(page, size + '-keeper-cache-usage')
}
