import { formatDateTimeKo } from '../../lib/format-time'
import { html } from '../../lib/html'
import {
  comparableUsage, matchingBlocks, matchingMemory, sameBody, sameRun, summarizeRun,
  type PinBoard, type RecordedRun, type RunSample,
} from '../../patchbay/run-comparison'
import type { RunContext } from '../../patchbay/run-context'
import { turnOutcomeLabel } from '../../workspaces/keepers/turn-outcome'
import { BLOCK_NAMES } from '../../workspaces/keepers/keeper-prompt-blocks'
import { Replay } from './patchbay-replay'
import { seconds } from './patchbay-wait'
import './patchbay-comparison.css'

export type ComparisonInput = { readonly board: PinBoard; readonly run: RecordedRun }

export const CAPTURED_MEMORY_NAMES = { memory: '일반 기억', world: '공유 기억' } as const

const scopes = { per_request: '개별 요청', turn_total: '턴 전체', conversation_cumulative: '대화 누계', unavailable: '범위 미확인' }
const unknown = '미확인'
const count = (n: number) => n.toLocaleString('ko-KR', { maximumFractionDigits: 3 })
const bytes = (n: number) => count(n) + ' B'
const partial = (signal: boolean) => signal ? ' · 일부' : ''
const names = (run: RunSample) => run.keeper + ' · ' + formatDateTimeKo(run.delivered, true)

function turnLabel({ ref }: RunSample) {
  const hash = ref.lastIndexOf('#')
  if (hash < 0) return ref
  return html`<span>${ref.slice(0, hash)}<span className="pb-pin-number">${ref.slice(hash)}</span></span>`
}

export function PinNotice({ pinned, pin }: PinBoard) {
  if (!pinned) return null
  return html`
    <div className="pb-pin">
      <span>비교 기준 · ${names(pinned)} · ${turnLabel(pinned)}</span>
      <button type="button" className="pb-btn" onClick=${() => pin(null)}>기준 해제</button>
    </div>
  `
}

function ComparisonTable({ from, to }: { readonly from: RunSample; readonly to: RunSample }) {
  const same = sameBody(from, to)
  const comparable = comparableUsage(from, to)
  const retries = from.attempt !== null && to.attempt !== null && (from.attempt === 1) === (to.attempt === 1)
  const row = (label: string, show: (s: RunSample) => string | ReturnType<typeof html> | null | undefined, delta?: string) => html`
    <tr><th scope="row">${label}</th><td>${show(from) ?? unknown}</td><td>${show(to) ?? unknown}</td><td>${delta ?? '—'}</td></tr>
  `
  const measure = (label: string, pick: (s: RunSample) => number | undefined | null,
    format = count, compare = true) => {
    const before = pick(from)
    const after = pick(to)
    const show = (s: RunSample) => { const value = pick(s); return value == null ? null : format(value) }
    if (!compare || before == null || after == null) return row(label, show)
    const diff = after - before
    return row(label, show, (diff > 0 ? '+' : diff < 0 ? '−' : '') + format(Math.abs(diff)))
  }
  const approvals = ({ gate }: RunSample) => gate && `승인 ${gate.approved} · 거절 ${gate.rejected} · 대기 ${gate.pending}${partial(gate.partial)}`
  const tools = ({ tools: t }: RunSample) => t && `총 ${t.count} · 성공 ${t.successes} · 실패 ${t.failures}${partial(t.partial)}`
  const peers = ({ swarm }: RunSample) => swarm && `위임 ${swarm.dispatched} · 회신 ${swarm.answered}${partial(swarm.partial)}`
  const match = matchingBlocks(from.usage?.blocks, to.usage?.blocks)
  const memory = matchingMemory(from.memory, to.memory)
  const world = matchingMemory(from.world, to.world)
  const versions = (value: typeof memory) => value
    ? `동일 ${value.same} · 버전 변경 ${value.changed} · 선택에만 ${value.added} · 기준에만 ${value.absent}` : unknown
  return html`
    <section className="pb-compare" aria-label="두 실행의 관측값">
      <header><strong>${from.event === to.event ? '같은 사건' : '서로 다른 사건'}</strong>
        <span>${same === null ? '모델 요청 본문 일치 여부 미확인' : same ? '직렬화된 모델 요청 본문 일치' : '직렬화된 모델 요청 본문 다름'}</span>
      </header>
      <table aria-label="기준과 선택한 실행">
        <thead><tr><th>항목</th><th>기준</th><th>선택</th><th>선택 − 기준</th></tr></thead>
        <tbody>
          ${row('Keeper · 전달', names)}
          ${row('수신 턴', turnLabel)}
          ${row('종료', s => turnOutcomeLabel(s.outcome))}
          ${row('시도', s => s.attempt === null ? null : s.attempt === 1 ? '최초' : s.attempt + '번째')}
          ${from.waitPartial || to.waitPartial || from.clockConflict || to.clockConflict
            ? row('시작 대기', s => s.clockConflict ? '시각 순서 불일치'
              : s.wait === null ? null : seconds(s.wait) + (s.waitPartial ? ' · 전달 기준' : ''))
            : measure('시작 대기', s => s.wait, seconds, retries)}
          ${measure('다른 턴과 겹침', s => s.occupied, seconds, retries)}
          ${measure('턴 처리', s => s.runtime, seconds)}
          ${row('승인 기록', approvals)}
          ${measure('최장 판정 대기', s => s.gate?.longest, seconds, false)}
          ${row('도구', tools)}
          ${row('외부 접수 확인', s => s.tools && s.tools.receipts + '건' + partial(s.tools.partial))}
          ${row('모델', s => s.usage?.model)}
          ${row('토큰 범위', s => s.usage && scopes[s.usage.scope])}
          ${measure('입력 토큰', s => s.usage?.input, count, comparable)}
          ${measure('출력 토큰', s => s.usage?.output, count, comparable)}
          ${measure('캐시 읽기', s => s.usage?.cache, count, comparable)}
          ${measure('모델 요청', s => s.usage?.latency, n => count(n) + ' ms', comparable)}
          ${measure('입력 블록 합계', s => s.usage?.bytes, bytes)}
          ${row('위임 작업', peers)}
          ${measure('최대 동시 턴', s => {
            const data = s.swarm
            if (!data || data.partial || data.count === 0 && data.dispatched > 0) return null
            return data.peak
          }, count, false)}
        </tbody>
      </table>
      <p>대기는 전달 또는 앞선 시도 종료부터 잽니다. 도구와 접수는 수신 턴에서 확인된 건수이며 후속 턴은 제외합니다.
        판정 시간은 요청과 결정이 모두 남은 승인만 집계합니다.</p>
      ${(from.clockConflict || to.clockConflict) && html`<p role="note">시각의 순서가 맞지 않는 실행은 대기 시간과 겹친 구간을 계산하지 않습니다.</p>`}
      ${(from.waitPartial || to.waitPartial) && html`<p role="note">조회 범위가 전달 시점까지 닿았는지 확인되지 않으면 전달부터 선택한 턴까지의 시간만 표시합니다. 이전 시도와 겹친 턴이 빠질 수 있습니다.</p>`}
      ${!comparable && html`<p role="note">모델·집계 범위가 같고 입력이 실측된 개별 요청 또는 턴 전체일 때만 토큰 차이를 계산합니다.</p>`}
      <p>본문은 요청 명세의 바이트 수와 해시로 대조합니다. 두 기록의 차이만으로 정책 효과를 판단할 수 없습니다.</p>
      <strong>반복된 구성과 기억</strong>
      <p>같은 종류·크기·해시의 블록 ${match ? match.names.length + '개 · ' + bytes(match.bytes) : unknown}
        ${match?.names.length ? ' (' + match.names.map(id => BLOCK_NAMES[id].label).join(', ') + ')' : ''}</p>
      <p>${CAPTURED_MEMORY_NAMES.memory} · ${versions(memory)}</p>
      <p>${CAPTURED_MEMORY_NAMES.world} · ${versions(world)}</p>
      <p>양쪽의 보관 입력에 기록된 근거 ID와 버전을 대조합니다. 반복된 바이트가 모두 생략 가능하다는 뜻은 아닙니다.</p>
    </section>
  `
}

export function Comparison({ input, view }: { readonly input: ComparisonInput; readonly view: RunContext | null }) {
  const { board: { pinned, pin }, run } = input
  const sample = summarizeRun(run, view)
  const here = pinned && sameRun(pinned, sample)
  const loading = run.calls === undefined || run.gate === undefined
  return html`
    <header>
      <button type="button" className="pb-btn" disabled=${loading} onClick=${() => pin(sample)}>
        ${here ? '기준 갱신' : pinned ? '이 실행을 새 기준으로' : '이 실행을 기준으로 고정'}
      </button>
      ${pinned && html`<button type="button" className="pb-btn" onClick=${() => pin(null)}>비교 닫기</button>`}
    </header>
    ${loading && html`<p role="status">도구·승인 기록을 불러오는 중…</p>`}
    ${pinned && !here ? html`<${ComparisonTable} from=${pinned} to=${sample} />` : html`
      <p role="status">${here ? '기준을 고정했습니다. 전체 기록 보기에서 다른 실행을 선택해 비교하세요.' :
        '기준을 고정하면 다른 사건·수신자·시도와 비교할 수 있습니다.'} 이 연결의 기록을 닫으면 기준이 지워집니다.</p>
    `}
    <${Replay} run=${run} view=${view} />
  `
}
