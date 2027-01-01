// Exercise the rendered input meter in the production dashboard. Only
// synthetic prompts and token counts travel through this isolated context.
import assert from 'node:assert/strict'
import { createHash } from 'node:crypto'
import { keeperPath } from '../src/routes/paths.ts'
import { measuredTurns } from '../src/test-support/keeper-prompt-turns.ts'
import { toolCallsRead, toolCallsData } from '../src/test-support/tool-calls-graphql.ts'
import { graphqlOperation } from '../src/test-support/graphql-request.ts'
import {
  KEEPER_MEMORY_FACTS_GQL_OP, KEEPER_MEMORY_JOURNAL_GQL_OP,
  keeperMemoryFactsFromLegacy, keeperMemoryJournalFromLegacy,
} from '../src/test-support/keeper-memory-graphql.ts'
import {
  parseProviderInputManifestGql,
  parseProviderInputPartGql,
  parseTurnTranscriptGql,
  providerInputManifestRelayData,
  providerInputManifestRelayNotFound,
  providerInputPartRelayData,
  turnTranscriptRelayData,
} from '../src/test-support/turn-diagnostics-graphql.ts'

const keeper = 'dawn'
const stationInput = { query: '센서 설치', question: '이번 관측용 센서는 어느 관측소에 설치하나요?', limit: 2 }
const stationStore = 'current_memory_snapshot'
const stationAnswer = {
  query: stationInput.query, question: stationInput.question, source: 'current',
  match_count: 2, total_candidates: 23, truncated: true,
  matches: ['새 장비는 북쪽 관측소에 배치합니다.', '센서 설치 장소는 남쪽 관측소로 정했습니다.'].map((text, i) => ({
    text, store: stationStore, memory_id: 'sha256:' + createHash('sha256').update(text).digest('hex'),
    fact_version: 'sha256:' + (i ? 'e' : 'c').repeat(64),
  })),
  judgment: {
    store: stationStore, verdict: 'conflicting', search_count: 3, considered_count: 7,
    more_hits: false, selected_count: 3,
    citations: [{ via: 'question', rank: 2, side: 'a' }, { via: 'query', rank: 1, side: 'b' }],
  },
}
const turns = measuredTurns(keeper)
const counts = (input, read, write) => ({
  input_tokens: input, cache_read_input_tokens: read, cache_creation_input_tokens: write,
})
const template = turns.entries[0].record
const measured = { state: 'measured', runtime_id: template.runtime_profile }
const readings = new Map([
  [7, { ...measured, scope: 'conversation_delta', turn_boundary: 'aligned', position: 'resumed',
    ...counts(3_077_585, 3_049_233, 0), first_request: counts(172_764, 158_783, 0) }],
  [6, { state: 'unresolved', reason: 'baseline_missing' }],
  [5, { ...measured, scope: 'request_series', request_count: 3,
    ...counts(700, 578, null), first_request: counts(100, 0, 85) }],
  [4, { ...measured, scope: 'client_turn', excluded_attempts: 2, excluded_readings: 0,
    claude_code_delivery: { mode: 'resume', compacted: true,
      blocks: [{ id: 'memory_os_recall', action: 'held' }, { id: 'dynamic_context', action: 'partial' }] },
    ...counts(988_277, 67_893, 920_378) }],
  [3, { ...measured, scope: 'client_turn', ...counts(344_110, 184_552, 0),
    acp_delivery: { mode: 'resume', blocks: [
      { id: 'memory_os_recall', action: 'whole' }, { id: 'dynamic_context', action: 'held' },
    ] } }],
  [2, { ...measured, scope: 'conversation_delta', turn_boundary: 'aligned', position: 'fresh', codex_start: 'binding_changed',
    ...counts(154_000, 76_000, 0), first_request: counts(77_000, 0, 0) }],
  [1, { ...measured, scope: 'conversation_delta', turn_boundary: 'aligned', position: 'resumed',
    ...counts(400_000, 288_000, 0), first_request: counts(200_000, 99_000, 0),
    codex_resume: { system_refresh: 'none', blocks: [
      { id: 'memory_os_recall', action: 'partial' },
      { id: 'dynamic_context', action: 'held' },
      { id: 'temporal_summary', action: 'whole' },
    ] } }],
])
for (const [turn, report] of [
  [5, counts(400, 398, 0)],
  [4, counts(51_906, 51_175, 729)],
  [3, { ...counts(173_142), input_provenance: 'agent_held_context', output_tokens: undefined }],
  [2, counts(77_000, 76_000, 0)],
  [1, counts(200_000, 189_000, 0)],
]) {
  turns.entries.push({
    diff_vs_prev: null, record: {
      ...template, ...report, absolute_turn: turn, ts: template.ts - (7 - turn),
      turn_ref: template.trace_id + '#' + turn,
    },
  })
}
turns.count = turns.entries.length

function partsOf(turn) {
  const recall = ['memory_os_recall', '풍향과 강수량을 함께 기록합니다.']
  switch (turn) {
    case 7: return [['memory_os_recall', '다음 관측은 동쪽 능선에서 시작합니다.']]
    case 6: return [['memory_os_recall', '다음 관측은 서쪽 능선에서 시작합니다.']]
    case 4: return [recall, ['dynamic_context', '관측 기록을 정리합니다.\n\n동쪽 관측소']]
    case 3: return [recall, ['dynamic_context', '관측 기록을 정리합니다.\n\n서쪽 관측소']]
    case 1: return [recall, ['dynamic_context', '서쪽 관측소'], ['temporal_summary', '오늘 저녁']]
    default: return [['dynamic_context', '관측 기록을 정리합니다.']]
  }
}

const captures = turns.entries.map(({ record }) => {
  const { trace_id, turn_ref, absolute_turn, ts } = record
  const latest = absolute_turn === 7
  const parts = partsOf(absolute_turn)
  const assembled = parts.map(([, body]) => body).join('\n\n')
  const bytes = Buffer.byteLength(assembled)
  const blocks = parts.map(([id, body]) => ({
    id, destination: absolute_turn === 2 ? 'unverified' : 'extra_context', bytes: Buffer.byteLength(body),
    sha256: createHash('sha256').update(body).digest('hex'),
  }))
  const cache = readings.get(absolute_turn)
  const identity = {
    trace_id, turn_ref, absolute_turn, captured_at: ts - 1,
    ...(cache.scope === 'request_series' ? { request_cache: cache } : { client_cache: cache }),
  }
  return {
    index: {
      ...identity,
      // Only the later body read can provide this measurement.
      ...(latest ? { client_cache: { state: 'unreadable' } } : {}),
      block_count: blocks.length, total_block_bytes: blocks.reduce((sum, b) => sum + b.bytes, 0), blocks,
      assembled_bytes: bytes, has_assembled: true, system_prompt_bytes: 0, has_system_prompt: false,
    },
    body: {
      ...identity, keeper, schema: 'masc.prompt-capture.v1',
      blocks: blocks.map((block, i) => ({ ...block, text: parts[i][1] })),
      assembled, assembled_bytes: bytes, system_prompt: null, system_prompt_partition: null,
    },
  }
})

// The previous text differs within a single block. Bytes in the shared
// Korean words are counted independently from the reported cache tokens.
function promptDiff() {
  const [after, before] = captures.map(item => item.body)
  const next = after.blocks[0]
  const prev = before.blocks[0]
  const change = {
    status: 'changed', from_bytes: prev.bytes, to_bytes: next.bytes, delta_bytes: next.bytes - prev.bytes,
    from_sha256: prev.sha256, to_sha256: next.sha256, added_lines: 1, removed_lines: 1,
    hunks: [{ old_start: 1, old_count: 1, new_start: 1, new_count: 1,
      lines: [{ kind: 'removed', old_line: 1, text: prev.text }, { kind: 'added', new_line: 1, text: next.text }],
    }],
  }
  return {
    schema: 'masc.prompt-diff.v1', keeper, from_turn_ref: before.turn_ref, to_turn_ref: after.turn_ref,
    from_captured_at: before.captured_at, to_captured_at: after.captured_at,
    summary: { from_total_bytes: prev.bytes, to_total_bytes: next.bytes, delta_bytes: change.delta_bytes,
      blocks_added: 0, blocks_removed: 0, blocks_changed: 1, blocks_unchanged: 0 },
    blocks: [{ ...change, id: next.id, from_destination: prev.destination, to_destination: next.destination }],
    system_prompt: { status: 'both_absent' },
    assembled: { ...change, common_prefix_bytes: Buffer.byteLength('다음 관측은 ') },
  }
}

// A new turn can cross the two reads. Use independent snapshots per
// viewport so completing the desktop turn cannot settle the phone's turn.
function nextTurn() {
  const record = { ...template, ...counts(139_421, 136_353, 0),
    turn_ref: 'trace-one#8', absolute_turn: 8, ts: template.ts + 2 }
  const prepared = {
    turn_ref: record.turn_ref, absolute_turn: record.absolute_turn, captured_at: record.ts - 1,
    client_cache: { state: 'unreported' },
  }
  const index = { ...captures[0].index, ...prepared }
  return {
    index,
    body: { ...captures[0].body, ...prepared },
    settled: { ...index, client_cache: {
      ...measured, scope: 'conversation_delta', turn_boundary: 'aligned', position: 'fresh',
      ...counts(668_816, 547_559, 0), first_request: counts(128_277, 18_176, 0),
    } },
    records: {
      ...turns, entries: [{ diff_vs_prev: null, record }, ...turns.entries], count: turns.count + 1,
      latest_ts_unix: record.ts, latest_ts_iso: new Date(record.ts * 1000).toISOString().replace('.000Z', 'Z'),
    },
  }
}

export async function checkKeeperPrompt({ page, origin, size, capture, notify }) {
  const base = '/api/v1/keepers/' + keeper + '/'
  const next = nextTurn()
  const entries = captures.map(item => item.index)
  let records = turns
  let nextBodyReads = 0
  let bodyReads = 0
  await page.route(url => url.origin === origin && url.pathname.startsWith(base), route => {
    const url = new URL(route.request().url())
    switch (url.pathname.slice(base.length)) {
      case 'turn-records': {
        // The records endpoint lists the requested window oldest first.
        const rows = records.entries.slice(0, Number(url.searchParams.get('limit') ?? records.count)).reverse()
        return route.fulfill({ json: { ...records, entries: rows, count: rows.length } })
      }
      case 'prompt-captures': return route.fulfill({ json: {
        schema: 'masc.prompt-capture-index.v1', keeper, count: entries.length, skipped_rows: 0, entries,
      } })
      case 'prompt-capture': {
        bodyReads++
        if (url.searchParams.get('turn_ref') === next.body.turn_ref) {
          nextBodyReads++
          return route.fulfill({ json: next.body })
        }
        const hit = captures.find(item => item.body.turn_ref === url.searchParams.get('turn_ref'))
        return hit ? route.fulfill({ json: hit.body }) : route.fulfill({ status: 404, json: {} })
      }
      case 'prompt-diff': {
        const diff = promptDiff()
        if (url.searchParams.get('from') !== diff.from_turn_ref || url.searchParams.get('to') !== diff.to_turn_ref) {
          return route.fulfill({ status: 404, json: {} })
        }
        return route.fulfill({ json: diff })
      }
      default: return route.fallback()
    }
  })
  await page.route(url => url.origin === origin && url.pathname === '/graphql', route => {
    const req = route.request()
    const pi = parseProviderInputManifestGql(req.url(), { body: req.postData() })
    if (pi && pi.keeper === keeper) {
      return route.fulfill({ json: providerInputManifestRelayNotFound(keeper, pi.turnRef, 'No provider snapshot') })
    }
    return route.fallback()
  })
  await page.goto(origin + '/dashboard/#' + keeperPath(keeper, 'prompt'))
  const panel = page.getByTestId('keeper-cache-panel')
  const meter = panel.getByRole('meter')
  const delta = panel.locator('.kpt-ctx-head data')
  const edge = async (name, input) => Math.round(
    Number(await panel.locator(`[data-request="${name}"] data`).getAttribute('value')) * input / 100,
  )
  await delta.waitFor()
  await page.getByTestId('keeper-prompt-block').waitFor()
  const timeline = page.getByTestId('keeper-prompt-timeline')
  const follow = page.getByTestId('keeper-prompt-follow')
  assert(await follow.isChecked())
  const selectionFits = () => timeline.getByRole('option', { selected: true }).evaluate(option =>
    option.offsetWidth <= option.parentElement.clientWidth && option.scrollWidth <= option.clientWidth)
  const selectionInView = async () => {
    const { inView, ...edges } = await timeline.getByRole('option', { selected: true }).evaluate(option => {
      const viewport = option.parentElement.getBoundingClientRect()
      const bounds = option.getBoundingClientRect()
      return {
        inView: Math.round(bounds.left) >= Math.floor(viewport.left) && Math.round(bounds.right) <= Math.ceil(viewport.right),
        turn: option.dataset.turnRef,
        left: bounds.left - viewport.left,
        right: viewport.right - bounds.right,
        scrollLeft: option.parentElement.scrollLeft,
      }
    })
    console.info(size, 'selected turn', edges)
    return inView
  }
  assert(await selectionFits())
  await panel.scrollIntoViewIfNeeded()
  const geometry = await meter.evaluate(el => ({
    read: el.querySelector('rect').getBoundingClientRect().width,
    input: el.getBoundingClientRect().width,
    readTokens: el.querySelector('rect').getBBox().width,
    inputTokens: el.viewBox.baseVal.width,
    clipped: el.closest('.kpt-ctx-box').scrollWidth > el.closest('.kpt-ctx-box').clientWidth,
  }))
  assert(geometry.read > 0 && geometry.read < geometry.input && !geometry.clipped)
  assert.equal(geometry.readTokens, 3_049_233)
  assert.equal(geometry.inputTokens, 3_077_585)
  assert.equal(await edge('first', 172_764), 158_783)
  assert.equal(await edge('last', 187_087), 186_601)
  assert.equal(Math.round(Number(await delta.getAttribute('value')) * 3077585 / 100), 3049233)
  await capture(page, size + '-keeper-prompt-cache')
  const older = page.locator('button[data-turn-ref="trace-one#6"]')
  if (size === 'phone') await older.tap()
  else await timeline.press('ArrowRight')
  await panel.locator('[role="meter"][aria-valuenow="0"]').waitFor()
  assert.equal(await follow.isChecked(), false)
  await panel.getByRole('note').waitFor()
  assert.equal(await delta.count(), 0)
  await panel.scrollIntoViewIfNeeded()
  await capture(page, size + '-keeper-prompt-zero-read')
  await page.getByTestId('keeper-prompt-block').locator('summary').click()
  assert.equal(await page.getByTestId('keeper-prompt-block').locator('pre').innerText(), captures[1].body.assembled)
  const select = async (turn, read, input) => {
    const option = page.locator(`button[data-turn-ref="trace-one#${turn}"]`)
    if (size === 'phone') await option.tap()
    else await option.click()
    await panel.locator(`[role="meter"][aria-valuenow="${read}"][aria-valuemax="${input}"]`).waitFor()
    assert(await selectionFits())
    await panel.scrollIntoViewIfNeeded()
    assert.equal(await panel.evaluate(el => el.scrollWidth > el.clientWidth), false)
  }
  await select(5, 578, 700)
  assert.equal(await edge('first', 100), 0)
  assert.equal(await edge('last', 400), 398)
  assert.equal(await meter.locator('.kpt-cache-create').count(), 0)
  await capture(page, size + '-keeper-prompt-requests')
  await select(4, 67_893, 988_277)
  await panel.getByRole('note').waitFor()
  assert.equal(await edge('last', 51_906), 51_175)
  assert.equal(await meter.locator('.kpt-cache-create').getAttribute('width'), '920378')
  const claude = panel.locator('details[data-claude-mode="resume"]')
  await claude.locator('summary').click()
  assert(await claude.locator('[data-block="memory_os_recall"][data-action="held"]').isVisible())
  assert(await claude.locator('[data-block="dynamic_context"][data-action="partial"]').isVisible())
  // In this turn both reported decisions refer to the assembled input.
  // A held block is still inspectable even though it was not sent again.
  const assembledBlocks = page.getByTestId('keeper-prompt-block').locator('.kpt-block-id')
  await assembledBlocks.nth(1).waitFor({ state: 'attached' })
  const decisions = await claude.locator('[data-block]').evaluateAll(rows => rows.map(row => row.dataset.block))
  assert.deepEqual(decisions, await assembledBlocks.allTextContents())
  assert(await claude.locator('[data-claude-compaction="observed"]').isVisible())
  assert.equal(await panel.locator('[data-codex-resume]').count(), 0)
  assert.equal(await claude.evaluate(el => el.scrollWidth > el.clientWidth), false)
  await claude.scrollIntoViewIfNeeded()
  await capture(page, size + '-keeper-prompt-retry')
  await select(3, 184_552, 344_110)
  assert.equal(await panel.locator('[data-claude-mode]').count(), 0)
  assert.equal(await panel.locator('[data-request]').count(), 0)
  await capture(page, size + '-keeper-prompt-held')
  const acp = panel.locator('details[data-acp-mode="resume"]')
  await acp.locator('summary').click()
  assert(await acp.locator('[data-block="memory_os_recall"][data-action="whole"]').isVisible())
  assert(await acp.locator('[data-block="dynamic_context"][data-action="held"]').isVisible())
  assert.equal(await acp.locator('[data-claude-compaction], [data-codex-resume]').count(), 0)
  assert.equal(await acp.evaluate(el => el.scrollWidth > el.clientWidth), false)
  await acp.scrollIntoViewIfNeeded()
  await capture(page, size + '-keeper-prompt-acp')
  await select(2, 76_000, 154_000)
  assert.equal(await acp.count(), 0)
  const start = panel.locator('[data-codex-start]')
  assert.equal(await start.getAttribute('data-codex-start'), 'binding_changed')
  assert.equal(await edge('first', 77_000), 0)
  assert.equal(await edge('last', 77_000), 76_000)
  await capture(page, size + '-keeper-prompt-start')
  // This capture has no recorded System. A present extra body and known
  // cache counters cannot establish where each logical block was placed.
  const unknownPlacement = page.getByTestId('keeper-prompt-filter-unverified')
  const uncertain = page.getByTestId('keeper-prompt-flow-unverified')
  await uncertain.waitFor()
  assert.equal(await page.getByTestId('keeper-prompt-flow-system-blocks').count(), 0)
  assert.equal(await page.getByTestId('keeper-prompt-flow-extra-blocks').count(), 0)
  assert(await page.getByTestId('keeper-prompt-flow-extra').isVisible())
  await page.getByTestId('keeper-prompt-filter-extra').click()
  await assembledBlocks.first().waitFor({ state: 'detached' })
  await unknownPlacement.click()
  await assembledBlocks.first().waitFor({ state: 'attached' })
  assert.deepEqual(await assembledBlocks.allTextContents(), ['dynamic_context'])
  assert.equal(await meter.getAttribute('aria-valuenow'), '76000')
  assert(await unknownPlacement.evaluate(el => el.parentElement.scrollWidth <= el.parentElement.clientWidth))
  await page.getByTestId('keeper-prompt-block').locator('summary').click()
  const inspected = captures.find(item => item.body.absolute_turn === 2)
  assert.equal(await page.getByTestId('keeper-prompt-block').locator('pre').innerText(), inspected.body.assembled)
  await unknownPlacement.scrollIntoViewIfNeeded()
  await capture(page, size + '-keeper-prompt-placement')
  await select(1, 288_000, 400_000)
  await unknownPlacement.waitFor({ state: 'detached' })
  await assembledBlocks.nth(2).waitFor({ state: 'attached' })
  assert.deepEqual(await assembledBlocks.allTextContents(), ['memory_os_recall', 'dynamic_context', 'temporal_summary'])
  assert.equal(await start.count(), 0)
  const delivery = panel.locator('details[data-codex-resume="none"]')
  await delivery.locator('summary').click()
  for (const [id, action] of [
    ['memory_os_recall', 'partial'], ['dynamic_context', 'held'], ['temporal_summary', 'whole'],
  ]) {
    assert(await delivery.locator(`[data-block="${id}"][data-action="${action}"]`).isVisible())
  }
  await delivery.scrollIntoViewIfNeeded()
  assert.equal(await delivery.evaluate(el => el.scrollWidth > el.clientWidth), false)
  assert.equal(await edge('first', 200_000), 99_000)
  assert.equal(await edge('last', 200_000), 189_000)
  assert.equal(await meter.getAttribute('aria-valuenow'), '288000')
  await capture(page, size + '-keeper-prompt-delivery')
  // Return to automatic selection, then open the comparison without
  // choosing its turn card. Inspecting this view should pin it.
  await follow.check()
  await panel.locator('[role="meter"][aria-valuenow="3049233"]').waitFor()
  assert(await follow.isChecked())
  assert(await selectionInView())
  assert.equal(await panel.locator('[data-codex-resume]').count(), 0)
  assert.equal(await start.count(), 0)
  await page.locator('button[data-view="diff"]').click()
  assert.equal(await follow.isChecked(), false)
  const diff = page.getByTestId('keeper-prompt-diff-view')
  const details = diff.locator('details[data-carrier="assembled"]')
  await details.scrollIntoViewIfNeeded()
  const common = await details.locator('data').getAttribute('value')
  assert.equal(Number(common), 17)
  assert.equal(await diff.locator('[data-carrier="system_prompt"] data').count(), 0)
  await details.locator('summary').click()
  await details.locator('.kpt-diff-hunks').waitFor()
  // Equal byte lengths still have an inspectable content change.
  const block = diff.locator('details[data-status="changed"]')
  assert.equal(await block.count(), 1)
  assert(await block.locator('.kpt-diff-hunks').isVisible())
  assert.equal(await details.evaluate(el => el.scrollWidth > el.clientWidth), false)
  assert.equal(await meter.getAttribute('aria-valuenow'), '3049233')
  await capture(page, size + '-keeper-prompt-prefix')

  // Follow actual server notices, without pressing refresh or navigating
  // back to the tab. Reading a diff pins the chosen turn across additions.
  const announce = () => notify({ dataset: 'dashboard_observation', topic: 'keeper_turns', scope: ['keeper', keeper] })
  entries.unshift(next.index)
  announce()
  const newTurn = page.locator('button[data-turn-ref="trace-one#8"]')
  await newTurn.waitFor()
  assert.equal(await panel.getAttribute('data-turn-ref'), 'trace-one#7')
  assert(await diff.isVisible())
  assert.equal(nextBodyReads, 0)
  assert(await selectionInView())
  await timeline.scrollIntoViewIfNeeded()
  await capture(page, size + '-keeper-prompt-pinned')
  await page.locator('button[data-view="blocks"]').click()
  if (size === 'phone') await follow.tap()
  else await follow.check()
  await page.getByTestId('keeper-prompt-no-usage').waitFor()
  assert(await follow.isChecked())
  assert(await selectionInView())
  await page.getByTestId('keeper-prompt-block').waitFor()
  assert.equal(await newTurn.locator('data').count(), 0)
  entries[0] = next.settled
  announce()
  await panel.locator('[role="meter"][aria-valuenow="547559"][aria-valuemax="668816"]').waitFor()
  assert.equal(await panel.getAttribute('data-turn-ref'), 'trace-one#8')
  assert.equal(await edge('first', 128_277), 18_176)
  assert.equal(await panel.locator('[data-request="last"]').count(), 0)
  assert.equal(await page.getByTestId('keeper-prompt-context-strip').getByRole('progressbar').count(), 0)
  assert.equal(await newTurn.locator('data').getAttribute('value'), await delta.getAttribute('value'))
  await panel.scrollIntoViewIfNeeded()
  await capture(page, size + '-keeper-prompt-settlement')
  records = next.records
  announce()
  await panel.locator('[data-request="last"] data').waitFor()
  assert.equal(await edge('last', 139_421), 136_353)
  assert.equal(await edge('first', 128_277), 18_176)
  assert.equal(await meter.getAttribute('aria-valuenow'), '547559')
  assert.equal(await meter.getAttribute('aria-valuemax'), '668816')
  assert.equal(nextBodyReads, 1)
  assert(await selectionFits())
  assert(await selectionInView())
  await panel.scrollIntoViewIfNeeded()
  await capture(page, size + '-keeper-prompt-settled')

  // Same settlement window after an interruption. Keep the session
  // delta available and withdraw the turn attribution on both viewports.
  entries[0] = { ...next.settled, client_cache: {
    ...measured, scope: 'conversation_delta', position: 'resumed', turn_boundary: 'discontinuous',
    ...counts(469_914, 435_929, null), first_request: null,
    codex_resume: { system_refresh: 'observations', blocks: [{ id: 'memory_os_recall', action: 'held' }] },
  } }
  announce()
  await panel.locator('[role="meter"][aria-valuenow="435929"][aria-valuemax="469914"]').waitFor()
  assert.equal(await panel.getAttribute('data-cache-range'), 'session')
  assert.equal(await panel.locator('[data-request]').count(), 0)
  assert.equal(await newTurn.getByTestId('keeper-prompt-turn-cache-hit').count(), 0)
  assert.equal(await panel.locator('[data-codex-resume="observations"] [data-action="held"]').count(), 1)
  assert.equal(await panel.evaluate(el => el.scrollWidth > el.clientWidth), false)
  await capture(page, size + '-keeper-prompt-unverified')
  entries[0] = next.settled
  announce()
  await panel.locator('[data-request="last"] data').waitFor()
  assert.equal(await newTurn.locator('data').getAttribute('value'), await delta.getAttribute('value'))

  // A previous trace reused turn numbers. Only 52 preparations are
  // available across the 60, 180 and 500 record windows.
  const readsBeforeExpansion = bodyReads
  const olderRows = Array.from({ length: 500 - records.count }, (_, i) => {
    const absolute_turn = 500 - records.count - i
    const identity = { absolute_turn, trace_id: 'earlier', turn_ref: 'earlier#' + absolute_turn }
    const ts = template.ts - turns.count - i
    if (entries.length < 52) entries.push({
      ...captures[1].index, ...identity, captured_at: ts - 1, client_cache: { state: 'unreported' },
    })
    return { diff_vs_prev: null, record: {
      ...template, ...identity, ts, ...counts(997, 0, 0),
    } }
  })
  // The first archived record without a capture arrives late. Its
  // arrival pushes the selected last row out of the 60-turn window.
  const firstMissing = entries.length - records.count
  const recent = records.entries
  const partial = olderRows.filter((_, index) => index !== firstMissing)
  records = { ...records, entries: [...recent, ...partial], count: recent.length + partial.length }
  announce()
  const more = page.getByTestId('keeper-prompt-load-more')
  const options = timeline.getByRole('option')
  await options.nth(59).waitFor({ state: 'attached' })
  await more.waitFor()
  const oldestCapture = entries.at(-1).turn_ref
  await page.getByTestId('keeper-prompt-compare-select')
    .locator(`option[value="${oldestCapture}"]`).waitFor({ state: 'attached' })
  assert.equal(await panel.getAttribute('data-turn-ref'), 'trace-one#8')
  assert.equal(await meter.getAttribute('aria-valuenow'), '547559')
  await timeline.scrollIntoViewIfNeeded()
  await capture(page, size + '-keeper-prompt-history')
  await timeline.press('End')
  await page.getByTestId('keeper-prompt-turn-uncaptured').waitFor()
  const displaced = await panel.getAttribute('data-turn-ref')
  assert.equal(displaced, records.entries[59].record.turn_ref)
  records = { ...records, entries: [...recent, ...olderRows], count: recent.length + olderRows.length }
  announce()
  const recover = page.getByTestId('keeper-prompt-missing-turn').getByRole('button')
  await recover.waitFor()
  assert.equal(await panel.count(), 0)
  await recover.scrollIntoViewIfNeeded()
  await capture(page, size + '-keeper-prompt-recover')
  await recover.click()
  await options.nth(179).waitFor({ state: 'attached' })
  await page.getByTestId('keeper-prompt-turn-uncaptured').waitFor()
  assert.equal(await panel.getAttribute('data-turn-ref'), displaced)
  assert(await selectionInView())
  await more.click()
  await options.nth(499).waitFor({ state: 'attached' })
  await more.waitFor({ state: 'detached' })
  assert.equal(await panel.getAttribute('data-turn-ref'), displaced)
  await timeline.press('End')
  await page.locator('[data-testid="keeper-cache-panel"][data-turn-ref="earlier#1"]').waitFor()
  assert.equal(await panel.getAttribute('data-turn-ref'), 'earlier#1')
  assert.equal(await meter.getAttribute('aria-valuenow'), '0')
  assert.equal(await meter.getAttribute('aria-valuemax'), '997')
  assert.equal(await page.getByTestId('keeper-prompt-block').count(), 0)
  assert(await selectionInView())
  await follow.check()
  await panel.locator('[role="meter"][aria-valuenow="547559"]').waitFor()
  assert.equal(await panel.getAttribute('data-turn-ref'), 'trace-one#8')
  assert.equal(bodyReads, readsBeforeExpansion)
  assert(await selectionInView())

  // Reopen the same synthetic blocks from Memory. In all three resumes,
  // the decision for dynamic_context differs from the recall decision.
  const id = 'sha256:' + 'a'.repeat(64)
  const samples = captures.filter(({ index }) => [4, 3, 1].includes(index.absolute_turn))
  const memoryRequests = []
  const historyRequests = []
  const originalRequests = []
  const logLimit = 4000
  const longResult = JSON.stringify({ ...stationAnswer,
    matches: stationAnswer.matches.map(row => {
      const text = row.text + ' 관측 기록의 세부 수치와 점검 사항.'.repeat(58)
      return { ...row, text, memory_id: 'sha256:' + createHash('sha256').update(text).digest('hex') }
    }),
  })
  const resultBytes = Buffer.byteLength(longResult)
  assert(resultBytes > logLimit)
  let originalReady = false
  await page.route(url => url.origin === origin && url.pathname === base + 'tool-result', route => {
    const query = new URL(route.request().url()).searchParams
    originalRequests.push([route.request().method(), query.get('execution_id')])
    assert.equal(query.has('question') || query.has('query'), false)
    if (!originalReady) return route.fulfill({ json: { state: 'pending', keeper, execution_id: 'station' } })
    return route.fulfill({ json: {
      state: 'page', keeper, execution_id: 'station', is_error: false, recorded_bytes: resultBytes,
      source_id: 'd'.repeat(64), body_sha256: createHash('sha256').update(longResult).digest('hex'),
      page: { ok: true, offset: 0, next_offset: resultBytes, total_bytes: resultBytes,
        encoding: 'utf-8', content: longResult, eof: true },
    } })
  })
  const writeRef = samples.find(item => item.index.absolute_turn === 1).index.turn_ref
  await page.route(url => url.origin === origin && url.pathname === base + 'memory-replacement', route => {
    const query = new URL(route.request().url()).searchParams
    const turn_ref = query.get('turn_ref')
    const execution_id = query.get('execution_id')
    historyRequests.push([route.request().method(), turn_ref, execution_id])
    return route.fulfill({ json: {
      keeper, turn_ref, execution_id, cursor: null, outcome: 'committed', before: id,
      after: 'sha256:' + createHash('sha256').update('다음 주부터 관측 장소가 바뀝니다.').digest('hex'),
      revision: 6, disposition: 'inserted', invalidated: 1, summary_retained: true,
      journal: { status: 'direct', from_checkpoint: null, matched_seq: 11, through_seq: 15, through_revision: 9,
        moves: [{ seq: 12, relation: 'merge', target: 'sha256:' + 'c'.repeat(64) }], removed_at: 14 },
      subsequent: { coverage: 'complete', next: null, source_found: true, source_outcome: 'completed',
        turns: [
          { turn_ref: 'trace-two#1', distance: 1, runtime: 'Claude Code', outcome: 'cancelled', assembly: { status: 'missing' } },
          { turn_ref: 'trace-three#1', distance: 2, runtime: 'Codex', outcome: 'completed',
            assembly: { status: 'observed', before: false, after: false, later: [12] } },
        ] },
    } })
  })
  const questionText = '해 뜨기 전 관측은 어디에서 시작하나요?'
  const sampleTime = turn => samples.find(s => s.index.absolute_turn === turn).index.captured_at
  const latest = sampleTime(3)
  const first = sampleTime(1) - 3600
  entries.splice(0, entries.length, ...samples.map(({ index }) => ({ ...index, ordinary_memory_ids: [id] })))
  await page.route(url => url.origin === origin && url.pathname === '/graphql', route => {
    const req = route.request()
    const init = { body: req.postData() }
    const read = toolCallsRead(req.url(), init)
    if (read?.kind === 'turn' && read.keeper === keeper) {
      const turnRef = read.turnRef
      memoryRequests.push(turnRef)
      const at = sampleTime(1)
      return route.fulfill({ json: { data: toolCallsData(read, { from: at - 60, until: at + 30, calls: [
        { tool: 'keeper_workspace_memory_read', turnRef, executionId: 'ask', durationMs: 7654,
          input: { question: questionText }, truncatedTo: 4000, output: '{"_truncated":true}' },
        { tool: 'keeper_memory_search', turnRef, executionId: 'station', durationMs: 4321,
          input: stationInput, output: JSON.stringify({ ...stationAnswer, matches: [{ _truncated: true }] }),
          truncatedTo: logLimit, resultBytes },
        { tool: 'keeper_memory_write', turnRef, executionId: 'edit', durationMs: 17,
          input: { supersedes: id, content: '다음 주부터 관측 장소가 바뀝니다.' } },
        { tool: 'keeper_memory_write', turnRef, executionId: 'short-write', durationMs: 26,
          input: '{"supersedes":"' + id + '","content":"잘린 본문…' },
        { tool: 'keeper_memory_retract', turnRef, executionId: 'failed', durationMs: 31,
          outcome: 'FAILED', input: { memory_id: 'sha256:' + 'b'.repeat(64) } },
      ] }) } })
    }
    const transcriptReq = parseTurnTranscriptGql(req.url(), init)
    if (transcriptReq && transcriptReq.keeper === keeper) {
      const turn_ref = transcriptReq.turnRef
      const at = samples.find(s => s.index.turn_ref === turn_ref).index.captured_at
      return route.fulfill({ json: turnTranscriptRelayData(keeper, turn_ref, {
        found: true,
        user: [{ role: 'user', content: '무엇을 기록하면 될까요?', ts: at - 60 }],
        assistant: [{ role: 'assistant', content: '관측 일지를 확인해 볼게요.', ts: at + 30 }],
      }) })
    }
    switch (graphqlOperation(req.url(), init)) {
      case KEEPER_MEMORY_FACTS_GQL_OP:
        return route.fulfill({ json: keeperMemoryFactsFromLegacy({ ordinary: { present: true, facts: [
          { memory_id: id, claim: samples[0].body.blocks[0].text, category: 'lesson', first_seen: first, last_seen: latest },
        ] }, source_bound: { present: false } }, keeper) })
      case KEEPER_MEMORY_JOURNAL_GQL_OP:
        return route.fulfill({ json: keeperMemoryJournalFromLegacy({ entries: [], activity: { events: [] } }, keeper) })
      default: return route.fallback()
    }
  })
  await page.goto(origin + '/dashboard/#' + keeperPath(keeper, 'memory'))
  const reader = page.locator('.km-reading')
  const selection = reader.getByRole('combobox')
  await reader.getByRole('button', { name: samples[0].body.blocks[0].text }).waitFor()
  for (const [action, turn] of [['held', 4], ['whole', 3], ['partial', 1]]) {
    const toggle = reader.locator(`[data-delivery="${action}"]`)
    await toggle.click()
    await reader.locator('.km-line').last().waitFor()
    assert.deepEqual(await selection.locator('option').evaluateAll(rows => rows.map(row => row.value)),
      [samples.find(item => item.index.absolute_turn === turn).index.turn_ref])
    assert.equal(await reader.evaluate(el => el.scrollWidth > el.clientWidth + 1), false)
    await capture(page, size + '-keeper-memory-' + action)
    const at = sampleTime(turn)
    const details = reader.locator('details.km-times')
    assert.equal(await details.locator('summary span').count(), at < latest ? 1 : 0)
    await details.locator('summary').click()
    await details.locator('time').last().waitFor()
    assert.deepEqual(await details.locator('time').evaluateAll(rows => rows.map(el => Date.parse(el.dateTime) / 1000)),
      [at, first, latest, at - 60, at + 30])
    assert.equal(await reader.evaluate(el => el.scrollWidth > el.clientWidth + 1), false)
    if (at < latest) {
      await details.scrollIntoViewIfNeeded()
      await capture(page, size + '-keeper-memory-times')
    }
    await details.locator('summary').click()
  }
  assert.equal(bodyReads, readsBeforeExpansion)
  assert.deepEqual(memoryRequests, [])
  await reader.getByRole('button', { name: '기억 도구 기록 보기' }).click()
  const activities = reader.getByRole('list', { name: '기억 도구 실행 기록' })
  await activities.getByText(questionText, { exact: true }).waitFor()
  const asked = activities.getByRole('listitem').filter({ hasText: stationInput.question })
  await asked.getByText('도구 기록에는 결과 일부만 남아 있습니다.').waitFor()
  assert.deepEqual(originalRequests, [])
  assert.equal(await asked.getByText(/후보 7건 검토/).count(), 0)
  await asked.getByRole('button', { name: '실행 원본에서 판정 확인' }).click()
  await asked.getByText('실행 원본이 아직 준비되지 않았습니다.').waitFor()
  assert.deepEqual(originalRequests, [['GET', 'station']])
  originalReady = true
  await asked.getByRole('button', { name: '원본 다시 확인' }).click()
  await asked.getByText(/근거가 서로 엇갈립니다.*후보 7건 검토/).waitFor()
  assert.deepEqual(originalRequests, [['GET', 'station'], ['GET', 'station']])
  assert.equal(await activities.getByText(/관측 기록의 세부 수치/).count(), 0)
  assert.deepEqual(memoryRequests, [samples.find(item => item.index.absolute_turn === 1).index.turn_ref])
  assert.equal(await activities.locator('[data-outcome=failed]').count(), 1)
  await activities.getByText('기억 작성·교체', { exact: true }).waitFor()
  assert.equal(await activities.getByText(/잘린 본문/).count(), 0)
  await activities.evaluate(node => node.scrollIntoView({ block: 'center', behavior: 'instant' }))
  assert(await activities.evaluate(node => node.scrollWidth <= node.clientWidth + 1))
  await capture(page, size + '-keeper-memory-tools')
  assert.deepEqual(historyRequests, [])
  await activities.getByRole('button', { name: '교체 이후 보기' }).click()
  const history = activities.getByRole('region', { name: '교체 이력' })
  await history.getByRole('list', { name: '교체 이후 시작된 턴' }).waitFor()
  assert.deepEqual(historyRequests, [['GET', writeRef, 'edit']])
  assert.deepEqual(memoryRequests, [writeRef])
  await history.evaluate(node => node.scrollIntoView({ block: 'center', behavior: 'instant' }))
  await capture(page, size + '-keeper-memory-replacement')
  await history.locator('summary').filter({ hasText: '변경 순서' }).click()
  assert(await history.evaluate(node => node.scrollWidth <= node.clientWidth + 1))
  assert(await reader.evaluate(node => node.scrollWidth <= node.clientWidth + 1))
  await activities.getByRole('button', { name: '교체 이력 접기' }).click()
  assert.equal(await history.count(), 0)
  await reader.getByRole('button', { name: '기억 도구 기록 접기' }).click()
  await reader.getByRole('button', { name: '기억 조립본 보기' }).click()
  const prepared = reader.locator('.km-scene pre')
  await prepared.waitFor()
  assert.equal(await prepared.innerText(), samples.find(item => item.index.absolute_turn === 1).body.blocks[0].text)
  assert.equal(bodyReads, readsBeforeExpansion + 1)
  await prepared.scrollIntoViewIfNeeded()
  await capture(page, size + '-keeper-memory-prepared')

  // Corrections edit the current snapshot even when opened from an older turn.
  const posted = []
  await page.route(url => url.origin === origin && url.pathname === base + 'memory/corrections', route => {
    const input = route.request().postDataJSON()
    posted.push(input)
    return route.fulfill({ json: {
      ok: true, keeper, plan_id: input.plan_id, memory_id: input.memory_id,
      outcome: 'corrected', revision: 8, corrected_memory_id: 'sha256:' + createHash('sha256').update(input.claim).digest('hex'),
      removed_memory_ids: [input.memory_id], support_invalidations: [], working_state_retained: true,
    } })
  })
  await reader.getByRole('button', { name: '고치기', exact: true }).click()
  const form = page.getByRole('dialog', { name: '기억 고치기' })
  const field = form.getByLabel('기억 내용')
  assert.equal(await field.inputValue(), samples[0].body.blocks[0].text)
  const replacement = '기온과 강수량은 같은 시각에 기록합니다.'
  await field.fill(replacement)
  await capture(page, size + '-keeper-memory-correction')
  await form.getByRole('button', { name: '저장', exact: true }).click()
  await form.waitFor({ state: 'detached' })
  assert.deepEqual(posted.map(({ memory_id, claim }) => [memory_id, claim]), [[id, replacement]])
  await capture(page, size + '-keeper-memory-retained')
  await page.locator('[data-toast-id]').filter({ hasText: '작업 요약' }).waitFor({ state: 'hidden' })

  await checkWorldTerms({ page, origin, base, capture, size })
}

// The first hit is partial. The complete one follows an indexed resource.
async function checkWorldTerms({ page, origin, base, capture, size }) {
  const turn_ref = 'trace-one#7'
  const query = '관측 강설'
  const south = 'wf-' + '1'.repeat(24)
  const north = 'wf-' + '2'.repeat(24)
  const offPage = 'wf-' + '3'.repeat(24)
  const facts = [
    { fact_id: south, claim: '겨울 관측 기록은 남쪽 능선에서만 받습니다.', revision: 2,
      conflicting_fact_ids: [north, offPage], source_states: ['merged_or_revised'], curator_sources: 'in_conflict',
      updated_seq: 31, position: 0, matched_terms: ['관측'] },
    { fact_id: north, claim: '겨울 강설 관측 기록은 북쪽 능선에서만 받습니다.', revision: 1,
      conflicting_fact_ids: [south], source_states: ['exact_current'], curator_sources: 'one_claim',
      updated_seq: 36, position: 2 },
  ]
  const row = fact => ({
    entry_type: 'world_fact', target_id: fact.fact_id, title: 'workspace:fact', body: fact.claim,
    conflicting_fact_ids: fact.conflicting_fact_ids, source_states: fact.source_states, curator_sources: fact.curator_sources,
    revision: fact.revision, updated_seq: fact.updated_seq, matched_terms: fact.matched_terms, lifecycle: 'working',
  })
  const result = { ok: true, backend: 'sqlite_wal_mvcc', workspace_memory: {
    status: 'available', query, total_matches: 3, all_terms_count: 1, all_terms_positions: [2],
    query_truncated: false, truncated: false,
    matches: [row(facts[0]), { entry_type: 'wiki_page', target_id: 'winter', title: '강설 기록',
      body: '기록지', matched_terms: ['강설'] }, row(facts[1])],
  } }
  const counts = { question: '눈 오는 날에는 어느 능선에서 자료를 받나요?', read_count: 1173, left_since_count: 1 }
  const picked = facts.map(({ position, matched_terms, ...fact }) => fact).reverse()
  const answer = { ok: true, backend: 'sqlite_wal_mvcc', workspace_memory: {
    status: 'available', semantic_verification: 'not_performed', ...counts, matches: picked.map(row),
  } }
  const parts = [result, answer].map((payload, index) => {
    const call = 'weather-' + index
    const text = JSON.stringify({ role: 'tool', tool_call_id: call,
      content_blocks: [{ type: 'tool_result', tool_use_id: call, is_error: false,
        content: JSON.stringify(payload), tool_result_json: payload }] })
    const part = { kind: 'message', role: 'tool', index, bytes: Buffer.byteLength(text),
      sha256: createHash('sha256').update(text).digest('hex') }
    return { part, text }
  })
  const automatic = JSON.stringify({ role: 'user', content_blocks: [{ type: 'text', text: '풍향과 강수량을 함께 기록합니다.' }] })
  parts.push({ part: { index: parts.length, kind: 'message', role: 'user', origin: 'outside_context',
    bytes: Buffer.byteLength(automatic), sha256: createHash('sha256').update(automatic).digest('hex') }, text: automatic })
  let questions = 0
  let proofs = 0
  let bodies = 0
  const now = Math.floor(Date.now() / 1000)
  await page.route(url => url.origin === origin && url.pathname.startsWith(base), route => {
    const url = new URL(route.request().url())
    const send = json => route.fulfill({ json })
    if (url.pathname === base + 'chat/history/page') {
      return send({ has_more: false, next_cursor: null, messages: [
        { id: 'question', role: 'user', ts: now - 90, speaker_authority: 'owner', content: '눈이 온 날의 풍향 기록이 있나요?' },
        { id: 'answer', role: 'assistant', ts: now - 60, turn_ref,
          content: '관측 시각과 강설 기록 장소를 찾았습니다. 두 조건을 함께 확인할 기록은 더 찾아볼게요.' },
      ] })
    }
    if (url.searchParams.get('turn_ref') !== turn_ref) return route.fallback()
    switch (url.pathname.slice(base.length)) {
      case 'provider-input/memory-formation':
        if (url.searchParams.get('origin') === 'world_question') {
          assert.equal(url.searchParams.get('index'), '1')
          assert(!url.searchParams.has('question'))
          questions++
          return send({ schema: 'masc.reply-world-question.v1', turn_ref, index: 1, ...counts, facts: picked })
        }
        assert.equal(url.searchParams.get('origin'), 'world_search')
        assert.equal(url.searchParams.get('index'), '0')
        proofs++
        return send({ schema: 'masc.reply-world-search.v1', turn_ref, index: 0, query,
          all_terms_count: 1, all_terms_positions: [2], facts })
      default: return route.fallback()
    }
  })
  await page.route(url => url.origin === origin && url.pathname === '/graphql', route => {
    const req = route.request()
    const init = { body: req.postData() }
    const pi = parseProviderInputManifestGql(req.url(), init)
    if (pi && pi.keeper === keeper && pi.turnRef === turn_ref) {
      return route.fulfill({ json: providerInputManifestRelayData(keeper, turn_ref, {
        schema: 'masc.provider-input-manifest.v1', keeper, turn_ref, absolute_turn: 7, trace_id: 'trace-one',
        runtime_profile: 'local', captured_at: now - 70, reply_request: { node_id: 'weather-request' },
        wire: { phase: 'Pre_dispatch_serialization', capture_id: 'weather', provider: 'openai-compatible',
          model: 'example-model', http_codec: 'responses', stream: true, body_bytes: 8192,
          body_sha256: 'a'.repeat(64) }, parts: parts.map(input => input.part),
        automatic_memory_digest: { part_index: 2, snapshot_revision: 8,
          facts: [{ memory_id: 'sha256:' + 'e'.repeat(64), fact_version: 'sha256:' + 'f'.repeat(64) }] },
      }) })
    }
    const partReq = parseProviderInputPartGql(req.url(), init)
    if (partReq && partReq.keeper === keeper && partReq.turnRef === turn_ref) {
      bodies++
      return route.fulfill({ json: providerInputPartRelayData(keeper, turn_ref, {
        schema: 'masc.provider-input-part.v1', keeper, turn_ref, ...parts[partReq.index],
      }) })
    }
    return route.fallback()
  })
  await page.goto(origin + '/dashboard/#' + keeperPath(keeper, 'chat'))
  await page.getByTestId('chat-reply-evidence').click()
  const evidence = page.getByTestId('keeper-reply-evidence-confirmed')
  const archive = evidence.getByRole('region', { name: '보관 입력에서 확인한 기억' })
  await archive.getByText(/이 입력의 위치를 확인할 수 없습니다/).waitFor()
  assert.equal(await archive.getByRole('button', { name: /요청 메시지/ }).count(), 0)
  assert.equal(bodies, 0)
  await archive.evaluate(node => node.scrollIntoView({ block: 'center', behavior: 'instant' }))
  assert(await archive.evaluate(node => node.scrollWidth <= node.clientWidth + 1))
  await capture(page, size + '-keeper-memory-position')
  await archive.getByRole('button', { name: '자동 기억 · 입력 03' }).click()
  await evidence.getByTestId('keeper-prompt-part').nth(2).getByText('풍향과 강수량을 함께 기록합니다.', { exact: true }).waitFor()
  assert.equal(bodies, 1)
  const headers = evidence.getByTestId('keeper-prompt-part').locator(':scope > summary')
  await headers.nth(2).click()
  await headers.nth(0).click()
  const proof = evidence.getByRole('button', { name: '공유 기억 검색 결과 대조' })
  await proof.waitFor()
  assert.equal(proofs, 0)
  await proof.click()
  const list = evidence.getByRole('list', { name: '검색으로 받은 공유 기억' })
  await list.waitFor()
  const rows = list.getByRole('listitem')
  assert.equal(await rows.count(), facts.length)
  for (const [index, fact] of facts.entries()) {
    await rows.nth(index).getByText(fact.claim, { exact: true }).waitFor()
    const coverage = fact.matched_terms
      ? '검색어 일부 일치 · ' + fact.matched_terms[0]
      : '제목·본문·분류에서 모든 검색어 일치'
    await rows.nth(index).getByText(coverage, { exact: true }).waitFor()
  }
  const follow = async (section, next) => {
    const button = section.getByRole('button', { name: /기억으로 이동/ })
    await button.click()
    assert(await next.evaluate(node => node === document.activeElement))
  }
  await follow(rows.nth(0), rows.nth(1).getByText(facts[1].claim, { exact: true }))
  assert(!(await list.innerText()).includes(offPage))
  assert.equal(proofs, 1)
  await list.evaluate(node => node.scrollIntoView({ block: 'center', behavior: 'instant' }))
  assert(await list.evaluate(node => node.scrollWidth <= node.clientWidth + 1))
  await capture(page, size + '-keeper-world-terms')

  await headers.nth(0).click()
  await headers.nth(1).click()
  const verify = evidence.getByRole('button', { name: '공유 기억 질문 결과 대조' })
  await verify.waitFor()
  assert.equal(questions, 0)
  await verify.click()
  const answered = evidence.getByRole('list', { name: '질문으로 받은 공유 기억' })
  await answered.waitFor()
  await evidence.getByText(counts.question, { exact: true }).waitFor()
  assert.equal(questions, 1)
  for (const [index, fact] of picked.entries()) {
    const item = answered.getByRole('listitem').nth(index)
    await item.getByText(fact.claim, { exact: true }).waitFor()
    await item.getByRole('button', { name: '형성 기록' }).waitFor()
  }
  const choices = answered.getByRole('listitem')
  await follow(choices.nth(1), choices.nth(0).getByText(picked[0].claim, { exact: true }))
  assert.equal(questions, 1)
  await answered.evaluate(node => node.scrollIntoView({ block: 'center', behavior: 'instant' }))
  assert(await answered.evaluate(node => node.scrollWidth <= node.clientWidth + 1))
  await capture(page, size + '-keeper-world-question')
  await checkChatPositions({ page, origin, base, capture, size })
}

// A separate system prompt and a split pair of Tool results
// put the memory carrier in a different position from its archive index.
async function checkChatPositions({ page, origin, base, capture, size }) {
  const reply_id = 'forecast'
  const turn_ref = 'forecast#9'
  const now = Math.floor(Date.now() / 1000)
  const searchId = 'station-deploy'
  const questionId = 'station-placement'
  const search = {
    query: 'deploy', source: 'current', match_count: 1, truncated: false,
    matches: [{ store: 'current_memory_snapshot', memory_id: 'sha256:' + 'd'.repeat(64),
      text: 'The team deploys the sensor on Friday.' }],
    selection_evidence: { eligible_matches: 1, page_offset: 0, source_unverified: 0, source_changed: 0,
      duplicate_matches_removed: 0, match_reasons: ['index_only'] },
  }
  const parts = [
    { kind: 'system_prompt', text: '관측 데이터를 확인하세요.' },
    { role: 'user', text: '오늘 기록을 비교해 주세요.' },
    { role: 'assistant', text: '두 관측소를 조회합니다.' },
    { role: 'tool', blocks: ['북쪽 관측소', '남쪽 관측소'].map((content, n) =>
      ({ type: 'tool_result', tool_use_id: 'station-' + n, is_error: false, content })) },
    { role: 'user', origin: 'outside_context', text: '관측은 매일 오전 9시입니다.' },
    { role: 'assistant', blocks: [{ type: 'tool_use', name: 'keeper_memory_search', id: searchId, input: { query: search.query } }] },
    { role: 'tool', call: searchId, blocks: [{ type: 'tool_result', tool_use_id: searchId, is_error: false,
      content: JSON.stringify(search), tool_result_json: search }] },
    { role: 'assistant', blocks: [{ type: 'tool_use', name: 'keeper_memory_search', id: questionId, input: stationInput }] },
    { role: 'tool', call: questionId, blocks: [{ type: 'tool_result', tool_use_id: questionId, is_error: false,
      content: JSON.stringify(stationAnswer), tool_result_json: stationAnswer }] },
  ].map((sample, index) => {
    const text = sample.kind ? sample.text : JSON.stringify({
      role: sample.role, tool_call_id: sample.call, content_blocks: sample.blocks ?? [{ type: 'text', text: sample.text }],
    })
    const part = { index, kind: sample.kind ?? 'message', role: sample.role, origin: sample.origin,
      bytes: Buffer.byteLength(text), sha256: createHash('sha256').update(text).digest('hex') }
    return { text, part, memory_search_tool_use_id: sample.call }
  })
  const reads = []
  await page.route(url => url.origin === origin && url.pathname.startsWith(base), route => {
    const url = new URL(route.request().url())
    const send = json => route.fulfill({ json })
    if (url.pathname === base + 'chat/history/page') return send({
      has_more: false, next_cursor: null, messages: [
        { id: 'request', role: 'user', ts: now - 90, speaker_authority: 'owner', content: '오늘 기록을 비교해 주세요.' },
        { id: reply_id, role: 'assistant', ts: now - 60, turn_ref, content: '두 관측소의 오전 기록을 확인했습니다.',
          delivery_key: { kind: 'operation', operation_id: 'op-weather' }, transcript_slot: { kind: 'terminal_result' } },
      ],
    })
    if (url.searchParams.get('reply_id') !== reply_id) return route.fallback()
    if (url.pathname === base + 'reply-evidence') {
      assert.match(route.request().headers().accept, /reply-wire-message-rows/)
      return send({ schema: 'masc.keeper-reply-evidence.v1', keeper, reply_id, turn_ref, status: 'captured', manifest: {
        dashboard_surface: '/api/v1/keepers/:name/provider-input', schema: 'masc.provider-input-manifest.v1',
        keeper, turn_ref, trace_id: 'forecast', absolute_turn: 9, runtime_profile: 'local', captured_at: now - 72,
        reply_request: { node_id: 'weather-reply' },
        wire: { phase: 'Pre_dispatch_serialization', capture_id: 'weather-2', provider: 'openai-compatible',
          model: 'weather-model', http_codec: 'openai-chat', stream: true, body_bytes: 2048, body_sha256: 'b'.repeat(64) },
        parts: parts.map(row => row.part),
        automatic_memory_digest: { part_index: 4, snapshot_revision: 9,
          facts: [{ memory_id: 'sha256:' + 'a'.repeat(64), fact_version: 'sha256:' + 'f'.repeat(64) }] },
        wire_message_rows: { chat: { history_length: 8, system_prefix: true, source_by_row: [0, 1, 2, 2, 3, 4, 5, 6, 7] } },
      } })
    }
    if (url.pathname === base + 'reply-evidence/part') {
      const index = Number(url.searchParams.get('index'))
      reads.push(index)
      return send({ schema: 'masc.keeper-reply-evidence-part.v1', keeper, reply_id, turn_ref, content: {
        dashboard_surface: '/api/v1/keepers/:name/provider-input/part', schema: 'masc.provider-input-part.v1',
        keeper, turn_ref, ...parts[index],
      } })
    }
    return route.fallback()
  })
  await page.reload()
  await page.getByTestId('chat-reply-evidence').click()
  const evidence = page.getByTestId('keeper-reply-evidence-confirmed')
  await evidence.locator('.kp-wire-order > summary').click()
  const list = evidence.getByRole('list', { name: '실제 요청 메시지 순서' })
  await list.getByText('대화 앞에 따로 넣은 시스템 메시지').waitFor()
  const row = n => list.getByRole('listitem', { name: '요청 메시지 ' + String(n).padStart(2, '0') })
  for (const n of [4, 5]) await row(n).getByRole('button', { name: '입력 04 · 도구 결과' }).waitFor()
  await row(6).getByRole('button', { name: '입력 05 · 자동 기억' }).waitFor()
  assert.deepEqual(reads, [])
  await list.evaluate(node => node.scrollIntoView({ block: 'center', behavior: 'instant' }))
  assert(await list.evaluate(node => node.scrollWidth <= node.clientWidth + 1))
  await capture(page, size + '-keeper-memory-rows')
  await row(5).getByRole('button').click()
  const detail = evidence.getByTestId('keeper-prompt-part').nth(3)
  await detail.getByText('도구 결과가 여러 메시지로 나뉨').waitFor()
  await detail.getByRole('button', { name: '요청 메시지 04에서 보기' }).click()
  await page.waitForFunction(() => document.activeElement?.closest('[data-keeper-wire-row]')?.getAttribute('data-keeper-wire-row') === '4')
  await row(6).getByRole('button').click()
  await evidence.getByText('관측은 매일 오전 9시입니다.', { exact: true }).waitFor()
  assert.deepEqual(reads, [3, 4])
  await evidence.getByRole('group', { name: '요청 메시지 범위' }).getByRole('button', { name: '다음 메시지' }).click()
  await row(8).getByRole('button').click()
  const hits = evidence.getByRole('list', { name: '기억 검색 반환 순서' })
  const related = hits.getByRole('listitem').filter({ hasText: search.matches[0].text })
  await related.getByText('색인으로 찾음 · 검색어 직접 일치 없음', { exact: true }).waitFor()
  await hits.evaluate(node => node.scrollIntoView({ block: 'center', behavior: 'instant' }))
  assert(await hits.evaluate(node => node.scrollWidth <= node.clientWidth + 1))
  assert.deepEqual(reads, [3, 4, 6])
  await capture(page, size + '-keeper-memory-spelling')
  await row(10).getByRole('button').click()
  const review = evidence.getByRole('region', { name: '현재 기억 질문과 근거' })
  await review.getByText(stationInput.question, { exact: true }).waitFor()
  await review.getByText('근거가 서로 엇갈립니다.').waitFor()
  await review.getByText('후보 7건 검토 · 3건 선택 · 2건 반환').waitFor()
  await review.getByText(/반환 한도/).waitFor()
  const citations = hits.filter({ hasText: stationAnswer.matches[0].text }).getByRole('listitem')
  for (const [i, label] of ['입장 A · 질문 문장 검색 2위', '입장 B · 처음 검색 1위'].entries()) {
    await citations.nth(i).getByText(label, { exact: true }).waitFor()
    await citations.nth(i).getByText(stationAnswer.matches[i].text, { exact: true }).waitFor()
  }
  const panel = review.locator('..')
  assert.equal(await panel.getByText(/다음 페이지/).count(), 0)
  assert.deepEqual(reads, [3, 4, 6, 8])
  await panel.evaluate(node => node.scrollIntoView({ block: 'center', behavior: 'instant' }))
  assert(await panel.evaluate(node => node.scrollWidth <= node.clientWidth + 1))
  await capture(page, size + '-keeper-memory-question')
}
