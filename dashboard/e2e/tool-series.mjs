// Draws Observability → Tools in Chromium against local fixtures. Tools opens a 24h
// stream after the Observer connection admits it, and reads 7d/30d snapshots.
// The synthetic metrics use a fixed clock so screenshot data is repeatable.
// TOOL_SERIES_RECORDED_JSON can supply the 24h payload in place of synthetic data.
import { chromium } from 'playwright'
import { observerHeaders } from '../fixtures/observer/headers.ts'
import { toolSeriesGqlBody, toolSeriesStreamBody } from '../src/test-support/tool-series-graphql.ts'
import { readFileSync } from 'node:fs'
import { createServer } from 'node:http'
import { once, EventEmitter } from 'node:events'
import { legendValueText } from '../src/components/primitives/uplot-legend.ts'

const appUrl = process.env.TOOL_SERIES_APP_URL
if (!appUrl) throw new Error('TOOL_SERIES_APP_URL is required')
const artifactDir = process.env.TOOL_SERIES_ARTIFACT_DIR ?? '/tmp'
const recordedPath = process.env.TOOL_SERIES_RECORDED_JSON
const recorded = recordedPath ? JSON.parse(readFileSync(recordedPath, 'utf8')) : null

const SEOUL_OFFSET_MIN = 540
const OBSERVER_INSTANCE = observerHeaders['x-masc-sse-instance-id']
const liveMetrics = recorded ?? toolSeriesStreamBody(SEOUL_OFFSET_MIN, 18, 30, 3)
const requests = []

const EXECUTION_SNAPSHOT = {
  execution_publication_epoch: 'tool-series-e2e',
  execution_publication_generation: 1,
  status: { workspace_root: '/fixture/tool-series', project: 'tool-series-e2e' },
  observer_instance_id: OBSERVER_INSTANCE,
  projection_diagnostics: { read_completeness: 'complete', read_error: null },
}

const json = (route, body, status = 200) =>
  route.fulfill({ status, contentType: 'application/json', body: JSON.stringify(body) })

// Only the snapshot uses GraphQL. The 24h stream carries the native snake-case
// series, including when replaying a response captured from a running server.
const snapshots = new Map()
function answerGraphql(route) {
  const params = new URL(route.request().url()).searchParams
  const operation = params.get('operationName')
  if (operation === 'ToolsTabDashboardToolsQuery') {
    return json(route, { data: { dashboardTools: {
      __typename: 'DashboardToolsReady', tools: [], usageByTool: [],
    } } })
  }
  if (operation === 'KeeperGroupsQuery') {
    return json(route, { data: { keeperGroups: {
      __typename: 'KeeperGroupsSnapshot', groups: [], configuredKeeperNames: [],
    } } })
  }
  if (operation !== 'RuntimeToolSeriesQuery') {
    return json(route, { data: {}, errors: [{ message: 'No fixture for ' + operation }] })
  }
  const { sinceHours, bucket, utcOffsetMin } = JSON.parse(params.get('variables'))
  requests.push({ transport: 'snapshot', since_hours: String(sinceHours),
    bucket: bucket.toLowerCase(), utc_offset_min: String(utcOffsetMin) })
  // Give every window a distinct failure count. A recording may predate
  // the fixture clock. Order the initial answer before its first frame.
  const failures = sinceHours === 24 ? 1 : sinceHours === 168 ? 4 : 7
  const until = sinceHours === 24 ? liveMetrics.generated_at - 1 : undefined
  const response = toolSeriesGqlBody(route.request().url(), 24, failures, 2, 10, until)
  snapshots.set(sinceHours, response.data.toolSeries)
  return json(route, response)
}

// The two event streams. Route handlers cannot keep a response open, so the page's requests for
// them are passed on to this loopback server, which writes each frame and holds the stream until
// the page closes it.
function openEventStream(response, headers) {
  response.writeHead(200, {
    ...observerHeaders,
    'cache-control': 'no-cache',
    ...headers,
  })
  response.flushHeaders()
}
const connections = new EventEmitter()
const active = new Set()
const streamServer = createServer((request, response) => {
  const url = new URL(request.url, 'http://stream-server')
  if (url.pathname === '/api/v1/auth/events') {
    openEventStream(response, { 'x-masc-sse-replay': 'fresh' })
  } else if (url.pathname === '/api/v1/tool-metrics/series/stream') {
    if (request.headers['x-masc-sse-instance-id'] !== OBSERVER_INSTANCE) {
      response.writeHead(409).end()
      return
    }
    openEventStream(response, {})
    requests.push({ transport: 'stream', ...Object.fromEntries(url.searchParams) })
    active.add(response)
    response.once('close', () => active.delete(response))
    connections.emit('connected')
  } else {
    response.writeHead(404).end()
  }
})
await new Promise(resolve => streamServer.listen(0, '127.0.0.1', resolve))
const streamOrigin = `http://127.0.0.1:${streamServer.address().port}`
const toStreamServer = route => {
  const url = new URL(route.request().url())
  return route.continue({ url: `${streamOrigin}${url.pathname}${url.search}` })
}

const failures = []
function check(ok, message) {
  if (!ok) failures.push(message)
}

let browser
let page
try {
  browser = await chromium.launch({ headless: true })
  const context = await browser.newContext({ viewport: { width: 1360, height: 2000 }, timezoneId: 'Asia/Seoul' })
  page = await context.newPage()
  const pageErrors = []
  page.on('pageerror', error => pageErrors.push(String(error)))
  await page.route(url => url.pathname.startsWith('/api/'), route => json(route, {}))
  await page.route(url => url.pathname === '/health', route => json(route, {
    account_mode: 'Multi_account',
    auth_methods: {},
  }))
  await page.route(url => url.pathname === '/api/v1/dashboard/shell', route => json(route, {
    auth: { enabled: true, require_token: true, token_valid: true, effective_role: 'worker', effective_admin: false },
  }))
  await page.route(url => url.pathname === '/health/ready', route => json(route, { ready: true }))
  await page.route(url => url.pathname === '/auth/session', route => json(route, {
    user_id: 'fixture', csrf_token: 'fixture-only', workspace_id: 'fixture',
  }))
  await page.route(url => url.pathname === '/api/v1/auth/whoami', route => json(route, {
    principal: { kind: 'human', id: 'fixture' }, role: 'worker', workspace_id: 'fixture',
    observer_instance_id: OBSERVER_INSTANCE,
  }))
  await page.route(url => url.pathname === '/graphql', answerGraphql)
  await page.route(url => url.pathname === '/api/v1/auth/events', toStreamServer)
  await page.route(url => url.pathname === '/api/v1/dashboard/execution', route => json(route, EXECUTION_SNAPSHOT))
  await page.route(url => url.pathname === '/api/v1/tool-metrics/series/stream', toStreamServer)

  const toolsHash = '#/observability/tools'
  await page.goto(`${appUrl}${toolsHash}`)
  const chart = page.getByRole('region', { name: '도구 호출 & 실패 시계열' })
  const canvas = chart.locator('canvas')
  const badge = page.getByTestId('tools-stream-badge')
  const shot = name => chart.screenshot({ path: `${artifactDir}/${name}.png` })

  function sawRequest(transport, sinceHours, bucket, after = 0) {
    return requests.slice(after).some(request =>
      request.transport === transport
      && request.since_hours === String(sinceHours)
      && request.bucket === bucket
      && request.utc_offset_min === String(SEOUL_OFFSET_MIN))
  }

  // Read uPlot's actual point. The subtitle comes from a different path
  // and could advance even when setData never updates the chart.
  async function waitForMetrics(failures, callsAtStart, failuresAtStart) {
    await chart.getByText(new RegExp(`실패 ${failures} · p95`)).waitFor({ timeout: 20_000 })
    await canvas.waitFor({ timeout: 20_000 })
    await page.mouse.move(0, 0)
    await chart.locator('.u-over').hover({ position: { x: 1, y: 1 } })
    for (const [label, amount] of [['도구 호출 수', callsAtStart], ['실패 수', failuresAtStart]]) {
      const value = chart.locator('.u-legend .u-series').filter({ hasText: label }).locator('.u-value')
      const expected = legendValueText(amount, undefined)
      await value.filter({ hasText: new RegExp(`^${expected}$`) }).waitFor({ timeout: 10_000 })
    }
    await page.mouse.move(0, 0)
  }

  async function checkSnapshot(hours) {
    const snapshot = snapshots.get(hours)
    if (!snapshot) throw new Error(`missing snapshot for ${hours}h`)
    const point = snapshot.buckets[0]
    await waitForMetrics(snapshot.total.failureCount, point.callCount, point.failureCount)
  }

  async function sendFrame(response, sample) {
    if (active.size !== 1 || !active.has(response)) throw new Error('unexpected metrics stream ownership')
    response.write(`data: ${JSON.stringify(sample)}\r\r`)
    await badge.filter({ hasText: 'LIVE SSE (tool-metrics)' }).waitFor({ timeout: 20_000 })
    const point = sample.buckets[0]
    await waitForMetrics(sample.total.failure_count, point.call_count, point.failure_count)
  }

  async function initialRead() {
    await badge.filter({ hasText: 'SNAPSHOT (24h)' }).waitFor({ timeout: 20_000 })
    await checkSnapshot(24)
    if (active.size === 0) await once(connections, 'connected', { signal: AbortSignal.timeout(20_000) })
    const [response] = active
    await sendFrame(response, liveMetrics)
    return response
  }

  const metricStream = await initialRead()
  check(sawRequest('snapshot', 24, 'hour'), '24h chart did not request the hourly snapshot in Asia/Seoul')
  check(sawRequest('stream', 24, 'hour'), '24h chart did not attach its hourly stream to the Observer')
  await shot('tool-series-24h')

  // Deliver a second sample over the same open response. The number must change and the badge stay live without another request or time-window selection.
  const nextFailures = [1, 2, 3].find(n =>
    n !== liveMetrics.total.failure_count && n !== liveMetrics.buckets[0].failure_count)
  const nextSample = toolSeriesStreamBody(SEOUL_OFFSET_MIN, 20, 0, nextFailures, liveMetrics.generated_at + 1)
  const beforeUpdate = requests.length
  await sendFrame(metricStream, nextSample)
  check(requests.length === beforeUpdate, 'a second live frame triggered another metrics request')
  await badge.filter({ hasText: 'LIVE SSE (tool-metrics)' }).waitFor()

  async function pickSnapshot(label, sinceHours) {
    const after = requests.length
    const timeWindow = page.getByRole('group', { name: '시간 창 선택' })
    await timeWindow.getByRole('button', { name: label, exact: true }).click()
    await badge.filter({ hasText: `SNAPSHOT (${label})` }).waitFor({ timeout: 20_000 })
    await checkSnapshot(sinceHours)
    if (active.has(metricStream)) await once(metricStream, 'close', { signal: AbortSignal.timeout(10_000) })
    check(active.size === 0, 'a daily snapshot retained an active metrics stream')
    check(sawRequest('snapshot', sinceHours, 'day', after), `${label} chart did not request a daily snapshot in Asia/Seoul`)
    check(!requests.slice(after).some(request => request.transport === 'stream'), `${label} chart opened a live stream`)
    await shot(`tool-series-${label}`)
  }

  await pickSnapshot('7d', 168)
  await pickSnapshot('30d', 720)

  await page.goto(`${appUrl}?theme=light&win=24h${toolsHash}`)
  await initialRead()
  const waitForLightTheme = () => page.waitForFunction(() => {
    const root = document.documentElement
    return root.dataset.theme === 'light' && getComputedStyle(root).colorScheme === 'light'
  }, undefined, { timeout: 5_000 })
  await waitForLightTheme()
  await shot('tool-series-24h-light')
  await page.setViewportSize({ width: 390, height: 900 })
  await waitForLightTheme()
  await shot('tool-series-24h-phone')
  const overflow = await chart.evaluate(element => element.scrollWidth - element.clientWidth)
  check(overflow <= 1, `the chart is ${overflow}px wider than its box at 390px`)
  check(pageErrors.length === 0, `page errors: ${pageErrors.join(' | ')}`)
} catch (error) {
  console.error(error)
  console.error(`requests: ${JSON.stringify(requests)}`)
  if (page) {
    console.error(`dashboard: ${(await page.locator('body').innerText({ timeout: 5_000 }).catch(() => '')).slice(0, 600)}`)
    await page.screenshot({ path: `${artifactDir}/tool-series-failure.png`, timeout: 5_000 }).catch(() => {})
  }
  failures.push('the run stopped before the last check')
} finally {
  await browser?.close()
  streamServer.closeAllConnections()
  await new Promise(resolve => streamServer.close(resolve))
}

if (failures.length > 0) {
  for (const message of failures) console.error(`FAIL ${message}`)
  process.exitCode = 1
}
