import assert from 'node:assert/strict'
import { fullyVisible, resizeDashboard } from './theme-inspection.mjs'
import { observerHeaders } from '../fixtures/observer/headers.ts'
import { entityPath, keeperPath, ROUTE } from '../src/routes/paths.ts'
import { graphqlOperation, parseGraphqlRequest } from '../src/test-support/graphql-request.ts'
import { toolCallsData, toolCallsRead } from '../src/test-support/tool-calls-graphql.ts'
import {
  isKeeperSandboxGqlUrl, isSandboxesFleetGqlUrl, keeperSandboxFoundGqlBody, sandboxesFleetFromLegacy,
} from '../src/test-support/sandboxes-graphql.ts'

// Confine both transports to this isolated page. The normal terminal
// renderer, keyboard events and WebSocket protocol still run in the browser.
export async function terminalFixture(page) {
  // Vite preview omits the installed dashboard's per-response style
  // protection. Exercise dynamic terminal styles with the same restrictions.
  await page.route(url => url.pathname === '/dashboard/', async route => {
    const response = await route.fetch()
    const nonce = 'd29ya3NwYWNlLXRlcm1pbmFs'
    const body = (await response.text()).replace('</head>', '<meta property="csp-nonce" nonce="' + nonce + '"></head>')
    const policy = "style-src 'self' 'nonce-" + nonce + "'; style-src-attr 'unsafe-inline'; connect-src 'self'"
    await route.fulfill({ response, body, headers: { ...response.headers(), 'content-security-policy': policy } })
  })
  const seen = { opens: [], keys: '', sizes: [], acks: 0, connections: 0, changed: false }
  await page.routeWebSocket(url => url.pathname === '/api/v1/infra/sandboxes/workspace-pool/terminal', socket => {
    seen.connections++
    socket.onMessage(frame => {
      if (typeof frame !== 'string') {
        seen.keys += frame.toString()
        socket.send('written')
        if (seen.keys === 'pwd\r') socket.send(Buffer.from('pwd\r\n/masc-work/builder\r\n$ '))
        if (seen.keys.endsWith('\x03')) socket.send(Buffer.from('^C\r\n$ '))
        return
      }
      const request = JSON.parse(frame)
      if (request.type === 'open') {
        seen.opens.push(request)
        if (seen.changed) return socket.close({ code: 4409, reason: 'changed' })
        seen.stop = code => socket.close({ code })
        socket.send('ready')
        socket.send(Buffer.from('\x1b[32mguest ready\x1b[0m\r\n$ '))
      } else if (request.type === 'resize') {
        seen.sizes.push(request)
        socket.send('written')
      } else if (request.type === 'ack') seen.acks++
    })
    socket.onClose(() => { seen.connections-- })
  })
  await page.addInitScript(() => {
    const original = window.fetch.bind(window)
    window.fetch = (input, init) => {
      const url = new URL(input instanceof Request ? input.url : String(input), location.href)
      if (url.pathname !== '/api/v1/dashboard/execute-output/builder') return original(input, init)
      const snapshot = { type: 'snapshot', lines: [
        { seq: 1, stream: 'cmd', text: 'pwd' },
        { seq: 2, stream: 'stdout', text: '/masc-work/builder' },
        { seq: 3, stream: 'stdout', text: 'workspace verified' },
      ] }
      const stream = new ReadableStream({
        start(controller) {
          controller.enqueue(new TextEncoder().encode('event: snapshot\ndata: ' + JSON.stringify(snapshot) + '\n\n'))
          init.signal.addEventListener('abort', () => controller.close(), { once: true })
        },
      })
      return Promise.resolve(new Response(stream, { headers: { 'content-type': 'text/event-stream' } }))
    }
  })
  return seen
}

async function exerciseTerminal({ page, size, capture, terminal, consoleView, data, builder }) {
  assert.equal(await consoleView.getByRole('button', { name: 'researcher VM 터미널 열기' }).count(), 0)
  const opener = consoleView.getByRole('button', { name: 'builder VM 터미널 열기' })
  await opener.click()
  const dialog = page.getByRole('dialog', { name: 'builder · VM 터미널' })
  const action = name => dialog.getByRole('button', { name, exact: true }).click()
  const picture = async label => {
    await page.evaluate(() => document.fonts.ready)
    const fits = await dialog.evaluate(el => el.clientWidth >= el.scrollWidth - 1 &&
      el.getBoundingClientRect().left >= 0 && el.getBoundingClientRect().right <= innerWidth + 1)
    assert(fits, size + ' terminal ' + label + ' overflow')
    await capture(page, 'firecracker-' + size + '-terminal-' + label)
  }
  await dialog.getByText('workspace verified').waitFor()
  assert.equal(await dialog.getByTestId('kst-host-logs-disclosure').count(), 0)
  await picture('read')
  await action('직접 입력')
  await picture('review')
  await action('취소')
  await dialog.getByText('workspace verified').waitFor()
  await action('직접 입력')
  assert.equal(terminal.connections, 0)
  assert.deepEqual(terminal.opens, [])
  await action('이 VM에서 입력 허용')
  await dialog.getByText('직접 입력 중').waitFor()
  const rows = text => dialog.locator('.xterm-rows').filter({ hasText: text }).waitFor()
  await rows('guest ready')
  const styled = await dialog.locator('.xterm-rows').evaluate(el => {
    const text = document.createTreeWalker(el, NodeFilter.SHOW_TEXT)
    const green = text.nextNode()?.parentElement
    return document.querySelector('meta[property="csp-nonce"]') && !!green &&
      getComputedStyle(green).color !== getComputedStyle(el).color
  })
  assert(styled, 'ANSI foreground must render under the installed style policy')
  // A failed measurement or a new setup confirmation must not tear down
  // the independent socket. Keep typing on the same live shell.
  const current = data.worker
  data.worker = { state: 'unavailable' }
  data.revision = 'after-check'
  const remeasure = () => page.evaluate(() => document.dispatchEvent(new Event('visibilitychange')))
  await remeasure()
  await consoleView.locator('.fc-inventory').waitFor({ state: 'detached' })
  assert(await dialog.getByText('직접 입력 중').isVisible())
  assert.equal(terminal.connections, 1)
  await page.keyboard.type('pwd')
  await action('Enter')
  await rows('/masc-work/builder')
  data.worker = current
  await remeasure()
  await opener.waitFor()
  await action('Ctrl+C')
  await rows('^C')
  await picture('shell')
  assert.deepEqual(terminal.opens, [{ type: 'open', keeper: builder.keeper, generation: builder.generation,
    revision: data.terminal_revision, worker: data.worker.name, confirmed: true }])
  assert.equal(terminal.keys, 'pwd\r\x03')
  assert(terminal.sizes[0]?.cols > 10 && terminal.sizes[0].rows > 2)
  assert(terminal.acks >= 2)
  if (size === 'phone') {
    const initial = page.viewportSize()
    await page.setViewportSize({ ...initial, height: 480 })
    await page.waitForFunction(() => {
      const group = document.querySelector('.fc-shell-keys')
      return group && group.getBoundingClientRect().bottom <= window.visualViewport.height + 1
    })
    await picture('small')
    assert(terminal.sizes.some(s => s.rows < terminal.sizes[0].rows))
    await page.setViewportSize(initial)
  }
  await page.keyboard.press('Shift+Escape')
  const finish = dialog.getByRole('button', { name: '연결 종료', exact: true })
  assert(await finish.evaluate(el => el === document.activeElement))
  await page.keyboard.press('Enter')
  await dialog.getByText('workspace verified').waitFor()
  assert.equal(terminal.keys, 'pwd\r\x03')
  assert.equal(terminal.connections, 0)
  assert.equal(terminal.opens.length, 1)
  // A delayed confirmation may race a VM change. Surface the refusal,
  // return to observation and never replay the previous shell's input.
  terminal.changed = true
  await action('직접 입력')
  await action('이 VM에서 입력 허용')
  await dialog.getByText(/대상 VM 또는 배정이 변경/).waitFor()
  await picture('changed')
  await action('출력 보기로 돌아가기')
  await dialog.getByText('workspace verified').waitFor()
  terminal.changed = false
  for (const [code, notice] of [[4503, /사용 중이던 VM 연결이 끊겼습니다/], [4410, /1시간 제한으로 연결이 끝났습니다/]]) {
    await action('직접 입력')
    await action('이 VM에서 입력 허용')
    await rows('guest ready')
    await terminal.stop(code)
    await dialog.getByText(notice).waitFor()
    await action('출력 보기로 돌아가기')
    await dialog.getByText('workspace verified').waitFor()
  }
  await action('터미널 닫기')
  await dialog.waitFor({ state: 'detached' })
  assert.equal(terminal.opens.length, 4)
  assert.equal(terminal.keys, 'pwd\r\x03')
}

/** The rest of what a Keeper's work tab reads, for one that has done nothing yet. */
async function restOfWorkTab(page, keeper, now) {
  const headers = { 'x-masc-sse-instance-id': observerHeaders['x-masc-sse-instance-id'] }
  const reads = {
    [`/api/v1/keepers/${keeper}/forks`]: {
      schema: 'masc.keeper-forks.dashboard.v2', keeper, view: 'recent', journal: 'absent',
      outstanding: { total: 0, awaiting_snapshot: 0, waiting: 0, occupied: 0, awaiting_handoff: 0, held_destinations: 0 },
      sampled_at: now, first_waiting_at: null, turn_log: 'not_needed', rows: [], next_before: null,
    },
    [`/api/v1/keepers/${keeper}/operator-note`]: { keeper, pending: true, note: {
      text: '빌드 결과를 먼저 알려 주세요.', created_by: 'example', created_at: now, consumed_at: null, consumed_turn: null,
    } },
    [`/api/v1/keepers/${keeper}/tool-stats`]: { keeper, window_hours: 24, tools: [] },
  }
  await page.route(url => url.pathname in reads, route =>
    route.fulfill({ headers, json: reads[new URL(route.request().url()).pathname] }))
  await page.route(url => url.pathname === '/api/v1/dashboard/execute-output/' + keeper, route =>
    route.fulfill({ contentType: 'text/event-stream', body: `data: ${JSON.stringify({ type: 'no_task', keeper })}\n\n` }))
  await page.route(url => toolCallsRead(url.href)?.keeper === keeper, route =>
    route.fulfill({ headers, json: { data: toolCallsData(toolCallsRead(route.request().url())) } }))
  await page.route(url => graphqlOperation(url.href) === 'KeeperLinkedTasksApiQuery', route =>
    route.fulfill({ headers, json: { data: { tasks: {
      __typename: 'TasksSnapshot', currentTasks: [],
      backlog: { todo: 0, claimed: 0, inProgress: 0, awaitingVerification: 0, done: 0, cancelled: 0 },
    } } } }))
}

// Only builder has a declared binding. Researcher's request lineage still
// needs to be visible when the independent fleet has no matching Keeper.
export async function checkFirecracker({ page, size, capture, choose, terminal }) {
  const now = Math.floor(Date.now() / 1000)
  const at = now - now % 3600
  const MiB = 2 ** 20
  const source = 'a'.repeat(40) + '/clean'
  const profile = { max_cpus: 2, max_memory_mib: 1536, guest_cpus: 1, guest_memory_mib: 768 }
  const capacity = { ...profile, available_cpus: 0, available_memory_mib: 0, reserved_cpus: 1,
    reserved_memory_mib: 768, starting: 0, busy: 1, idle: 1, releasing: 0, unconfirmed: 0,
    workspace_queue: { waiting: 2, limit: 4 }, queued_jobs: 1, running_jobs: 0, releasing_jobs: 0, stopping: false }
  const history = { since: at - 100 * 3600, interrupted: null, as_of: now,
    hours: Array.from({ length: 36 }, (_, i) => ({
      at: at - (36 - i) * 3600, boots: i % 3, requests: i + 1, probes: 1, wait_ms: (i + 1) * 56,
      busy_ms: 50000 * (i % 7), idle_ms: 40000 * (i % 5),
    })) }
  const guest = { keeper: 'researcher', generation: 'd'.repeat(32), id: 'vm-research', state: 'running',
    cpus: 1, memory: 768 * MiB, age_sec: 120, cpu_cores: 0.42, rss_bytes: 131 * MiB, users: 1,
    requests: [{ task_id: 'task-91', goal_ids: ['goal-11'], at: now - 3, tool: 'Read', turn_kind: 'autonomous' }] }
  const builder = { ...guest, keeper: 'builder', id: 'vm-builder', generation: 'e'.repeat(32),
    users: 0, idle_left_sec: 28, cpu_cores: 0, requests: [], operator_console: true }
  const usage = { ...profile, guests: [guest, builder], worker_hash: 'b'.repeat(64), worker_current: true,
    idle_sec: 30, shim_source: source, scheduler: { capacity, history },
    cpu_percent: 31, memory_total: 3020 * MiB, memory_available: 1940 * MiB,
    disk_total: 15000 * MiB, disk_available: 12470 * MiB }
  const worker = { state: 'running', name: 'masc-fc-scenario', local_shim: true, cpus: 2,
    memory: 3072 * MiB, disk: 16384 * MiB, usage, linked: [] }
  const data = { worker, selection: 'default', endpoint: 'masc-firecracker', revision: 'example', terminal_revision: 'binding', source,
    worker_memory: { mib: 3072, linux_mib: 1024, declared: false }, internet: true,
    server_started_at: now - 500, server_pid: 78, operation: null, refreshing: false, observed_at: now }
  const writes = []
  await page.route(url => url.pathname === '/graphql', route => {
    const request = route.request()
    const { op: operation, vars } = parseGraphqlRequest(request.url(), { body: request.postData() }) ?? {}
    if (operation === 'GlobalSearchRelayQuery') {
      // The local command must remain selectable after a server search returns no matches.
      const { query, scopes, limitPerBucket } = vars
      return route.fulfill({ json: { data: { globalSearch: {
        query, scopes, limitPerBucket, totalHitCount: 0, degradedBuckets: [], unsearchedSandboxes: [],
        buckets: scopes.map(scope => ({ scope, status: 'OK', hitCount: 0, truncated: false,
          searchedRootCount: 0, unsearchedSandboxCount: 0, hits: [] })),
      } } } })
    }
    if (operation === 'DashboardShellPathsQuery') {
      return route.fulfill({ json: { data: { dashboardShell: {
        paths: { effectiveBasePath: '/gallery', effectiveMascRoot: '/gallery/.masc' },
      } } } })
    }
    if (operation !== 'SandboxesRelayFleetQuery') {
      return route.fallback()
    }
    return route.fulfill({ json: sandboxesFleetFromLegacy({
      probe_state: { kind: 'fresh', measured_at_unix: now },
      ssh_pools: [{ pool_name: data.endpoint, channel: 'FIRECRACKER_DEFAULT', host: '127.0.0.1',
        port: 2222, unix_user: 'masc-pool', remote_root: '/masc-work', max_sessions: 8,
        keeper_sessions: [{ keeper: builder.keeper }] }],
    }) })
  })
  const poolPath = '/api/v1/infra/sandboxes/workspace-pool'
  const firstRead = Promise.withResolvers()
  await page.route(url => url.pathname === poolPath, async route => {
    const request = route.request()
    if (request.method() === 'GET') {
      await firstRead.promise
      return route.fulfill({ json: { schema_version: 1, data } })
    }
    const body = request.postDataJSON()
    writes.push(body)
    if (request.method() !== 'POST' || body.action !== 'internet_off' || body.revision !== data.revision) return route.abort()
    data.operation = { action: body.action, id: body.revision, phase: 'running', started_at: now,
      finished_at: null, progress: { step: 'worker' } }
    data.revision = 'cutting'
    return route.fulfill({ json: { schema_version: 1, data: data.operation } })
  })
  const initial = page.viewportSize()
  if (size === 'phone') await resizeDashboard(page, { width: 320, height: 568 })
  const shortcut = page.getByRole('banner').getByRole('button', { name: 'VM 인터넷 · 긴급 차단으로 이동' })
  assert(await shortcut.evaluate(fullyVisible), size + ' VM internet shortcut must be reachable')
  await Promise.all([page.waitForRequest(request => new URL(request.url()).pathname === poolPath), shortcut.click()])
  const consoleView = page.locator('.fc-console')
  await consoleView.waitFor()
  firstRead.resolve()
  const task = consoleView.getByRole('link', { name: 'task-91' })
  await task.waitFor()
  const cutoff = consoleView.getByRole('button', { name: 'VM 인터넷 긴급 차단' })
  const internet = consoleView.getByRole('switch', { name: 'VM 인터넷' })
  const reachable = async () => {
    // Playwright.click would auto-scroll a buried control into view.
    assert(await cutoff.evaluate(fullyVisible), size + ' emergency control must be reachable without scrolling')
  }
  await consoleView.locator('.fc-internet-anchor:focus').waitFor()
  await reachable()
  if (size === 'phone') {
    await capture(page, 'firecracker-phone-internet-small')
    await resizeDashboard(page, initial)
    await shortcut.click()
    await consoleView.locator('.fc-internet-anchor:focus').waitFor()
    await reachable()
  }
  await capture(page, 'firecracker-' + size + '-internet')
  const queue = consoleView.getByRole('meter', { name: 'VM 배정 대기' })
  assert.deepEqual(await queue.evaluate(node => [node.value, node.max]), [2, 4])
  assert.equal(await task.getAttribute('href'), '#' + entityPath(ROUTE.workTasks, 'task-91'))
  const search = consoleView.getByRole('searchbox')
  await search.fill('goal-11')
  assert(await task.isVisible())
  await consoleView.getByRole('button', { name: 'researcher VM 상세' }).click()
  const measure = async (target, name) => {
    await target.evaluate(el => el.scrollIntoView({ block: 'center', behavior: 'instant' }))
    await page.evaluate(() => document.fonts.ready)
    const overflow = await consoleView.evaluate(el => el.scrollWidth - el.clientWidth)
    assert(overflow <= 1, size + ' Firecracker console overflow ' + overflow)
    await capture(page, 'firecracker-' + size + '-' + name)
  }
  await measure(consoleView.locator('.fc-origin'), 'request')
  const slider = consoleView.getByRole('slider')
  await consoleView.getByRole('button', { name: '7일' }).click()
  assert.equal(await slider.inputValue(), '6')
  await slider.press('ArrowLeft')
  assert.equal(await slider.inputValue(), '5')
  await choose('quiet')
  await measure(slider, 'history')
  await consoleView.getByRole('button', { name: '24시간' }).click()
  assert.equal(await slider.inputValue(), '23')
  await choose('dusk')
  await measure(consoleView.locator('.fc-budgets'), 'capacity')
  await search.fill('')
  await measure(consoleView.getByRole('button', { name: 'builder VM 터미널 열기' }), 'terminal-entry')
  await exerciseTerminal({ page, size, capture, terminal, consoleView, data, builder })
  // No live actions. Simulate a later GET from a different package.
  data.worker.usage = { ...usage, worker_current: false, guests: [], scheduler: null }
  await consoleView.getByRole('button', { name: '상태 확인', exact: true }).click()
  await consoleView.getByRole('button', { name: '워커 서비스와 게스트 업데이트', exact: true }).click()
  const review = consoleView.getByRole('group', { name: '적용 내용 확인' })
  await measure(review, 'review')
  await review.getByRole('button', { name: '취소' }).click()
  await review.waitFor({ state: 'detached' })
  // Return from deep in the same route. Neither shortcut is allowed to change the pool.
  await page.getByTestId('cmdk-trigger').click()
  await Promise.all([
    page.waitForResponse(response => graphqlOperation(response.url(), { body: response.request().postData() }) === 'GlobalSearchRelayQuery'),
    page.getByRole('combobox', { name: '명령 검색' }).fill('긴급 차단'),
  ])
  await page.locator('.ap-cmdk-loading').waitFor({ state: 'hidden' })
  await page.locator('[data-command-id="route:vm-internet"]').click()
  await page.getByRole('dialog', { name: '명령 팔레트' }).waitFor({ state: 'detached' })
  await consoleView.locator('.fc-internet-anchor:focus').waitFor()
  await reachable()
  assert.deepEqual(writes, [])
  const revision = data.revision
  await Promise.all([
    page.waitForResponse(response => response.request().method() === 'POST' && new URL(response.url()).pathname === poolPath),
    cutoff.click(),
  ])
  await consoleView.locator('[role="switch"][aria-busy="true"]').waitFor()
  assert.equal(await internet.getAttribute('aria-checked'), 'true')
  assert(await cutoff.isDisabled())
  assert.deepEqual(writes, [{ action: 'internet_off', revision }])
  data.internet = false
  data.operation = { ...data.operation, phase: 'succeeded', finished_at: now + 1 }
  await consoleView.getByRole('switch', { name: 'VM 인터넷', checked: false }).waitFor()
  assert(await cutoff.isDisabled())
  await capture(page, 'firecracker-' + size + '-cutoff')
  assert.deepEqual(writes, [{ action: 'internet_off', revision }])

  // The lists under the console, where a row changes the internet access of its Keeper.
  const vm = (keeper, backend, network_mode) => ({ keeper, backend, network_mode, guest_name: 'masc-vm-' + keeper,
    presence: 'running', guest_size: { cpus: 4, memory_mib: 6144 },
    agent_socket: { status: 'socket_present', path_basename: 'agent.sock' }, shim_parity: { status: 'matched' } })
  await page.route(url => isSandboxesFleetGqlUrl(url.href), route => route.fulfill({ json: sandboxesFleetFromLegacy({
    probe_state: { kind: 'fresh', measured_at_unix: now }, shim_parity: { status: 'matched' },
    microvm_guests: [vm('builder', 'apple_container', 'none'), vm('researcher', 'firecracker', 'policy'),
      vm('tester', 'microsandbox', 'none')],
    docker_keepers: [{ keeper: 'writer', network_mode: 'none' }, { keeper: 'reviewer', network_mode: 'inherit' }],
  }) }))
  const measurements = []
  await page.route(url => url.pathname === '/api/v1/infra/sandboxes/probe', route => {
    measurements.push(route.request().postDataJSON())
    return route.fulfill({ status: 202, json: { schema_version: 1, instance_id: 'gallery',
      generated_at_unix: now, data: { accepted: true, refresh_started: true, scope: 'all' } } })
  })
  await page.getByRole('button', { name: '전체 다시 재기', exact: true }).click()
  await page.getByTestId('sandbox-microvm').waitFor()
  assert.deepEqual(measurements, [{ scope: 'all', expected_workspace: { base_path: '/gallery', masc_root: '/gallery/.masc' } }])
  assert.equal(await page.getByText('전체 측정의 접수 여부를 확인하지 못했습니다.').count(), 0)
  for (const [table, keeper] of [['sandbox-microvm', 'builder'], ['sandbox-docker', 'writer']]) {
    const toggle = page.getByTestId(table).getByRole('switch', { name: keeper + ' 인터넷 접근' })
    await toggle.waitFor()
    await toggle.evaluate(el => el.scrollIntoView({ block: 'center', inline: 'nearest', behavior: 'instant' }))
    const overflow = await page.evaluate(() => document.documentElement.scrollWidth - innerWidth)
    assert(overflow <= 1, size + ' ' + table + ' overflow ' + overflow)
    await capture(page, 'firecracker-' + size + '-' + table)
  }
  // One is closed and one is open. A press must not move the switches beside it.
  const widths = await page.getByTestId('sandbox-docker').getByRole('switch')
    .evaluateAll(all => all.map(el => el.getBoundingClientRect().width))
  assert.equal(widths.length, 2)
  assert(Math.abs(widths[0] - widths[1]) < 1, size + ' switch widths ' + widths)

  // The same switch on the Keeper's own page, and what a workspace without a network tells there.
  const own = {
    dawn: { backend: 'microvm', guestBackend: 'apple_container', networkMode: 'INHERIT' },
    mist: { backend: 'ssh_bound', channel: 'FIRECRACKER_DEFAULT' },
  }
  for (const [keeper, sandbox] of Object.entries(own)) {
    await page.route(url => isKeeperSandboxGqlUrl(url.href, keeper), route =>
      route.fulfill({ json: keeperSandboxFoundGqlBody({ keeper, ...sandbox }) }))
    await restOfWorkTab(page, keeper, now)
    await page.evaluate(path => { location.hash = path }, keeperPath(keeper, 'work-sandbox'))
    const box = page.getByTestId('keeper-internet')
    const toggle = box.getByRole('switch', { name: keeper + ' 인터넷 접근' })
    if (sandbox.backend === 'microvm') {
      await toggle.waitFor()
      assert.equal(await toggle.getAttribute('aria-checked'), 'true')
    } else {
      await toggle.waitFor({ state: 'detached' })
      await box.waitFor()
    }
    await box.evaluate(el => el.scrollIntoView({ block: 'center', inline: 'nearest', behavior: 'instant' }))
    const overflow = await box.evaluate(el => el.scrollWidth - el.clientWidth)
    assert(overflow <= 1, size + ' ' + keeper + ' internet overflow ' + overflow)
    await capture(page, 'firecracker-' + size + '-keeper-' + sandbox.backend)
  }
}
