import assert from 'node:assert/strict'
import { entityPath, ROUTE } from '../src/routes/paths.ts'

// A browser fixture, never a live SSH connection. The independent GraphQL
// fleet is empty here, so this request must not depend on a declared binding.
export async function checkFirecracker({ page, size, capture, choose }) {
  const now = Math.floor(Date.now() / 1000)
  const at = now - now % 3600
  const MiB = 2 ** 20
  const source = 'a'.repeat(40) + '/clean'
  const profile = { max_cpus: 2, max_memory_mib: 1536, guest_cpus: 1, guest_memory_mib: 768 }
  const capacity = { ...profile, available_cpus: 0, available_memory_mib: 0, reserved_cpus: 1,
    reserved_memory_mib: 768, starting: 0, busy: 1, idle: 0, releasing: 0, unconfirmed: 0,
    queued_jobs: 1, running_jobs: 0, releasing_jobs: 0, stopping: false }
  const history = { since: at - 100 * 3600, interrupted: null, as_of: now,
    hours: Array.from({ length: 36 }, (_, i) => ({
      at: at - (36 - i) * 3600, boots: i % 3, requests: i + 1, probes: 1, wait_ms: (i + 1) * 56,
      busy_ms: 50000 * (i % 7), idle_ms: 40000 * (i % 5),
    })) }
  const guest = { keeper: 'researcher', generation: 'd'.repeat(32), id: 'vm-research', state: 'running',
    cpus: 1, memory: 768 * MiB, age_sec: 120, cpu_cores: 0.42, rss_bytes: 131 * MiB, users: 1,
    requests: [{ task_id: 'task-91', goal_ids: ['goal-11'], at: now - 3, tool: 'Read', turn_kind: 'autonomous' }] }
  const usage = { ...profile, guests: [guest], worker_hash: 'b'.repeat(64), worker_current: true,
    idle_sec: 30, shim_source: source, scheduler: { capacity, history },
    cpu_percent: 31, memory_total: 3020 * MiB, memory_available: 1940 * MiB,
    disk_total: 15000 * MiB, disk_available: 12470 * MiB }
  const worker = { state: 'running', name: 'masc-fc-scenario', local_shim: true, cpus: 2,
    memory: 3072 * MiB, disk: 16384 * MiB, usage, linked: [] }
  const data = { worker, selection: 'default', endpoint: 'masc-firecracker', revision: 'example', source,
    server_started_at: now - 500, server_pid: 78, operation: null, refreshing: false, observed_at: now }
  let writes = 0
  await page.route(url => url.pathname === '/api/v1/infra/sandboxes/workspace-pool', route => {
    if (route.request().method() !== 'GET') {
      writes++
      return route.abort()
    }
    return route.fulfill({ json: { schema_version: 1, data } })
  })
  await page.evaluate(path => { location.hash = path }, ROUTE.infraSandboxes)
  const consoleView = page.locator('.fc-console')
  const task = consoleView.getByRole('link', { name: 'task-91' })
  await task.waitFor()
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
  // No live actions. Simulate a later GET from a different package.
  data.worker.usage = { ...usage, worker_current: false, guests: [], scheduler: null }
  await consoleView.getByRole('button', { name: '상태 확인', exact: true }).click()
  await consoleView.getByRole('button', { name: '워커 서비스와 게스트 업데이트', exact: true }).click()
  const review = consoleView.getByRole('group', { name: '적용 내용 확인' })
  await measure(review, 'review')
  await review.getByRole('button', { name: '취소' }).click()
  await review.waitFor({ state: 'detached' })
  assert.equal(writes, 0)
}
