// Only fixture data travels through this browser. A request for any message
// body is a regression even if a later UI rendering happens to hide it.
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

const sample = JSON.parse(readFileSync(new URL('../src/api/fixtures/turn-record-writer.jsonl', import.meta.url), 'utf8')
  .split('\n')[0])

export async function contextFixture(page, origin, keeper, turnRef) {
  const reads = []
  const base = `/api/v1/keepers/${keeper}/`
  await page.route(url => url.origin === origin && url.pathname.startsWith(base)
    && ['turn-records', 'provider-input', 'provider-input/part'].includes(url.pathname.slice(base.length)), route => {
    const url = new URL(route.request().url())
    const name = url.pathname.slice(base.length)
    reads.push([name, url.searchParams.get('turn_ref')])
    if (name === 'turn-records') {
      const record = { ...sample, keeper, trace_id: 'sample', absolute_turn: 7, turn_ref: turnRef,
        selected_model: 'example-model', usage_scope: 'per_request', input_provenance: 'measured_request',
        input_tokens: 1280, output_tokens: 90, cache_read_input_tokens: 576,
        blocks: sample.blocks.map((row, i) => ({ ...row, bytes: [1536, 2048, 512][i] })) }
      return route.fulfill({ json: { keeper, turn_ref: turnRef, count: 1, skipped_rows: 0,
        source: 'turn_record', entries: [{ record, diff_vs_prev: null }] } })
    }
    if (name !== 'provider-input' || url.searchParams.get('reply_evidence') !== '1') {
      return route.fulfill({ status: 400, json: {} })
    }
    return route.fulfill({ json: {
      dashboard_surface: '/api/v1/keepers/:name/provider-input', schema: 'masc.provider-input-manifest.v1',
      keeper, trace_id: 'sample', absolute_turn: 7, turn_ref: turnRef, runtime_profile: 'local',
      captured_at: 1782522104, reply_request: { node_id: 'request-3' },
      wire: { phase: 'Pre_dispatch_serialization', capture_id: 'capture-7', provider: 'openai-compatible',
        model: 'example-model', http_codec: 'responses', stream: true, body_bytes: 8192, body_sha256: 'a'.repeat(64) },
      parts: [
        { index: 0, kind: 'system_prompt', bytes: 4096, sha256: 'b'.repeat(64) },
        { index: 1, kind: 'message', role: 'user', bytes: 512, sha256: 'c'.repeat(64) },
        { index: 2, kind: 'message', role: 'user', bytes: 320, sha256: 'd'.repeat(64) },
      ],
      automatic_memory_digest: { part_index: 1, snapshot_revision: 42,
        facts: [{ memory_id: 'sha256:' + 'e'.repeat(64), fact_version: 'sha256:' + 'f'.repeat(64) }] },
      automatic_world_recall: { part_index: 2, facts: [{ fact_id: 'wf-' + 'a'.repeat(24), revision: 3, updated_seq: 89 }] },
    } })
  })
  const collaboration = vars => {
    reads.push(['delegations', vars.turn])
    assert.equal(vars.keeper, keeper)
    const peer = (name, id, openedAt, closedAt) => ({
      relation: 'DISPATCHED', peer: name, operationRef: id.repeat(64), state: 'SUCCEEDED',
      createdAt: 1782522104, startedAt: null, settledAt: closedAt,
      execution: { turnRef: name + '#12', openedAt, closedAt },
      returns: [{ turnRef: 'sample#10', openedAt: 1782522124, closedAt: 1782522128 }],
    })
    return { keeperTurnCollaboration: { partial: false,
      branches: [peer('scout', 'd', 1782522106, 1782522116), peer('critic', 'e', 1782522108, 1782522119)] } }
  }
  async function verify({ trace, capture, size, reveal, fork }) {
    assert.deepEqual(reads, [], 'Initial trace has no context or collaboration reads')
    await trace.getByRole('button', { name: /협업 보기/ }).click()
    const region = trace.getByRole('region', { name: '턴별 근거' })
    const blocks = region.getByRole('table', { name: '입력 블록 구성' })
    await blocks.getByRole('row', { name: /Memory 회상/ }).waitFor()
    await region.getByText(/개인 기억 1건 · 개정 42/).waitFor()
    await region.getByText(/공유 지식 1건/).waitFor()
    const swarm = region.getByRole('region', { name: '위임과 결과 수신' })
    await swarm.getByText(/동시 실행 최대 2턴 · 겹친 시간 8초/).waitFor()
    assert.equal(await swarm.getByRole('button', { name: /#10 수신/ }).count(), 2)
    const [first, second] = await swarm.locator('figure i').evaluateAll(bars =>
      bars.map(bar => ({ x: bar.getBoundingClientRect().left, width: bar.getBoundingClientRect().width })))
    assert.ok(first.width > 0 && second.width > first.width && first.x < second.x && second.x < first.x + first.width)
    assert.deepEqual(reads.toSorted(), [['delegations', turnRef], ['provider-input', turnRef], ['turn-records', turnRef]])
    assert.ok(await trace.evaluate(root => root.scrollWidth <= root.clientWidth), 'Context fits its rack')
    await reveal(region)
    await capture(page, size + '-run-context')
    await reveal(swarm)
    await capture(page, size + '-run-swarm')
    await fork.verify({ swarm, capture, size, reveal })
    await region.getByText(/근거 ID와 버전 2건/).click()
    await region.getByRole('table', { name: '기억 출처와 버전' }).getByText('r3 · 89').waitFor()
    assert.ok(await trace.evaluate(root => root.scrollWidth <= root.clientWidth), 'Fact versions fit the rack')
    assert.equal(reads.length, 3, 'Showing attribution does not retrieve prompts or memory bodies')
    await trace.getByRole('button', { name: /협업 접기/ }).click()
  }
  return { collaboration, verify }
}
