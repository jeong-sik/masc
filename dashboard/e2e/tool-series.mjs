// Draws Runtime → Tools in Chromium against a stubbed server. Tools opens a 24h
// stream after the Observer connection admits it, and reads 7d/30d snapshots.
// The synthetic metrics use a fixed clock so screenshot data is repeatable.
// TOOL_SERIES_RECORDED_JSON can supply the 24h payload in place of synthetic data.
import { chromium } from 'playwright'
import { readFileSync } from 'node:fs'
import { createServer } from 'node:http'

const appUrl = process.env.TOOL_SERIES_APP_URL
if (!appUrl) throw new Error('TOOL_SERIES_APP_URL is required')
const artifactDir = process.env.TOOL_SERIES_ARTIFACT_DIR ?? '/tmp'
const recordedPath = process.env.TOOL_SERIES_RECORDED_JSON
const recorded = recordedPath ? JSON.parse(readFileSync(recordedPath, 'utf8')) : null

const SECONDS_PER_HOUR = 3600
const SECONDS_PER_DAY = 24 * SECONDS_PER_HOUR
const SEOUL_OFFSET_MIN = 540
// 2026-11-06T13:30:00Z. A cut-short bucket sits at each end of an hourly window on purpose.
const NOW = 1_793_971_800

// `longShare` of a tool's calls ran at least LONG_CALL_MS, and such a call took about `longMs`. Only Execute
// waits on a command that long, so the other tools never have a long call. Every call has a stored
// result size of about `resultBytes`.
const LONG_CALL_MS = 60_000
const TOOLS = [
  { name: 'tool_execute', publicNames: ['Execute'], perHour: 140, failShare: 0.04, p50: 380, p95: 5200, maxMs: 41_000, longShare: 0.015, longMs: 140_000, resultBytes: 2_400 },
  { name: 'keeper_broadcast', publicNames: ['keeper_broadcast'], perHour: 36, failShare: 0.01, p50: 40, p95: 190, maxMs: 900, longShare: 0, longMs: 0, resultBytes: 180 },
  { name: 'keeper_artifact_read', publicNames: ['keeper_artifact_read'], perHour: 9, failShare: 0.07, p50: 14, p95: 55, maxMs: 210, longShare: 0, longMs: 0, resultBytes: 5_200 },
  { name: 'masc_board_list', publicNames: ['masc_board_list'], perHour: 22, failShare: 0, p50: 85, p95: 410, maxMs: 1_300, longShare: 0, longMs: 0, resultBytes: 3_100 },
]
const QUIET_BUCKET_FROM_END = 7
// How a bucket's failed calls split over the classes the server records (`Tool_result.tool_failure_class`).
// What the shares leave over has no recorded class, as a failure stored before classes were kept.
const FAILURE_CLASS_SHARES = {
  dependency_unavailable: 0.25,
  policy_rejection: 0.15,
  runtime_failure: 0.4,
  workflow_rejection: 0.1,
  operator_cancelled: 0,
}
const FAILURE_CLASSES = Object.keys(FAILURE_CLASS_SHARES)

// The observer instance the stub admits. The keepalive interval and the idle deadline are the
// server's own (lib/server/server_mcp_transport_http_headers.ml: `sse_ping_interval_s`,
// `observer_idle_timeout_ms`).
const OBSERVER_INSTANCE = 'tool-series-e2e'
const SSE_PING_INTERVAL_MS = 30_000
const OBSERVER_IDLE_TIMEOUT_MS = 3 * SSE_PING_INTERVAL_MS
const EXECUTION_SNAPSHOT = {
  execution_publication_epoch: 'tool-series-e2e',
  execution_publication_generation: 1,
  status: { workspace_root: '/fixture/tool-series', project: 'tool-series-e2e' },
  observer_instance_id: OBSERVER_INSTANCE,
  projection_diagnostics: { read_completeness: 'complete', read_error: null },
}

const json = (route, body, status = 200) =>
  route.fulfill({ status, contentType: 'application/json', body: JSON.stringify(body) })

/** A repeatable value in [0, 1) for a bucket, so the drawn line has a shape but never changes. */
function wobble(index, salt) {
  const x = Math.sin(index * 12.9898 + salt * 78.233) * 43758.5453
  return x - Math.floor(x)
}

function bucketStarts(sinceHours, bucket, utcOffsetMin) {
  const since = NOW - sinceHours * SECONDS_PER_HOUR
  const length = bucket === 'hour' ? SECONDS_PER_HOUR : SECONDS_PER_DAY
  const shift = bucket === 'hour' ? 0 : utcOffsetMin * 60
  const first = Math.floor((since + shift) / length) * length - shift
  const starts = []
  for (let start = first; start < NOW; start += length) starts.push(start)
  return { since, length, starts }
}

/** The class counts of `failures` failed calls and the count left with no class; together they are `failures`. */
function failureClassesOf(failures) {
  const failure_classes = Object.fromEntries(
    FAILURE_CLASSES.map(name => [name, Math.floor(failures * FAILURE_CLASS_SHARES[name])]),
  )
  const classified = FAILURE_CLASSES.reduce((sum, name) => sum + failure_classes[name], 0)
  return { failure_classes, failure_unclassified_count: failures - classified }
}

function statOf(tool, index, factor, quiet) {
  if (quiet) {
    return {
      call_count: 0, failure_count: 0, ...failureClassesOf(0), deferred_count: 0, total_ms: 0, p50_ms: null,
      p95_ms: null, max_ms: null, long_count: 0, long_total_ms: 0, result_observed_count: 0, result_bytes_total: 0,
      result_bytes_max: null,
    }
  }
  const calls = Math.round(tool.perHour * factor * (0.45 + 1.1 * wobble(index, tool.perHour)))
  const failures = Math.round(calls * tool.failShare * (0.5 + wobble(index, tool.p50)))
  const p50 = Math.round(tool.p50 * (0.7 + 0.7 * wobble(index, 3)))
  const p95 = Math.round(tool.p95 * (0.6 + 0.9 * wobble(index, 5)))
  const longCalls = Math.round(calls * tool.longShare * (0.3 + 1.4 * wobble(index, tool.maxMs)))
  const longTime = Math.round(longCalls * tool.longMs * (0.8 + 0.4 * wobble(index, 11)))
  return {
    call_count: calls,
    failure_count: failures,
    ...failureClassesOf(failures),
    deferred_count: 0,
    total_ms: Math.round(calls * p50 * 1.6) + longTime,
    p50_ms: p50,
    p95_ms: p95,
    max_ms: longCalls > 0
      ? Math.round(tool.longMs * (1 + wobble(index, 9)))
      : Math.round(tool.maxMs * (0.5 + wobble(index, 9))),
    long_count: longCalls,
    long_total_ms: longTime,
    result_observed_count: calls,
    result_bytes_total: Math.round(calls * tool.resultBytes * (0.6 + 0.8 * wobble(index, 13))),
    result_bytes_max: Math.round(tool.resultBytes * (2 + wobble(index, 17))),
  }
}

function sumStats(rows) {
  const calls = rows.reduce((sum, row) => sum + row.call_count, 0)
  const observed = rows.filter(row => row.call_count > 0)
  const sized = rows.filter(row => row.result_bytes_max !== null)
  const mean = key => (observed.length === 0 ? null : Math.round(observed.reduce((sum, row) => sum + row[key], 0) / observed.length))
  return {
    call_count: calls,
    failure_count: rows.reduce((sum, row) => sum + row.failure_count, 0),
    failure_classes: Object.fromEntries(
      FAILURE_CLASSES.map(name => [name, rows.reduce((sum, row) => sum + row.failure_classes[name], 0)]),
    ),
    failure_unclassified_count: rows.reduce((sum, row) => sum + row.failure_unclassified_count, 0),
    deferred_count: 0,
    total_ms: rows.reduce((sum, row) => sum + row.total_ms, 0),
    p50_ms: mean('p50_ms'),
    p95_ms: mean('p95_ms'),
    max_ms: observed.length === 0 ? null : Math.max(...observed.map(row => row.max_ms)),
    long_count: rows.reduce((sum, row) => sum + row.long_count, 0),
    long_total_ms: rows.reduce((sum, row) => sum + row.long_total_ms, 0),
    result_observed_count: rows.reduce((sum, row) => sum + row.result_observed_count, 0),
    result_bytes_total: rows.reduce((sum, row) => sum + row.result_bytes_total, 0),
    result_bytes_max: sized.length === 0 ? null : Math.max(...sized.map(row => row.result_bytes_max)),
  }
}

function synthesize(query, transport) {
  const sinceHours = Number(query.get('since_hours'))
  const bucket = query.get('bucket')
  const utcOffsetMin = Number(query.get('utc_offset_min'))
  const tool = query.get('tool')
  const picked = tool === null ? TOOLS : TOOLS.filter(entry => entry.name === tool)
  const { since, length, starts } = bucketStarts(sinceHours, bucket, utcOffsetMin)
  const factor = bucket === 'hour' ? 1 : 24
  // Give the stream different totals so its chart cannot pass using the snapshot.
  const phase = transport === 'stream' ? 1 : 0
  const quietAt = starts.length - 1 - (bucket === 'hour' ? QUIET_BUCKET_FROM_END : 3)
  const perTool = picked.map(entry => ({
    entry,
    rows: starts.map((_, index) => statOf(entry, index + phase, factor, index === quietAt)),
  }))
  const buckets = starts.map((start, index) => ({ start, ...sumStats(perTool.map(item => item.rows[index])) }))
  const total = sumStats(buckets)
  return {
    generated_at: NOW,
    window: { since, until: NOW, bucket, bucket_seconds: length, utc_offset_min: utcOffsetMin },
    tool,
    long_call_ms: LONG_CALL_MS,
    total,
    buckets,
    top_by_time: perTool
      .map(item => ({ name: item.entry.name, public_names: item.entry.publicNames, ...sumStats(item.rows) }))
      .sort((a, b) => b.total_ms - a.total_ms),
    // The stub records no caller, so every call counts as one with no recorded caller.
    by_caller: [],
    caller_unobserved_count: total.call_count,
  }
}

const requests = []
function answer(query, transport) {
  requests.push({ transport, ...Object.fromEntries(query) })
  if (recorded !== null && query.get('tool') === null && query.get('since_hours') === '24') return recorded
  return synthesize(query, transport)
}

// The two event streams. Route handlers cannot keep a response open, so the page's requests for
// them are passed on to this loopback server, which writes each frame and holds the stream until
// the page closes it.
function openEventStream(response, headers) {
  response.writeHead(200, {
    'content-type': 'text/event-stream',
    'cache-control': 'no-cache',
    'x-masc-sse-instance-id': OBSERVER_INSTANCE,
    'x-masc-sse-idle-timeout-ms': String(OBSERVER_IDLE_TIMEOUT_MS),
    ...headers,
  })
  response.flushHeaders()
  const keepalive = setInterval(() => response.write(': keepalive\n\n'), SSE_PING_INTERVAL_MS)
  response.on('close', () => clearInterval(keepalive))
}
let metricStream
const streamServer = createServer((request, response) => {
  const url = new URL(request.url, 'http://stream-server')
  if (url.pathname === '/mcp' && url.searchParams.get('sse_kind') === 'observer') {
    openEventStream(response, { 'x-masc-sse-replay': 'fresh' })
  } else if (url.pathname === '/api/v1/tool-metrics/series/stream') {
    if (request.headers['x-masc-sse-instance-id'] !== OBSERVER_INSTANCE) {
      response.writeHead(409).end()
      return
    }
    openEventStream(response, {})
    metricStream = response
    response.write(`data: ${JSON.stringify(answer(url.searchParams, 'stream'))}\n\n`)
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
    account_mode: 'Single_user',
    auth_methods: { dev_token: true },
  }))
  await page.route('**/api/v1/dashboard/dev-token', route => json(route, {
    token: 'fixture-worker-token', actor: 'dashboard', role: 'worker',
  }))
  await page.route(url => url.pathname === '/api/v1/dashboard/shell', route => json(route, {
    auth: { enabled: true, require_token: true, token_valid: true, effective_role: 'worker', effective_admin: false },
  }))
  await page.route('**/api/v1/dashboard/tools', route => json(route, { tools: [] }))
  await page.route(url => url.pathname === '/mcp' && url.searchParams.get('sse_kind') === 'observer', toStreamServer)
  await page.route(url => url.pathname === '/api/v1/dashboard/execution', route => json(route, EXECUTION_SNAPSHOT))
  await page.route(url => url.pathname === '/api/v1/tool-metrics/series', route => {
    const query = new URL(route.request().url()).searchParams
    return json(route, answer(query, 'snapshot'))
  })
  await page.route(url => url.pathname === '/api/v1/tool-metrics/series/stream', toStreamServer)

  const toolsHash = '#/runtime/tools'
  await page.goto(`${appUrl}${toolsHash}`)
  const chart = page.getByRole('region', { name: '도구 호출 & 실패 시계열' })
  const canvas = chart.locator('canvas')
  const badge = page.getByTestId('tools-stream-badge')
  const shot = name => chart.screenshot({ path: `${artifactDir}/${name}.png` })

  function requestFor(sinceHours, bucket) {
    return new URLSearchParams({
      since_hours: String(sinceHours), bucket, utc_offset_min: String(SEOUL_OFFSET_MIN),
    })
  }

  function sawRequest(transport, sinceHours, bucket, after = 0) {
    return requests.slice(after).some(request =>
      request.transport === transport
      && request.since_hours === String(sinceHours)
      && request.bucket === bucket
      && request.utc_offset_min === String(SEOUL_OFFSET_MIN))
  }

  async function waitForMetrics(data) {
    await chart.getByText(new RegExp(`실패 ${data.total.failure_count} · p95`)).waitFor({ timeout: 20_000 })
    await canvas.waitFor({ timeout: 20_000 })
  }

  const liveMetrics = recorded ?? synthesize(requestFor(24, 'hour'), 'stream')
  await badge.filter({ hasText: 'LIVE SSE (tool-metrics)' }).waitFor({ timeout: 20_000 })
  await waitForMetrics(liveMetrics)
  check(sawRequest('snapshot', 24, 'hour'), '24h chart did not request the hourly snapshot in Asia/Seoul')
  check(sawRequest('stream', 24, 'hour'), '24h chart did not attach its hourly stream to the Observer')
  await shot('tool-series-24h')

  // Deliver a second sample over the same open response. The number must change and the badge stay live without another request or time-window selection.
  const hourly = requestFor(24, 'hour')
  const nextSample = ['snapshot', 'stream'].map(kind => synthesize(hourly, kind))
    .find(sample => sample.total.failure_count !== liveMetrics.total.failure_count)
  if (!nextSample) throw new Error('the live update fixture needs distinct failure counts')
  const beforeUpdate = requests.length
  metricStream.write(`data: ${JSON.stringify(nextSample)}\r\r`)
  await waitForMetrics(nextSample)
  check(requests.length === beforeUpdate, 'a second live frame triggered another metrics request')
  await badge.filter({ hasText: 'LIVE SSE (tool-metrics)' }).waitFor()

  async function pickSnapshot(label, sinceHours) {
    const after = requests.length
    const timeWindow = page.getByRole('group', { name: '시간 창 선택' })
    await timeWindow.getByRole('button', { name: label, exact: true }).click()
    await badge.filter({ hasText: `SNAPSHOT (${label})` }).waitFor({ timeout: 20_000 })
    await waitForMetrics(synthesize(requestFor(sinceHours, 'day'), 'snapshot'))
    check(sawRequest('snapshot', sinceHours, 'day', after), `${label} chart did not request a daily snapshot in Asia/Seoul`)
    check(!requests.slice(after).some(request => request.transport === 'stream'), `${label} chart opened a live stream`)
    await shot(`tool-series-${label}`)
  }

  await pickSnapshot('7d', 168)
  await pickSnapshot('30d', 720)

  await page.goto(`${appUrl}?theme=light&win=24h${toolsHash}`)
  await waitForMetrics(liveMetrics)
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
  console.error(`FAIL ${error}`)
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
