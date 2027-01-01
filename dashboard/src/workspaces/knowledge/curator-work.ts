import { formatDurationCompound, SECONDS_PER_MINUTE } from '../../lib/format-time'
import { html } from '../../lib/html'
import { isCount, isRecord } from '../../lib/type-guards'
import { Schema } from '../../lib/wire-schema'

export const count = (n: number) => html`<data value=${n}>${n.toLocaleString('ko-KR')}</data>`

// A newer server may add reasons. Keep the counts and stage usable
// without displaying unrecognised wire values as diagnoses.
export const withdrawalWords = new Map<string, string>([
  ['read_scope_changed', '기억을 읽을 수 있는 범위가 달라져 요청을 거두었습니다.'],
  ['pass_retired', '정리 작업이 중단되거나 새로 시작되어 이전 요청을 거두었습니다.'],
  ['lane_changed', '정리에 사용할 모델 구성이 바뀌어 요청을 거두었습니다.'],
  ['input_committed', '참고한 기억 저장소에서 쓰기 알림을 받아 요청을 거두었습니다.'],
])

export const inputCheckWords = new Map<string, string>([
  ['subject', '분류하려던 기억이 변경 대상에 포함됐습니다.'],
  ['neighbor', '비교하려고 찾은 원문이 변경 대상에 포함됐습니다.'],
  ['conflict', '인용한 충돌에 같은 기록들이 남았는지 확인할 수 없었습니다.'],
  ['previous_claims', '이전 주장과의 연결이 유지됐는지 확인할 수 없었습니다.'],
  ['continuity', '일반 기억의 저장 이력이 이어지는지 확인할 수 없었습니다.'],
  ['source_bound', '파일에 연결된 기억의 저장소가 갱신됐습니다.'],
])

export const continuityWords = new Map<string, string>([
  ['read_unverified', '읽은 기억의 기준 버전을 확인할 수 없었습니다.'],
  ['notice_without_proof', '쓰기 알림에 저장 전후를 대조할 정보가 없었습니다.'],
  ['disconnected_notices', '수집 중 받은 쓰기 알림의 앞뒤 버전이 이어지지 않았습니다.'],
  ['read_outside_chain', '수집 중 받은 쓰기 알림에서 읽은 버전을 찾지 못했습니다.'],
  ['predecessor_mismatch', '수집 후 받은 쓰기 알림의 이전 버전이 마지막으로 확인한 버전과 달랐습니다.'],
])

const searchRejectionWords = new Map<string, string>([
  ['wrong_count', '검색 계획 수가 요청한 기억 수와 다릅니다.'],
  ['wrong_shape', '응답 형식이나 개별 항목의 값이 요청 조건과 다릅니다.'],
  ['repeated_subject', '같은 기억의 검색 계획이 두 번 이상 들어왔습니다.'],
  ['null_character', '대체 검색어에 널 문자가 있습니다.'],
  ['alternative_bytes', '한 기억의 대체 검색어를 합친 크기가 바이트 한도를 넘었습니다.'],
  ['alternative_words', '한 기억의 대체 검색어를 합친 단어 수가 한도를 넘었습니다.'],
  ['result_limit', '원문과 대체 검색어로 요청한 결과 수의 합이 한도를 넘었습니다.'],
])

const counter = Schema.declare(isCount)
const WalkSchema = Schema.Struct({
  dispatched: counter,
  granted: counter,
  stopped: counter,
  wait_ms: Schema.Finite.pipe(Schema.filter<number>(ms => ms >= 0)),
})
type Walk = Schema.Schema.Type<typeof WalkSchema>
const completed = WalkSchema.pipe(Schema.filter<Walk>(w =>
  w.granted > 0 || w.stopped > 0 || w.wait_ms === 0,
))

const decodeWalks = Schema.decodeUnknownResult(Schema.Struct({
  since: Schema.String,
  search: completed,
  classify: completed,
}))

// A newer server can report another reason. Validate each count and
// keep the keys out of the labels, including when one is unknown.
type Counts = Readonly<Record<string, number>>
const counts = Schema.declare((raw): raw is Counts => isRecord(raw)
  && Object.entries(raw).every(([key, n]) => key.length > 0 && isCount(n) && n > 0))
const RetirementSchema = Schema.Struct({
  search_reuses: counter,
  search_rejections: Schema.optional(Schema.Unknown),
  withdrawals: counts,
  input_checks: counts,
  continuity_checks: counts,
})
type Retirement = Schema.Schema.Type<typeof RetirementSchema>
const total = (rows: Counts) => Object.values(rows).reduce((sum, n) => sum + n, 0)

// A reader can reject a JSON answer while the walk is still running.
// Its dispatch will enter the totals only at the end of that walk.
const decodeRejections = Schema.decodeUnknownResult(
  counts.pipe(Schema.filter<Counts>(rows => Number.isSafeInteger(total(rows)))),
)

// Each failed check occurs at most once per affected pass. A pass may
// have multiple failures, so their sum can exceed the number of passes.
function covers(rows: Counts, passes: number) {
  return total(rows) >= passes && Object.values(rows).every(n => n <= passes)
}

const decodeRetirements = Schema.decodeUnknownResult(RetirementSchema.pipe(Schema.filter<Retirement>(w => {
  const changed = w.withdrawals.input_committed ?? 0
  return Number.isSafeInteger(total(w.withdrawals))
    && w.search_reuses <= changed
    && covers(w.input_checks, changed)
    && covers(w.continuity_checks, w.input_checks.continuity ?? 0)
})))

function totalWait(ms: number) {
  if (ms > 0 && ms < 1000) return '1초 미만'
  const seconds = Math.round(ms / 1000)
  const duration = formatDurationCompound(seconds)
  const rest = seconds % SECONDS_PER_MINUTE
  return seconds >= SECONDS_PER_MINUTE && rest > 0 ? `${duration} ${rest}초` : duration
}

function walkRow(label: string, walk: Walk) {
  const { dispatched, wait_ms, granted, stopped } = walk
  return html`<tr>
    <th scope="row">${label}</th>
    <td>${count(dispatched)}</td>
    <td><data value=${wait_ms}>${totalWait(wait_ms)}</data></td>
    <td>${count(granted)}</td>
    <td>${count(stopped)}</td>
  </tr>`
}

function reasons(label: string, rows: Counts, words: ReadonlyMap<string, string>) {
  const entries = Object.entries(rows)
  if (entries.length === 0) return null
  const named = entries.filter(([key]) => words.has(key))
  return html`<div className="kn-curator-checks">
    <strong>${label}</strong>
    <ul className="kn-curator-outcomes" aria-label=${label}>
      ${named.map(([key, n]) => html`<li key=${key}>
        <span>${words.get(key)}</span><strong>${count(n)}회</strong>
      </li>`)}
      ${named.length < entries.length && html`<li>이 버전에서 설명할 수 없는 사유가 있습니다.</li>`}
    </ul>
  </div>`
}

export function workHistory(raw: unknown, since: string, id: string, expanded: boolean, toggle: () => void) {
  if (raw === undefined) return null
  const walks = decodeWalks(raw)
  if (!walks.ok) return html`<div><dt>누적 실행</dt><dd>호출과 대기 수치를 확인할 수 없습니다.</dd></div>`
  if (walks.value.since !== since) {
    return html`<div><dt>누적 실행</dt><dd>실행 기록과 분류 기록의 시작 시각이 다릅니다.</dd></div>`
  }
  const retired = decodeRetirements(raw)
  return html`<div className="kn-curator-work"><dt>누적 실행</dt><dd>
    <table aria-label="검색어 생성과 분류의 호출 및 대기">
      <thead><tr>
        <th scope="col">작업</th><th scope="col">호출</th><th scope="col">대기 합계</th>
        <th scope="col">대기 후 배정</th><th scope="col">대기 중단</th>
      </tr></thead>
      <tbody>${walkRow('검색어 생성', walks.value.search)}${walkRow('분류', walks.value.classify)}</tbody>
    </table>
    ${retired.ok ? retirements(retired.value, id, expanded, toggle) : '재사용과 철회 횟수를 확인할 수 없습니다.'}
  </dd></div>`
}

function retirements(work: Retirement, id: string, expanded: boolean, toggle: () => void) {
  const rejected = work.search_rejections === undefined ? null : decodeRejections(work.search_rejections)
  return html`
    <div className="kn-curator-counts" role="group" aria-label="검색어 재사용·응답 거절·요청 철회">
      <span>검색어 재사용 ${count(work.search_reuses)}회</span>
      ${rejected?.ok && html`<span>검색 응답 거절 ${count(total(rejected.value))}회</span>`}
      ${rejected && !rejected.ok && html`<span>검색 응답 거절 횟수를 확인할 수 없습니다.</span>`}
      <button type="button" className="btn-ghost kn-btn-compact kn-curator-toggle"
        aria-expanded=${expanded} aria-controls=${expanded ? id : undefined} onClick=${toggle}>
        <span aria-hidden="true">${expanded ? '▾' : '▸'}</span>
        <span>철회 ${count(total(work.withdrawals))}회 · 집계 상세</span>
      </button>
    </div>
    ${expanded && html`<div id=${id} className="kn-curator-work-detail">
      <p>호출은 모델에 요청을 보내거나 클라이언트를 실행한 횟수입니다. 실패한 호출도 실행이 끝나면 포함됩니다.</p>
      <p>여러 계정에 동시에 대기해도 한 번으로 셉니다. 자리를 받거나 중단된 대기만 합산합니다.</p>
      ${rejected?.ok && total(rejected.value) > 0 && html`
        ${reasons('검색 응답 거절 사유', rejected.value, searchRejectionWords)}
        <p>검색 계획을 담은 JSON 응답마다 처음 실패한 조건을 한 번 셉니다. 호출이 끝나기 전에 거절이 먼저 표시될 수 있습니다. 다음 모델이 성공해도 앞선 거절은 남습니다.</p>
      `}
      ${reasons('철회 사유', work.withdrawals, withdrawalWords)}
      ${work.withdrawals.input_committed && html`<p>한 번의 철회에서 여러 검사가 실패할 수 있습니다.</p>`}
      ${reasons('입력 확인 실패', work.input_checks, inputCheckWords)}
      ${reasons('저장 이력 확인 실패', work.continuity_checks, continuityWords)}
    </div>`}
  `
}
