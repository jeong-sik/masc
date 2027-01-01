import { useEffect, useId, useState } from 'react'
import { html } from '../../lib/html'
import type { ReadRunContext, RunContext, TurnComposition } from '../../patchbay/run-context'
import { BLOCK_NAMES, MEMORY_BLOCK_IDS } from '../../workspaces/keepers/keeper-prompt-blocks'
import { CAPTURED_MEMORY_NAMES, Comparison, type ComparisonInput } from './patchbay-comparison'
import { Swarm } from './patchbay-swarm'
import './patchbay-run-input.css'

const scopeNames: Record<TurnComposition['usage_scope'], string> = {
  turn_total: '턴 전체', per_request: '개별 요청', conversation_cumulative: '대화 누계', unavailable: '범위 미확인',
}
const origins = { measured_request: '요청 실측', context_estimate: '컨텍스트 추정', agent_held_context: '에이전트 보관 맥락' }

function count(n?: number | null) {
  return n == null ? '미확인' : n.toLocaleString('ko-KR')
}

function MemorySources({ view }: { readonly view: RunContext }) {
  const { captured } = view
  const memory = captured?.memory
  const world = captured?.world
  const facts = [
    ...(memory?.facts.map(item => ({ source: CAPTURED_MEMORY_NAMES.memory, id: item.memoryId, version: item.factVersion,
      part: memory.partIndex })) ?? []),
    ...(world?.facts.map(item => ({ source: CAPTURED_MEMORY_NAMES.world, id: item.factId, version: 'r' + item.revision + ' · ' + item.updatedSeq,
      part: world.partIndex })) ?? []),
  ]
  return html`
    <section aria-label="보관 입력의 기억">
      <header><strong>보관 입력에서 확인한 기억</strong>
        ${captured && html`<span>${captured.replyRequest ? '응답에 연결된 요청' : '전송 전 요청'} · ${count(captured.bodyBytes)} B · ${captured.partCount}개 부분</span>`}
      </header>
      ${memory || world ? html`
        <p>${CAPTURED_MEMORY_NAMES.memory} ${memory ? memory.facts.length + '건 · 개정 ' + memory.snapshotRevision : '미확인'} ·
          ${CAPTURED_MEMORY_NAMES.world} ${world ? world.facts.length + '건' : '미확인'}</p>
        ${facts.length > 0 && html`
          <details>
            <summary>근거 ID와 버전 ${facts.length}건</summary>
            <table aria-label="기억 출처와 버전"><thead><tr><th>출처</th><th>근거 ID</th><th>버전</th></tr></thead>
              <tbody>${facts.map(({ source, id, version, part }, i) => html`
                <tr key=${i}><th scope="row">${source} · 보관 입력 ${part + 1}</th><td><code>${id}</code></td><td><code>${version}</code></td></tr>
              `)}</tbody>
            </table>
          </details>
        `}
        <p>보관한 순서로 표시합니다. 제공자 요청의 메시지 위치와 답변에 미친 영향은 여기서 확인할 수 없습니다.</p>
      ` : html`<p role="note">${captured ? '보관 입력에서 기억의 ID와 버전은 확인되지 않습니다.' : '요청 명세를 확인할 수 없습니다.'}
        기억 블록의 크기만으로 개별 기억의 전달 여부를 판단할 수 없습니다.</p>`}
    </section>
  `
}

function InputBlocks({ record }: { readonly record: TurnComposition }) {
  const blocks = record.blocks.filter(row => row.bytes > 0)
  const total = blocks.reduce((sum, row) => sum + row.bytes, 0)
  return html`
    <section aria-label="턴 입력 구성">
      <header>
        <strong>구성한 프롬프트 ${blocks.length ? count(total) + ' B' : '크기 미확인'}</strong>
        <span>${record.usage_scope === 'per_request' ? (record.input_provenance ? origins[record.input_provenance] : '출처 미확인') : scopeNames[record.usage_scope]} · ${record.selected_model ?? '모델 미확인'}</span>
      </header>
      <dl>
        <div><dt>토큰 집계</dt><dd>${scopeNames[record.usage_scope]}</dd></div>
        <div><dt>입력 / 출력</dt><dd>${count(record.input_tokens)} / ${count(record.output_tokens)}</dd></div>
        <div><dt>캐시 읽기</dt><dd>${count(record.cache_read_input_tokens)}</dd></div>
        <div><dt>모델 요청 시간</dt><dd>${record.request_latency_ms == null ? '미확인' : count(record.request_latency_ms) + ' ms'}</dd></div>
      </dl>
      ${blocks.length ? html`
        <table aria-label="입력 블록 구성">
          <thead><tr><th>블록</th><th>구성 비중</th><th>크기</th></tr></thead>
          <tbody>
            ${blocks.map(({ block, bytes }, index) => html`
              <tr key=${index} data-memory=${MEMORY_BLOCK_IDS.has(block) || undefined}>
                <th scope="row" title=${BLOCK_NAMES[block].what}>${BLOCK_NAMES[block].label}</th>
                <td>
                  <span className="pb-context-track"><i style=${{ width: 100 * bytes / total + '%' }} /></span>
                  ${(100 * bytes / total).toFixed(1)}%
                </td>
                <td>${count(bytes)} B</td>
              </tr>
            `)}
          </tbody>
        </table>
      ` : html`<p>크기가 기록된 입력 블록이 없습니다.</p>`}
      <p>비중은 기록된 프롬프트 블록의 바이트 기준입니다. 토큰 비용이나 모델 요청 전체에서 차지하는 비중은 별도로 집계됩니다.</p>
    </section>
  `
}

type Target = { keeper: string; ref: string }
interface InputProps {
  readonly read: ReadRunContext
  readonly origin: Target
  readonly next?: Target
  readonly comparison?: ComparisonInput
}

function Observations({ target, read, visit, comparison }: {
  readonly comparison?: ComparisonInput
  readonly target: Target
  readonly read: ReadRunContext
  readonly visit: (keeper: string, ref: string) => void
}) {
  const [answer, setAnswer] = useState<RunContext | null>()
  const { keeper, ref } = target
  useEffect(() => {
    const controller = new AbortController()
    void read(keeper, ref, controller.signal).catch(() => null).then(data => {
      if (controller.signal.aborted) return
      setAnswer(data?.keeper === keeper && data.ref === ref ? data : null)
    })
    return () => controller.abort()
  }, [read, keeper, ref])
  if (answer === undefined) return html`<p role="status">선택한 턴의 근거를 읽는 중…</p>`
  if (comparison) return html`<${Comparison} input=${comparison} view=${answer} />`
  if (!answer) return html`<p role="alert">이 턴의 근거를 읽지 못했습니다.</p>`
  return html`
    ${answer.record ? html`<${InputBlocks} record=${answer.record} />` : html`<p role="note">턴의 입력 구성을 확인할 수 없습니다.</p>`}
    <${MemorySources} view=${answer} />
    <${Swarm} keeper=${keeper} refId=${ref} data=${answer.collaboration} visit=${visit} />
  `
}

export function RunInputDetails({ read, origin, next, comparison }: InputProps) {
  const [mode, setMode] = useState<'input' | 'compare' | null>(null)
  const open = mode === 'input'
  const comparing = mode === 'compare' && !!comparison
  const [child, setChild] = useState<Target | 'follow' | null>(null)
  const [version, refresh] = useState(0)
  const id = useId()
  const target = child === 'follow' ? next ?? origin : child ?? origin
  return html`
    <div className="pb-run-input">
      <header>
        <button type="button" className="pb-btn" aria-expanded=${open} aria-controls=${open ? id : undefined}
          onClick=${() => { setMode(open ? null : 'input'); setChild(null) }}>입력 · 메모리 · 협업 ${open ? '접기' : '보기'}</button>
        ${comparison && html`
          <button type="button" className="pb-btn" aria-expanded=${comparing} aria-controls=${comparing ? id : undefined}
            onClick=${() => { setMode(comparing ? null : 'compare'); setChild(null) }}>
            실행 비교 · 격리 모의 ${comparing ? '접기' : '보기'}
          </button>
        `}
        ${open && html`
          ${child && html`<button type="button" className="pb-btn" onClick=${() => setChild(null)}>수신 턴으로</button>`}
          ${next && child !== 'follow' && html`<button type="button" className="pb-btn" onClick=${() => setChild('follow')}>후속 턴 보기</button>`}
          <button type="button" className="pb-btn" onClick=${() => refresh(v => v + 1)}>근거 새로고침</button>
        `}
      </header>
      ${(open || comparing) && html`
        <section id=${id} aria-label=${comparing ? '실행 비교와 모의' : '턴별 근거'}>
          <header><strong>${target.keeper}</strong><code>${target.ref}</code></header>
          <${Observations} key=${JSON.stringify([target.keeper, target.ref, version])}
            comparison=${comparing ? comparison : undefined} read=${read} target=${target} visit=${(keeper: string, ref: string) => setChild({ keeper, ref })} />
        </section>
      `}
    </div>
  `
}
