// Draws Observability → Tools in Chromium against local fixtures. Tools opens a 24h
// stream after the Observer connection admits it, and reads 7d/30d snapshots.
// The synthetic metrics use a fixed clock so screenshot data is repeatable.
// TOOL_SERIES_RECORDED_JSON can supply the 24h payload in place of synthetic data.
import { chromium } from 'playwright'
import { observerHeaders } from '../fixtures/observer/headers.ts'
import { toolSeriesGqlBody, toolSeriesStreamBody } from '../src/test-support/tool-series-graphql.ts'
import { runToolSeriesBatch, SEOUL_OFFSET_MIN } from './tool-series-batch.mjs'
import { createServer } from 'node:http'
import { once, EventEmitter } from 'node:events'
import { legendValueText } from '../src/components/primitives/uplot-legend.ts'

const appUrl = process.env.TOOL_SERIES_APP_URL
if (!appUrl) throw new Error('TOOL_SERIES_APP_URL is required')
const artifactDir = process.env.TOOL_SERIES_ARTIFACT_DIR ?? '/tmp'
const recordedPath = process.env.TOOL_SERIES_RECORDED_JSON
const paths = process.argv.slice(2)
if (recordedPath && paths.length) throw new Error('Choose one source of tool series recordings')
if (recordedPath) paths.push(recordedPath)

const OBSERVER_INSTANCE = observerHeaders['x-masc-sse-instance-id']

await runToolSeriesBatch(chromium, paths, artifactDir, exercise)

async function exercise(context, recorded, artifactDir) {
  const liveMetrics = recorded ?? toolSeriesStreamBody(SEOUL_OFFSET_MIN, 18, 30, 3)
  const requests = []

  const json = (route, body, status = 200) =>
    route.fulfill({ status, contentType: 'application/json', body: JSON.stringify(body) })

  // Only the snapshot uses GraphQL. The 24h stream carries the native snake-case
  // series, including when replaying a response captured from a running server.
  const snapshots = new Map()
  const events = new EventEmitter()
  function answerGraphql(route) {
    const params = new URL(route.request().url()).searchParams
    const operation = params.get('operationName')
    if (operation === 'ToolsTabDashboardToolsQuery') {
      return json(route, { data: { dashboardTools: {
        __typename: 'DashboardTools', tools: [],
      } } })
    }
    if (operation === 'KeeperGroupsQuery') {
      return json(route, { data: { keeperGroups: {
        __typename: 'KeeperGroupsSnapshot', groups: [], configuredKeeperNames: [],
      } } })
    }
    if (operation === 'ToolQualityQuery') {
      return json(route, { data: { toolQuality: {
        byKeeper: [], byRuntime: [], byTool: [], failureCategories: [],
        generatedAt: new Date(liveMetrics.generated_at * 1000).toISOString(), sampling: 'WINDOW_HOURS',
        total: 0, success: 0, failure: 0, deferred: 0, unsettled: 0, malformed: 0, successRate: 0,
      } } })
    }
    if (operation !== 'RuntimeToolSeriesQuery') {
      return json(route, { data: {}, errors: [{ message: 'No fixture for ' + operation }] })
    }
    const variables = JSON.parse(params.get('variables'))
    const { sinceHours, bucket, utcOffsetMin } = variables
    requests.push({ transport: 'snapshot', since_hours: String(sinceHours),
      bucket: bucket.toLowerCase(), utc_offset_min: String(utcOffsetMin) })
    // Give every window a distinct failure count. A recording may predate
    // the fixture clock. Order the initial answer before its first frame.
    const failures = sinceHours === 24 ? 1 : sinceHours === 168 ? 4 : 7
    const until = sinceHours === 24 ? liveMetrics.generated_at - 1 : undefined
    const response = toolSeriesGqlBody(variables, 24, failures, 2, 10, until)
    snapshots.set(sinceHours, response.data.toolSeries)
    events.emit(`snapshot-${sinceHours}`)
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
      events.emit('connected')
    } else {
      response.writeHead(404).end()
    }
  })
  streamServer.listen(0, '127.0.0.1')
  await once(streamServer, 'listening')
  const streamOrigin = `http://127.0.0.1:${streamServer.address().port}`
  const toStreamServer = route => {
    const url = new URL(route.request().url())
    return route.continue({ url: `${streamOrigin}${url.pathname}${url.search}` })
  }

  const failures = []
  function check(ok, message) {
    if (!ok) failures.push(message)
  }

  let page
  try {
    page = await context.newPage()
    const pageErrors = []
    page.on('pageerror', error => pageErrors.push(String(error)))
    await page.route(url => url.pathname.startsWith('/api/'), route => json(route, {}))
    await page.route(url => url.pathname === '/health', route => json(route, {
      account_mode: 'Multi_account',
      auth_methods: {},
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
    await page.route(url => url.pathname === '/api/v1/tool-metrics/series/stream', toStreamServer)

    const toolsHash = '#/observability/tools'
    await page.goto(`${appUrl}${toolsHash}`)
    const panel = page.getByTestId('tool-calls-panel')
    const chart = panel.locator('.uplot-host')
    const canvas = chart.locator('canvas')
    const badge = live => page.locator(`[data-testid="tools-stream-badge"][data-live="${live}"]`)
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
    async function waitForMetrics(calls, callsAtStart, failuresAtStart) {
      // A recorded idle window replaces the chart with the empty-state message.
      if (calls === 0) {
        await chart.getByRole('status').waitFor({ timeout: 20_000 })
        await canvas.waitFor({ state: 'detached', timeout: 20_000 })
        return
      }
      await canvas.waitFor({ timeout: 20_000 })
      await page.mouse.move(0, 0)
      await chart.locator('.u-over').hover({ position: { x: 1, y: 1 } })
      for (const [label, amount] of [['호출', callsAtStart], ['실패', failuresAtStart]]) {
        const value = chart.locator('.u-legend .u-series').filter({ hasText: label }).locator('.u-value')
        const expected = legendValueText(amount, undefined)
        await value.filter({ hasText: new RegExp(`^${expected}$`) }).waitFor({ timeout: 10_000 })
      }
      await page.mouse.move(0, 0)
    }

    async function checkSnapshot(hours) {
      // The live badge turns off on selection, before the new query has to arrive.
      if (!snapshots.has(hours)) {
        await once(events, `snapshot-${hours}`, { signal: AbortSignal.timeout(20_000) })
      }
      const snapshot = snapshots.get(hours)
      snapshots.delete(hours)
      const point = snapshot.buckets[0]
      await waitForMetrics(snapshot.total.callCount, point.callCount, point.failureCount)
    }

    async function sendFrame(response, sample) {
      if (active.size !== 1 || !active.has(response)) throw new Error('unexpected metrics stream ownership')
      response.write(`data: ${JSON.stringify(sample)}\r\r`)
      await badge(true).waitFor({ timeout: 20_000 })
      const point = sample.buckets[0]
      await waitForMetrics(sample.total.call_count, point.call_count, point.failure_count)
    }

    async function initialRead() {
      await badge(false).waitFor({ timeout: 20_000 })
      await checkSnapshot(24)
      if (active.size === 0) await once(events, 'connected', { signal: AbortSignal.timeout(20_000) })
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
    await badge(true).waitFor()

    async function pickSnapshot(days) {
      const sinceHours = days * 24
      const label = `${days}d`
      const after = requests.length
      const timeWindow = panel.getByTestId('period-switch')
      await timeWindow.getByRole('radio', { name: `${days}일`, exact: true }).click()
      await badge(false).waitFor({ timeout: 20_000 })
      await checkSnapshot(sinceHours)
      if (active.has(metricStream)) await once(metricStream, 'close', { signal: AbortSignal.timeout(10_000) })
      check(active.size === 0, 'a daily snapshot retained an active metrics stream')
      check(sawRequest('snapshot', sinceHours, 'day', after), `${label} chart did not request a daily snapshot in Asia/Seoul`)
      check(!requests.slice(after).some(request => request.transport === 'stream'), `${label} chart opened a live stream`)
      await shot(`tool-series-${label}`)
    }

    await pickSnapshot(7)
    await pickSnapshot(30)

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
    const closed = new Promise(resolve => streamServer.close(resolve))
    streamServer.closeAllConnections()
    await closed
  }

  if (failures.length > 0) throw new Error(failures.join('\n'))
}
