// Exercise the rendered input meter in the production dashboard. Only
// synthetic prompts and token counts travel through this isolated context.
import assert from 'node:assert/strict'
import { createHash } from 'node:crypto'
import { keeperPath } from '../src/routes/paths.ts'
import { measuredTurns } from '../src/test-support/keeper-prompt-turns.ts'

const keeper = 'dawn'
const turns = measuredTurns(keeper)
const captures = turns.entries.map(({ record }) => {
  const { trace_id, turn_ref, absolute_turn, ts } = record
  const latest = absolute_turn === 7
  const text = latest ? '다음 관측은 동쪽 능선에서 시작합니다.' : '관측 기록을 정리합니다.'
  const bytes = Buffer.byteLength(text)
  const block = {
    id: latest ? 'memory_os_recall' : 'dynamic_context', destination: 'extra_context',
    bytes, sha256: createHash('sha256').update(text).digest('hex'),
  }
  const identity = { trace_id, turn_ref, absolute_turn, captured_at: ts - 1 }
  return {
    index: {
      ...identity, block_count: 1, total_block_bytes: bytes, blocks: [block],
      assembled_bytes: bytes, has_assembled: true, system_prompt_bytes: 0, has_system_prompt: false,
    },
    body: {
      ...identity, keeper, schema: 'masc.prompt-capture.v1', blocks: [{ ...block, text }],
      assembled: text, assembled_bytes: bytes, system_prompt: null, system_prompt_partition: null,
      client_cache: latest ? {
        state: 'measured', scope: 'conversation_delta', runtime_id: record.runtime_profile,
        input_tokens: 3_077_585, cache_read_input_tokens: 3_049_233,
      } : { state: 'unresolved', reason: 'baseline_missing' },
    },
  }
})

export async function checkKeeperPrompt({ page, origin, size, capture }) {
  const base = '/api/v1/keepers/' + keeper + '/'
  await page.route(url => url.origin === origin && url.pathname.startsWith(base), route => {
    const url = new URL(route.request().url())
    switch (url.pathname.slice(base.length)) {
      case 'turn-records': return route.fulfill({ json: turns })
      case 'prompt-captures': return route.fulfill({ json: {
        schema: 'masc.prompt-capture-index.v1', keeper, count: captures.length, skipped_rows: 0,
        entries: captures.map(item => item.index),
      } })
      case 'prompt-capture': {
        const hit = captures.find(item => item.body.turn_ref === url.searchParams.get('turn_ref'))
        return hit ? route.fulfill({ json: hit.body }) : route.fulfill({ status: 404, json: {} })
      }
      case 'provider-input': return route.fulfill({ status: 404, json: { error: 'No provider snapshot' } })
      default: return route.fallback()
    }
  })
  await page.goto(origin + '/dashboard/#' + keeperPath(keeper, 'prompt'))
  const panel = page.getByTestId('keeper-cache-panel')
  const meter = panel.getByRole('meter')
  const delta = panel.locator('data')
  await delta.waitFor()
  await panel.scrollIntoViewIfNeeded()
  const geometry = await meter.evaluate(el => ({
    read: el.querySelector('rect').getBoundingClientRect().width,
    input: el.getBoundingClientRect().width,
    readTokens: el.querySelector('rect').getBBox().width,
    inputTokens: el.viewBox.baseVal.width,
    clipped: el.closest('.kpt-ctx-box').scrollWidth > el.closest('.kpt-ctx-box').clientWidth,
  }))
  assert(geometry.read > 0 && geometry.read < geometry.input && !geometry.clipped)
  assert.equal(geometry.readTokens, 186_601)
  assert.equal(geometry.inputTokens, 187_087)
  assert.equal(Math.round(Number(await delta.getAttribute('value')) * 3077585 / 100), 3049233)
  await capture(page, size + '-keeper-prompt-cache')
  const older = page.locator('button[data-turn-ref="trace-one#6"]')
  if (size === 'phone') await older.tap()
  else await page.getByTestId('keeper-prompt-timeline').press('ArrowRight')
  await panel.locator('[role="meter"][aria-valuenow="0"]').waitFor()
  await panel.getByRole('note').waitFor()
  assert.equal(await delta.count(), 0)
  await panel.scrollIntoViewIfNeeded()
  await capture(page, size + '-keeper-prompt-zero-read')
  await page.getByTestId('keeper-prompt-block').locator('summary').click()
  assert.equal(await page.getByTestId('keeper-prompt-block').locator('pre').innerText(), captures[1].body.assembled)
}
