import assert from 'node:assert/strict'
import { graphqlOperation } from '../src/test-support/graphql-request.ts'
import { toolCallsData, toolCallsRead } from '../src/test-support/tool-calls-graphql.ts'
import { keeperMemoryInternalsFromLegacy, KEEPER_MEMORY_INTERNALS_GQL_OP } from '../src/test-support/keeper-memory-graphql.ts'

const keeper = 'dawn'
const trace = 'trace-dawn'
const root = `/api/v1/keepers/${keeper}/`
const current = { snapshot_id: `${trace}.json`, message_count: 84, created_at: 1, latest_preview: null }
const inventory = {
  keeper, trace_id: trace, current, current_status: 'available', current_error: null,
  history: [{ ...current, snapshot_id: 'agent-core-snapshot-1000000000000.json' }], history_errors: [],
}
const preview = {
  schema: 'masc.keeper_checkpoint_purge.v1', ok: true, action: 'preview_purge', keeper, trace_id: trace,
  applied: false, backup_path: null, warnings: [], history_count: 2,
  report: {
    messages_before: 84, messages_after: 80, messages_dropped_at_structural_break: 4,
    bytes_before: 90250, bytes_after: 44942, bytes_removed: 45308,
    reasoning_blocks_stripped: 3, tool_results_cleared: 6,
  },
}

const empty = { keeper, count: 0, skipped_rows: 0, entries: [] }
const reads = new Map([
  ['checkpoints', inventory],
  ['prompt-captures', { ...empty, schema: 'masc.prompt-capture-index.v1' }],
  ['raw-traces', { turns: [] }],
  ['turn-records', {
    ...empty, source: 'turn_record', producer: 'keeper_agent_run.run_turn|keeper_turn_record_writer',
    durable_store: `.masc/keepers/${keeper}/turn-records`,
    dashboard_surface: '/api/v1/keepers/:name/turn-records', freshness_slo_s: 300,
    live_turn_in_progress: false, live_turn_started_at_unix: null, live_turn_last_progress_at_unix: null,
    latest_ts_unix: null, latest_ts_iso: null, latest_age_s: null, health: 'empty', stale_reason: 'no_entries',
    memory_os: {
      keeper, snapshot_store: `.masc/keepers/${keeper}.memory-current.json`, recall_enabled: true,
      revision: 0, updated_at: null, update_source: null, read_errors: [],
      facts: { shown: 0, current: 0, items: [] },
      change: { added: [], removed: [], retained: 0, invalidated: [] },
    },
  }],
])

// Simulate a complete stop between previews, followed by a new archive
// entry before the operator confirms. No request reaches a live Keeper.
export async function inspectCheckpointCleanup(page, mobile, capture) {
  const origin = new URL(page.url()).origin
  const actions = []
  const id = 'a'.repeat(64)
  const target = url => url.origin === origin &&
    (url.pathname === '/graphql' || url.pathname.startsWith(root))
  const handle = async route => {
    const request = route.request()
    const url = new URL(request.url())
    if (url.pathname === '/graphql') {
      const calls = toolCallsRead(request.url(), { body: request.postData() })
      if (calls) return route.fulfill({ json: { data: toolCallsData(calls) } })
      if (graphqlOperation(request.url(), { body: request.postData() }) !== KEEPER_MEMORY_INTERNALS_GQL_OP) {
        return route.fallback()
      }
      return route.fulfill({ json: keeperMemoryInternalsFromLegacy({}, keeper) })
    }
    const path = url.pathname.slice(root.length)
    if (request.method() === 'GET' && reads.has(path)) return route.fulfill({ json: reads.get(path) })
    if (path !== 'checkpoints' || request.method() !== 'POST') return route.fallback()
    const body = request.postDataJSON()
    actions.push(body)
    if (body.action !== 'preview_purge') {
      return route.fulfill({ status: 409, json: { ok: false, error: 'checkpoint history changed' } })
    }
    const stopped = actions.length > 1
    return route.fulfill({ json: { ...preview, preview_id: stopped ? id : null, apply_allowed: stopped } })
  }
  await page.route(target, handle)
  try {
    if (mobile) {
      await page.getByTestId('chat-display-menu').tap()
      await page.getByRole('menuitem', { name: '디버그 열기' }).tap()
    } else {
      await page.getByRole('button', { name: /Debug 열기/ }).click()
    }
    const panel = page.locator('.kp-companion[data-companion-tab]')
    await panel.getByRole('tab', { name: '컨텍스트' }).click()
    const card = panel.locator('.kp-checkpoint-card')
    const button = name => card.getByRole('button', { name, exact: true })
    await button('정리 미리보기').click()
    await card.getByText(/Keeper를 완전히 멈추고/).waitFor()
    const apply = button('백업 후 청소')
    assert.equal(await apply.count(), 0)
    await button('다시 미리보기').click()
    const input = card.getByRole('textbox', { name: /정리할 Keeper 이름/ })
    await input.fill('mist')
    assert.ok(await apply.isDisabled())
    await input.fill(keeper)
    assert.ok(await apply.isEnabled())
    await card.evaluate(el => el.scrollIntoView({ block: 'center', behavior: 'instant' }))
    await apply.scrollIntoViewIfNeeded()
    await capture()
    const reachable = await apply.evaluate(el => {
      const rect = el.getBoundingClientRect()
      return document.elementFromPoint(rect.left + rect.width / 2, rect.top + rect.height / 2) === el
    })
    assert.ok(reachable, 'The cleanup button must be reachable')
    assert.ok(await card.evaluate(el => el.scrollWidth <= el.clientWidth), 'Keep the preview inside the card')
    if (mobile) await apply.tap()
    else await apply.click()
    await card.getByRole('alert').filter({ hasText: '현재 상태에서는 정리할 수 없습니다' }).waitFor()
    assert.equal(await apply.count(), 0)
    assert.deepEqual(actions, [
      { action: 'preview_purge' }, { action: 'preview_purge' },
      { action: 'apply_previewed_purge', preview_id: id },
    ])
    await panel.locator('.kp-companion-head').getByRole('button', { name: '닫기' }).click()
    await panel.waitFor({ state: 'detached' })
  } finally {
    await page.unroute(target, handle)
  }
}
