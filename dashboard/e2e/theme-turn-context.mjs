// Only fixture data travels through this browser. A request for any message
// body is a regression even if a later UI rendering happens to hide it.
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import {
  parseProviderInputManifestGql,
  parseProviderInputPartGql,
  parseTurnRecordGql,
  providerInputManifestRelayData,
  turnRecordRelayData,
} from '../src/test-support/turn-diagnostics-graphql.ts'

const sample = JSON.parse(readFileSync(new URL('../src/api/fixtures/turn-record-writer.jsonl', import.meta.url), 'utf8')
  .split('\n')[0])

export async function contextFixture(page, origin, keeper, turnRef, otherRef) {
  const reads = []
  await page.route(url => url.origin === origin && url.pathname === '/graphql', route => {
    const req = route.request()
    const init = { body: req.postData() }
    const turnRecordReq = parseTurnRecordGql(req.url(), init)
    if (turnRecordReq && turnRecordReq.keeper === keeper) {
      const selected = turnRecordReq.turnRef
      const second = selected === otherRef
      const prior = selected === 'sample#5'
      reads.push(['turn-records', selected])
      assert.ok(selected === turnRef || second || prior)
      const record = { ...sample, keeper, trace_id: 'sample', absolute_turn: prior ? 5 : second ? 12 : 7, turn_ref: selected,
        selected_model: 'example-model', usage_scope: 'per_request', input_provenance: 'measured_request',
        input_tokens: second ? 1030 : 1280, output_tokens: 90, cache_read_input_tokens: 576,
        blocks: sample.blocks.map((row, i) => ({ ...row, bytes: [1536, 2048, 512][i] })) }
      return route.fulfill({ json: turnRecordRelayData(keeper, selected, record) })
    }
    const manifestReq = parseProviderInputManifestGql(req.url(), init)
    if (manifestReq && manifestReq.keeper === keeper) {
      const selected = manifestReq.turnRef
      const second = selected === otherRef
      reads.push(['provider-input', selected])
      assert.ok(selected === turnRef || second)
      if (manifestReq.includeReplyEvidence !== true) {
        return route.fulfill({ status: 400, json: {} })
      }
      return route.fulfill({ json: providerInputManifestRelayData(keeper, selected, {
        schema: 'masc.provider-input-manifest.v1',
        keeper, trace_id: 'sample', absolute_turn: second ? 12 : 7, turn_ref: selected, runtime_profile: 'local',
        captured_at: 1782522104, reply_request: { node_id: 'request-3' },
        wire: { phase: 'Pre_dispatch_serialization', capture_id: 'capture-7', provider: 'openai-compatible',
          model: 'example-model', http_codec: 'responses', stream: true, body_bytes: 8192, body_sha256: (second ? '9' : 'a').repeat(64) },
        parts: [
          { index: 0, kind: 'system_prompt', bytes: 4096, sha256: 'b'.repeat(64) },
          { index: 1, kind: 'message', role: 'user', bytes: 512, sha256: 'c'.repeat(64) },
          { index: 2, kind: 'message', role: 'user', bytes: 320, sha256: 'd'.repeat(64) },
        ],
        automatic_memory_digest: { part_index: 1, snapshot_revision: 42,
          facts: [{ memory_id: 'sha256:' + 'e'.repeat(64), fact_version: 'sha256:' + 'f'.repeat(64) }] },
        automatic_world_recall: { part_index: 2, facts: [{ fact_id: 'wf-' + 'a'.repeat(24), revision: second ? 4 : 3, updated_seq: second ? 90 : 89 }] },
      }) })
    }
    const partReq = parseProviderInputPartGql(req.url(), init)
    if (partReq && partReq.keeper === keeper) {
      reads.push(['provider-input/part', partReq.turnRef])
      return route.fulfill({ status: 400, json: {} })
    }
    return route.fallback()
  })
  const collaboration = vars => {
    reads.push(['delegations', vars.turn])
    assert.equal(vars.keeper, keeper)
    if (vars.turn === otherRef) return { keeperTurnCollaboration: { partial: false, branches: [] } }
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
    await region.getByText(/일반 기억 1건 · 개정 42/).waitFor()
    await region.getByText(/공유 기억 1건/).waitFor()
    const memory = region.getByRole('region', { name: '보관 입력의 기억' })
    await memory.getByText(/보관한 순서로 표시합니다/).waitFor()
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
    await reveal(memory)
    await capture(page, size + '-run-memory')
    assert.equal(reads.length, 3, 'Showing attribution does not retrieve prompts or memory bodies')
    await trace.getByRole('button', { name: /협업 접기/ }).click()
  }
  async function checkComparison({ trace, capture, size, reveal, log }) {
    const open = trace.getByRole('button', { name: /격리 모의 보기/ })
    await open.click()
    const panel = trace.getByRole('region', { name: '격리 모의', exact: true })
    const queue = panel.getByRole('figure', { name: /멘션을 예약/ })
    await queue.getByText('5초', { exact: true }).waitFor()
    await queue.getByText('22초', { exact: true }).waitFor()
    const tracks = await queue.locator('.pb-simulation-track').evaluateAll(items => items.map(track =>
      [...track.children].map(item => [item.dataset.kind, Math.round(item.getBoundingClientRect().width * 30 / track.clientWidth)])))
    assert.deepEqual(tracks, [[['wait', 5], ['scheduled', 17], ['run', 8]], [['wait', 5], ['run', 8], ['scheduled', 17]]])
    const swarm = panel.getByRole('figure', { name: '위임 순서 비교' })
    await swarm.getByText('21초', { exact: true }).waitFor()
    await swarm.getByText('11초', { exact: true }).waitFor()
    assert.ok(await trace.evaluate(root => root.scrollWidth <= root.clientWidth), 'Modeled work fits its rack')
    await reveal(panel)
    await capture(page, size + '-run-replay')
    const total = reads.length
    await trace.getByRole('button', { name: '이 실행을 기준으로 고정' }).click()
    assert.equal(reads.length, total, 'Pinning is local')
    await log.getByRole('button', { name: '전체 기록 보기' }).click()
    await log.getByRole('button', { name: '이전 페이지' }).click()
    await log.getByRole('button', { name: '#sandbox' }).click()
    await open.click()
    const comparison = trace.getByRole('region', { name: '두 실행의 관측값' })
    await comparison.getByText('직렬화된 모델 요청 본문 다름').waitFor()
    await comparison.getByText('−250', { exact: true }).waitFor()
    await comparison.getByText(/일반 기억 · 동일 1 · 버전 변경 0/).waitFor()
    await comparison.getByText(/공유 기억 · 동일 0 · 버전 변경 1/).waitFor()
    await comparison.getByRole('row', { name: /시작 대기/ }).getByText('−17초').waitFor()
    const id = comparison.getByRole('row', { name: /수신 턴/ }).getByText('#12', { exact: true })
    assert.equal(await id.evaluate(node => {
      const range = document.createRange()
      range.selectNodeContents(node)
      return range.getClientRects().length
    }), 1, 'The selected turn number stays together even when the trace id wraps')
    assert.ok(await trace.evaluate(root => root.scrollWidth <= root.clientWidth), 'Both measurements fit their rack')
    await reveal(comparison)
    await capture(page, size + '-run-comparison')
    await log.getByRole('button', { name: '기준 해제' }).click()
    await comparison.waitFor({ state: 'hidden' })
    assert.equal(reads.length, total + 3, 'Only the selected attempt reads its evidence')
  }
  return { collaboration, verify, checkComparison }
}
