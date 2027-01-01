import { Children, useId, useState, type ReactNode } from 'react'
import { TimeAgo, toIsoDatetime } from '../../components/common/time-ago'
import { useFollowedReads } from '../../core/followed-reads'
import type { ServerRead } from '../../core/observer-notice'
import { apiReadOnce } from '../../core/transport'
import { formatDuration } from '../../lib/format-time'
import { html } from '../../lib/html'
import { Schema } from '../../lib/wire-schema'
import { continuityWords, count, inputCheckWords, withdrawalWords, workHistory } from './curator-work'
import { useSnapshot } from './use-snapshot'

const PATH = '/api/v1/dashboard/workspace-memory-curator'
const CURATOR_READS: readonly ServerRead[] = ['memory_curator']

const ProgressSchema = Schema.Struct({
  subjects: Schema.NonNegativeInt,
  confirmed: Schema.NonNegativeInt,
})
type Progress = Schema.Schema.Type<typeof ProgressSchema>
const decodeProgress = Schema.decodeUnknownResult(ProgressSchema.pipe(
  Schema.filter<Progress>(p => p.confirmed <= p.subjects),
))

const AssignmentHistorySchema = Schema.Struct({
  since: Schema.String,
  confirmed: Schema.NonNegativeInt,
  batches: Schema.NonNegativeInt,
  outcomes: Schema.optional(Schema.Unknown),
  join_support_gains: Schema.optional(Schema.Unknown),
  latest: Schema.NullOr(Schema.Struct({
    committed_at: Schema.String,
    confirmed: Schema.Int.pipe(Schema.positive()),
  })),
})
type AssignmentHistory = Schema.Schema.Type<typeof AssignmentHistorySchema>
const decodeHistory = Schema.decodeUnknownResult(AssignmentHistorySchema.pipe(
  Schema.filter<AssignmentHistory>(({ since, confirmed, batches, latest }) => {
    if (!toIsoDatetime(since)) return false
    if (!latest) return confirmed === 0 && batches === 0
    if (!toIsoDatetime(latest.committed_at) || batches === 0) return false
    // Every earlier batch had at least one assignment.
    return batches === 1 ? confirmed === latest.confirmed : confirmed - latest.confirmed >= batches - 1
  }),
))

const positiveCount = Schema.Int.pipe(Schema.positive())
const OutcomeSchema = Schema.Union(
  Schema.Struct({
    kind: Schema.Literal('claim_created', 'claim_joined'),
    stage: Schema.Literal('observed', 'consolidated', 'crystallized'),
    confirmed: positiveCount,
  }),
  Schema.Struct({
    kind: Schema.Literal('conflict_created', 'conflict_joined', 'fact_excluded'),
    confirmed: positiveCount,
  }),
)
type AssignmentOutcome = Schema.Schema.Type<typeof OutcomeSchema>
const decodeOutcomes = Schema.decodeUnknownResult(Schema.NonEmptyArray(OutcomeSchema), {
  onExcessProperty: 'error',
})

const CoverageSchema = Schema.Struct({
  original_only: Schema.NonNegativeInt,
  omitted_neighbors: Schema.NonNegativeInt,
  search_problems: Schema.optional(Schema.Unknown),
  search_depths: Schema.optional(Schema.Unknown),
})
type Coverage = Schema.Schema.Type<typeof CoverageSchema>
const decodeDepths = Schema.decodeUnknownResult(Schema.NonEmptyArray(Schema.Struct({
  per_query: positiveCount,
  subjects: positiveCount,
  with_more: Schema.NonNegativeInt,
})))

const QueueSchema = Schema.Struct({
  slot_ids: Schema.NonEmptyArray(Schema.NonEmptyString),
  active: Schema.NonNegativeInt,
  max_slots: Schema.Int.pipe(Schema.positive()),
  already_waiting: Schema.NonNegativeInt,
  queue_class: Schema.Literal('priority', 'standard', 'background'),
  same_class: Schema.NonNegativeInt,
  priority_run_limit: Schema.NullOr(Schema.Int.pipe(Schema.positive())),
})
type Queue = Schema.Schema.Type<typeof QueueSchema>
const WaitSchema = Schema.Struct({
  queues: Schema.NonEmptyArray(QueueSchema.pipe(
    Schema.filter<Queue>(q => q.same_class <= q.already_waiting),
  )),
  held: Schema.NonNegativeInt,
  postponed: Schema.NonNegativeInt,
})

const StageSchema = Schema.Union(
  Schema.Struct({ kind: Schema.Literal('choosing') }),
  Schema.Struct({ kind: Schema.Literal('waiting_for_slot'), at_start: Schema.optional(WaitSchema) }),
  Schema.Struct({ kind: Schema.Literal('measuring', 'http', 'client'), slot_id: Schema.String }),
)

const InventorySchema = Schema.Union(
  Schema.Struct({ kind: Schema.Literal('not_collected', 'collected') }),
  Schema.Struct({
    kind: Schema.Literal('partial'),
    ordinary: Schema.NonNegativeInt,
    source_bound: Schema.NonNegativeInt,
    departures: Schema.NonNegativeInt,
    causes: Schema.optional(Schema.Array(Schema.Struct({
      kind: Schema.NonEmptyString,
      keepers: Schema.Int.pipe(Schema.positive()),
    }))),
  }),
)

const ActivitySchema = Schema.Union(
  Schema.Struct({ kind: Schema.Literal('waiting') }),
  Schema.Struct({ kind: Schema.Literal('reading_stores'), since: Schema.optional(Schema.String) }),
  Schema.Struct({
    kind: Schema.Literal('preparing_request', 'recording_answer'),
    since: Schema.optional(Schema.String),
    facts: Schema.NonNegativeInt,
  }),
  Schema.Struct({
    kind: Schema.Literal('walking_lane'),
    facts: Schema.NonNegativeInt,
    since: Schema.optional(Schema.String),
    stage: Schema.optional(StageSchema),
    visit: Schema.optional(Schema.Union(
      Schema.Struct({ kind: Schema.Literal('search') }),
      Schema.Struct({
        kind: Schema.Literal('classify'),
        other_sources: Schema.NonNegativeInt,
        coverage: CoverageSchema,
      }),
    )),
  }),
)

const searchProblemWords = new Map<string, string>([
  ['template', '검색어 요청에 쓸 지침을 준비하지 못했습니다.'],
  ['walk_unavailable', '검색어를 요청할 실행 환경을 준비하지 못했습니다.'],
  ['walk_stopped', '검색어 요청 도중 내부 처리가 멈췄습니다.'],
  ['no_candidate', '검색어를 요청할 모델 후보가 없었습니다.'],
  ['http_429', '제공자가 요청을 제한했습니다(HTTP 429).'],
  ['input_limit', '검색어 요청의 입력이 너무 컸습니다.'],
  ['output_limit', '검색어 응답이 출력 한도에서 끊겼습니다.'],
  ['context_limit', '입력과 응답이 모델의 전체 한도에 닿았습니다.'],
  ['refused', '모델이 검색어 요청을 거절했습니다.'],
  ['not_called', '호출하지 않은 모델 후보가 있었습니다.'],
  ['unavailable', '사용할 수 없는 모델 후보가 있었습니다.'],
  ['busy', '요청량이나 사용 한도, 서버 상태 때문에 응답을 받지 못했습니다.'],
  ['timeout', '검색어 요청 시간이 초과됐습니다.'],
  ['lost', '요청을 끝까지 처리했는지 확인하지 못했습니다.'],
  ['incomplete', '모델의 답이 비었거나 끝나지 않았습니다.'],
  ['not_json', '모델의 답을 JSON으로 읽지 못했습니다.'],
  ['invalid_plan', '검색 대상이나 검색어, 조회 건수 등 응답 검사를 통과하지 못했습니다.'],
])

const decodeReasons = Schema.decodeUnknownResult(Schema.NonEmptyArray(Schema.NonEmptyString))

// Validate the optional diagnosis separately. A malformed or unrelated
// extension must not hide the rest of the pass or the current queue.
const decodeInputChecks = Schema.decodeUnknownResult(Schema.Struct({
  reason: Schema.Literal('input_committed'),
  input_checks: Schema.NonEmptyArray(Schema.NonEmptyString),
}))

const PassEndSchema = Schema.Union(
  Schema.Struct({ kind: Schema.Literal('nothing_pending', 'drained', 'lane_silent') }),
  Schema.Struct({
    kind: Schema.Literal('withdrawn'),
    reason: Schema.optional(Schema.String),
    input_checks: Schema.optional(Schema.Unknown),
    continuity_checks: Schema.optional(Schema.Unknown),
  }),
  Schema.Struct({
    kind: Schema.Literal('not_asked'),
    reason: Schema.Literal('off', 'not_configured', 'no_slots', 'not_published', 'replacing'),
    detail: Schema.String,
  }),
  Schema.Struct({ kind: Schema.Literal('host_failed'), detail: Schema.String }),
)

const PhaseSchema = Schema.Struct({
  phase: Schema.Literal('idle', 'queued', 'reading', 'preparing', 'asking', 'recording'),
})

const AnswerSchema = Schema.Struct({
  owner: Schema.NullOr(Schema.Union(PhaseSchema, Schema.Struct({
    pending: Schema.Boolean,
    observation_retry: Schema.optional(Schema.Boolean),
    set_aside: Schema.NonNegativeInt,
    activity: ActivitySchema,
    current_inventory: Schema.optional(Schema.NullOr(InventorySchema)),
    current_progress: Schema.optional(Schema.Unknown),
    assignment_history: Schema.optional(Schema.Unknown),
    work_history: Schema.optional(Schema.Unknown),
    last_pass: Schema.NullOr(Schema.Struct({
      started_at: Schema.optional(Schema.String),
      ended_at: Schema.String,
      inventory: Schema.optional(InventorySchema),
      progress: Schema.optional(Schema.Unknown),
      coverage: Schema.optional(CoverageSchema),
      outcome: Schema.Union(
        Schema.Struct({ kind: Schema.Literal('ended'), classification: PassEndSchema }),
        Schema.Struct({ kind: Schema.Literal('raised'), detail: Schema.String }),
      ),
    })),
  }))),
})

type Answer = Schema.Schema.Type<typeof AnswerSchema>
type Summary = Schema.Schema.Type<typeof PhaseSchema>
type Owner = Exclude<NonNullable<Answer['owner']>, Summary>
type LastPass = NonNullable<Owner['last_pass']>

const decode = Schema.decodeUnknownSync(AnswerSchema)

// A pass may be withdrawn after earlier assignments were recorded.
// Its last request size and the next read's subjects cannot prove progress.
function progress(raw: unknown) {
  const decoded = decodeProgress(raw)
  if (!decoded.ok) return null
  const { subjects, confirmed } = decoded.value
  return { confirmed, view: html`<div className="kn-curator-counts">
    <span>분류 대상 ${count(subjects)}건</span><strong>기록 확인 ${count(confirmed)}건</strong>
  </div>` }
}

// A read can miss whole passes. Only the owner can say how much was recorded.
function assignmentHistory({ since, confirmed, batches, latest }: AssignmentHistory) {
  return html`<div><dt>누적 분류</dt><dd>
    <div className="kn-curator-counts">
      <strong>${count(confirmed)}건 · ${count(batches)}묶음</strong>
      <span><${TimeAgo} timestamp=${since} mode="absolute" /> 시작</span>
    </div>
    ${latest && html`<div className="kn-curator-counts">
      <span>최근 기록 ${count(latest.confirmed)}건</span>
      <${TimeAgo} timestamp=${latest.committed_at} mode="both" />
    </div>`}
  </dd></div>`
}

const outcomeWords = {
  claim_created: '새 주장',
  claim_joined: '주장에 합류',
  conflict_created: '새 충돌',
  conflict_joined: '충돌에 합류',
  fact_excluded: '분류에서 제외',
} satisfies Record<AssignmentOutcome['kind'], string>
const support = {
  observed: { words: '한 Keeper', multiple: false },
  consolidated: { words: '여러 Keeper', multiple: true },
  crystallized: { words: '여러 Keeper와 파일 근거', multiple: true },
} satisfies Record<Extract<AssignmentOutcome, { stage: string }>['stage'], { words: string; multiple: boolean }>

function outcomeKey(row: AssignmentOutcome) {
  return 'stage' in row ? `${row.kind}:${row.stage}` : row.kind
}

// Each confirmed assignment must appear in exactly one count. Reject an
// inconsistent breakdown independently of the receipt and the current pass.
function outcomeRows(
  { confirmed, outcomes, join_support_gains: gains }: AssignmentHistory,
  id: string,
  expanded: boolean,
  toggle: () => void,
) {
  if (outcomes === undefined || (confirmed === 0 && Array.isArray(outcomes) && outcomes.length === 0)) return null
  const rows = decodeOutcomes(outcomes)
  const unavailable = html`<div><dt>누적 내역</dt><dd>분류별 건수를 확인할 수 없습니다.</dd></div>`
  if (!rows.ok || !Number.isSafeInteger(confirmed)) return unavailable
  const unique = new Set(rows.value.map(outcomeKey))
  if (unique.size !== rows.value.length
    || rows.value.reduce((total, row) => total + row.confirmed, 0) !== confirmed) return unavailable
  let claims = 0
  let multiple = 0
  let joins = 0
  let joinsWithPeers = 0
  for (const row of rows.value) {
    if ('stage' in row) {
      claims += row.confirmed
      if (support[row.stage].multiple) multiple += row.confirmed
      if (row.kind === 'claim_joined') {
        joins += row.confirmed
        if (support[row.stage].multiple) joinsWithPeers += row.confirmed
      }
    }
  }
  // The locked ledger compares supporters before and after each batch.
  // Joining an already multi-Keeper claim need not add another Keeper.
  const supportChange = gains === undefined || joins === 0 ? null
    : typeof gains === 'number' && Number.isSafeInteger(gains) && gains >= 0 && gains <= joinsWithPeers
      ? html`<div className="kn-curator-counts" role="group" aria-label="주장별 지지 변화">
          <span>합류 ${count(joins)}건</span>
          <strong>새 지지 ${count(gains)}건</strong>
        </div>`
      : html`<div>지지 Keeper 추가 건수를 확인할 수 없습니다.</div>`
  return html`<div><dt>누적 내역</dt><dd>
    ${supportChange}
    <button type="button" className="btn-ghost kn-btn-compact kn-curator-toggle"
      aria-expanded=${expanded} aria-controls=${expanded ? id : undefined} onClick=${toggle}>
      <span aria-hidden="true">${expanded ? '▾' : '▸'}</span>
      <span>${claims > 0
        ? html`주장 분류 ${count(claims)}건 중 여러 Keeper 근거 ${count(multiple)}건`
        : html`충돌·제외 ${count(confirmed)}건`}</span>
    </button>
    ${expanded && html`<div id=${id}>
      <ul className="kn-curator-outcomes" aria-label="확정 당시 분류 내역">
        ${rows.value.map(row => html`<li key=${outcomeKey(row)}>
          <span>${outcomeWords[row.kind]}${'stage' in row && ` · ${support[row.stage].words}`}</span>
          <strong>${count(row.confirmed)}건</strong>
        </li>`)}
      </ul>
      <span>묶음을 기록할 때의 근거입니다. 같은 주장에 속한 기억도 각각 셉니다.</span>
      ${supportChange && html`<div>남아 있는 근거에 같은 Keeper가 보태면 합류만 늘어납니다. 마지막 근거가 사라진 뒤 다시 합류하면 새 지지도 늘어납니다.</div>`}
    </div>`}
  </dd></div>`
}

function observations(label: string, codes: readonly string[], words: ReadonlyMap<string, string>) {
  const reasons = new Set(codes.map(code => words.has(code) ? code : undefined))
  return html`<ul className="kn-curator-limits" aria-label=${label}>
    ${Array.from(reasons, code => html`<li key=${code ?? 'unknown'}>
      ${code === undefined ? '이 버전에서 표시할 수 없는 사유가 있습니다.' : words.get(code)}
    </li>`)}
  </ul>`
}

// The server counts each searched subject once, grouped by limit in
// ascending order. A direct classification can have no search at all.
function searchDepths(coverage: Coverage, label: string, maximum?: number) {
  const decoded = decodeDepths(coverage.search_depths)
  if (!decoded.ok) return null
  let searched = 0
  let more = 0
  let prior = 0
  for (const { per_query, subjects, with_more } of decoded.value) {
    if (!Number.isSafeInteger(per_query) || per_query <= prior || with_more > subjects) return null
    searched += subjects
    more += with_more
    prior = per_query
  }
  if (!Number.isSafeInteger(searched) || searched < coverage.original_only ||
      (maximum !== undefined && searched > maximum)) return null
  return html`<details className="kn-curator-depths">
    <summary>검색 범위 · ${more
      ? html`${count(searched)}건 중 ${count(more)}건에 추가 일치`
      : html`${count(searched)}건 모두 한도 이내`}</summary>
    <table aria-label=${label + ' 검색 범위'}>
      <thead><tr><th scope="col">검색어당 한도</th><th scope="col">대상 기억</th><th scope="col">추가 일치</th></tr></thead>
      <tbody>${decoded.value.map(row => html`<tr key=${row.per_query}>
        <th scope="row">${count(row.per_query)}건</th>
        <td>${count(row.subjects)}건</td><td>${count(row.with_more)}건</td>
      </tr>`)}</tbody>
    </table>
    <span>검색어 하나라도 한도 밖에 일치하는 원문이 더 있으면 그 기억을 한 번 셉니다. 다른 검색어로 이미 찾은 원문일 수 있습니다.</span>
  </details>`
}

function limits(coverage: Coverage | undefined, label: string, maximum?: number) {
  if (!coverage) return null
  const { original_only, omitted_neighbors } = coverage
  const depths = searchDepths(coverage, label, maximum)
  if (original_only === 0 && omitted_neighbors === 0 && !depths) return null
  const problems = decodeReasons(coverage.search_problems)
  return html`<div className="kn-curator-limits">
    ${depths}
    ${original_only > 0 && html`<span>검색어를 만들지 못한 기억 ${count(original_only)}건은 원문으로만 찾았습니다.</span>`}
    ${original_only > 0 && problems.ok && observations(label + '에서 원문만 검색한 이유', problems.value, searchProblemWords)}
    ${omitted_neighbors > 0 && html`<span>입력 한도로 참고 자료 ${count(omitted_neighbors)}건을 생략했습니다.</span>`}
  </div>`
}

function currentStage(stage: Schema.Schema.Type<typeof StageSchema>) {
  switch (stage.kind) {
    case 'choosing': return '사용할 모델을 고르고 있습니다.'
    case 'waiting_for_slot': return '모델을 사용할 수 있을 때까지 기다리고 있습니다.'
    case 'measuring': return '입력 크기를 확인하고 있습니다.'
    case 'http': return '모델에 요청을 시작했습니다.'
    case 'client': return '클라이언트를 실행하고 있습니다.'
  }
}

const admissionClassWords: Record<Queue['queue_class'], string> = {
  priority: '우선', standard: '일반', background: '백그라운드',
}

function identifiers(label: string, ids: readonly string[]) {
  return html`<details className="kn-curator-ids">
    <summary>${label}</summary>
    ${ids.map((id, i) => html`<code key=${i}>${id}</code>`)}
  </details>`
}

// Several models can share one account or endpoint. Only the actual
// admission decision knows which queues were occupied on this attempt.
function queueDetails({ queues, held, postponed }: Schema.Schema.Type<typeof WaitSchema>) {
  return html`<div key="queues">
    <dt>대기 직전</dt>
    <dd>
      <ul className="kn-curator-queues" aria-label="대기 직전의 실행 대기열">
        ${queues.map((queue, i) => html`<li key=${i}>
          <strong>사용 중 ${count(queue.active)} / ${count(queue.max_slots)}자리 · 기존 대기 ${count(queue.already_waiting)}건</strong>
          <span>같은 등급(${admissionClassWords[queue.queue_class]}) 대기 ${count(queue.same_class)}건</span>
          <span>연속 우선 배정 한도 ${queue.priority_run_limit === null
            ? '없음'
            : html`${count(queue.priority_run_limit)}회`}</span>
          ${identifiers('대기 중인 모델 후보 ID', queue.slot_ids)}
        </li>`)}
      </ul>
      <div className="kn-curator-limits">
        <span>대기 시작 당시의 수치로, 다른 작업도 포함합니다.</span>
        ${held > 0 && html`<span>재시도 시각 전이라 건너뛴 후보 ${count(held)}개</span>`}
        ${postponed > 0 && html`<span>이번 순서에서 미룬 후보 ${count(postponed)}개</span>`}
      </div>
    </dd>
  </div>`
}

const causeWords = new Map<string, string>([
  ['snapshot_read_failed', '저장본 읽기 실패'],
  ['history_read_failed', '변경 이력 읽기 실패'],
  ['history_incomplete', '변경 이력 일부 미확인'],
  ['history_unreadable_entries', '판독할 수 없는 변경 기록'],
  ['history_head_unconfirmed', '저장본과 대조할 마지막 기록 미확인'],
  ['history_sequence_unconfirmed', '변경 이력의 연속성 미확인'],
  ['store_mismatch', '저장본과 변경 이력 불일치'],
  ['writer_busy', '기록 작업이 처리 중'],
  ['writer_changed', '읽는 사이에 기록 상태 변경'],
  ['writer_stopped', '기록 작업 중단'],
  ['writer_offline', '읽는 시점에 기록 작업 없음'],
  ['writer_not_started', '기록 작업 시작 전'],
  ['writer_booting', '기록 작업 준비 중'],
  ['writer_retired', '기록 작업 종료'],
  ['writer_snapshot_mismatch', '기록 작업이 확인한 저장본과 다름'],
  ['writer_history_mismatch', '기록 작업이 확인한 이력과 다름'],
  ['unconfirmed', '자료 확인 불가'],
])

// Counting a Keeper once per cause can give a different total from
// counting once per store. Neither breakdown is a count of lost facts.
function inventoryRow(pass: 'current' | 'previous', inventory: Owner['current_inventory']) {
  const when = pass === 'current' ? '이번 수집' : '직전 수집'
  if (inventory?.kind === 'not_collected') {
    return html`<div key=${pass}><dt>${when}</dt><dd><span role="status">기억 목록을 읽지 못했습니다.</span></dd></div>`
  }
  if (inventory?.kind === 'collected' && pass === 'current') {
    return html`<div key=${pass}><dt>${when}</dt><dd>확인하지 못한 자료가 없습니다.</dd></div>`
  }
  if (inventory?.kind !== 'partial') return null
  const { ordinary, source_bound, departures, causes } = inventory
  return html`<div key=${pass}>
    <dt>${when}</dt>
    <dd>
      <span role="status" className="kn-curator-limits">
        <span className="kn-curator-gaps">
          <strong className="kn-curator-warning">미확인 자료</strong>
          ${ordinary > 0 && html`<span>일반 기억 · Keeper ${count(ordinary)}명</span>`}
          ${source_bound > 0 && html`<span>파일에 연결된 기억 · Keeper ${count(source_bound)}명</span>`}
          ${departures > 0 && html`<span>보관·병합 등 변경 이력 · Keeper ${count(departures)}명</span>`}
        </span>
        ${departures > 0 && html`<span>이력을 확인하지 못했다는 이유만으로 이전 근거를 철회하지 않습니다.</span>`}
      </span>
      ${causes && causes.length > 0 && html`<div className="kn-curator-limits">
        <strong>사유별 Keeper 수 · 중복 가능</strong>
        ${causes.map(({ kind, keepers }, i) => html`<span key=${i}>
          ${causeWords.get(kind) ?? '기타 사유'} · ${count(keepers)}명
        </span>`)}
      </div>`}
    </dd>
  </div>`
}

function doing({ activity, pending, observation_retry }: Owner) {
  switch (activity.kind) {
    case 'waiting':
      if (pending) return '곧 시작합니다.'
      if (observation_retry) return '다음 점검 때 다시 시도합니다.'
      return '새 기억을 기다리고 있습니다.'
    case 'reading_stores': return 'Keeper들의 기억을 읽고 있습니다.'
    case 'preparing_request': return `분류를 기다리는 기억 ${activity.facts}건에서 모델에 보낼 자료를 고르고 있습니다.`
    case 'walking_lane': {
      const { visit, facts, stage } = activity
      if (stage && visit) {
        return html`<span>
          기억 ${count(facts)}건 ${visit.kind === 'search' ? '검색어 선택' : '분류'} · ${currentStage(stage)}
        </span>`
      }
      if (visit?.kind === 'search') {
        return html`<span>기억 ${count(facts)}건과 대조할 원문을 찾기 위해 검색어를 고르고 있습니다.</span>`
      }
      if (visit?.kind === 'classify') {
        return html`<span>기억 ${count(facts)}건을 분류하고 있습니다.</span>`
      }
      return `기억 ${facts}건을 모델에 묻는 단계입니다.`
    }
    case 'recording_answer': return `기억 ${activity.facts}건의 분류를 적고 있습니다.`
  }
}

function elapsed(last: LastPass) {
  if (!last.started_at) return null
  const seconds = (Date.parse(last.ended_at) - Date.parse(last.started_at)) / 1000
  if (!Number.isFinite(seconds) || seconds <= 0) return null
  return html`<time dateTime=${`PT${seconds}S`}> · ${formatDuration(seconds)} 소요</time>`
}

function inputWithdrawal(checks: readonly string[], continuity: unknown) {
  const details = checks.includes('continuity') && decodeReasons(continuity)
  return html`이전 요청을 거두었습니다.
    ${observations('직전 요청을 거둔 이유', checks, inputCheckWords)}
    ${details && details.ok && observations('저장 이력을 확인하지 못한 이유', details.value, continuityWords)}`
}

/** The prior pass and the active request can have different coverage. */
function ending(last: LastPass): { readonly words: ReactNode; readonly well: boolean } {
  const { outcome } = last
  if (outcome.kind === 'raised') return { words: `도중에 멈췄습니다. ${outcome.detail}`, well: false }
  const { classification } = outcome
  switch (classification.kind) {
    case 'drained': return { words: '읽은 기억의 검토를 마쳤습니다.', well: true }
    case 'nothing_pending': return { words: '읽은 기억 중 새로 분류할 항목이 없었습니다.', well: true }
    case 'withdrawn': {
      const details = decodeInputChecks(classification)
      return {
        words: details.ok ? inputWithdrawal(details.value.input_checks, classification.continuity_checks)
          : withdrawalWords.get(classification.reason ?? '') ?? '조건이 바뀌어 진행 중이던 요청을 거두었습니다.',
        well: true,
      }
    }
    case 'lane_silent': return { words: '정리에 사용할 모델 응답을 얻지 못했습니다.', well: false }
    case 'not_asked':
      if (turnedOff(last)) {
        return { words: '분류 기능이 꺼져 있었습니다.', well: true }
      }
      return classification.reason === 'replacing'
        ? { words: '모델 순서를 바꾸는 중이라 묻지 않았습니다.', well: true }
        : { words: `모델에 묻지 못했습니다. ${classification.detail}`, well: false }
    case 'host_failed': return { words: `정리에 실패했습니다. ${classification.detail}`, well: false }
  }
}

/** A new workspace does not run this job until someone turns it on, so that is no failure. */
function turnedOff(last: LastPass | null): boolean {
  if (last === null || last.outcome.kind !== 'ended') return false
  const { classification } = last.outcome
  return classification.kind === 'not_asked'
    && (classification.reason === 'off' || classification.reason === 'not_configured')
}

const phaseWords: Record<Summary['phase'], string> = {
  idle: '지금은 공유 기억을 정리하고 있지 않습니다.',
  queued: '곧 공유 기억 정리를 시작합니다.',
  reading: '공유할 수 있는 기억을 읽고 있습니다.',
  preparing: '공유 기억을 정리할 자료를 준비하고 있습니다.',
  asking: '모델을 통해 공유 기억을 정리하는 단계입니다.',
  recording: '공유 기억 정리 결과를 기록하고 있습니다.',
}

function readStatus(signal: AbortSignal) {
  return apiReadOnce<Answer>({ method: 'GET', path: PATH, cache: 'no-store' }, { signal, decode })
}

// A pass can change without a World write. Both views follow this read
// directly, even on reconnect when the map may fail to load. A diagnostic
// may no longer belong to this reader, so clear it for every fresh read.
export function CuratorStatus() {
  // Preserve only the disclosure choice across fresh reads. The rows and
  // their counts always come from the currently authorized response.
  const [expanded, setExpanded] = useState(false)
  const outcomesId = useId()
  const [workExpanded, setWorkExpanded] = useState(false)
  const workId = useId()
  const [reading, refresh] = useSnapshot(readStatus)
  useFollowedReads(CURATOR_READS, refresh)
  const busy = reading.kind === 'loading'
  const line = (words: ReactNode, well = true, details: ReactNode = null) => html`
    <div className=${well ? 'kn-curator-status' : 'kn-curator-status kn-notice kn-notice--warn'} aria-busy=${busy}>
      <strong>${words}</strong>
      <button type="button" className="btn-ghost kn-btn-compact" aria-disabled=${busy} onClick=${busy ? undefined : refresh}
        aria-label="공유 기억 정리 상태 새로고침">상태 새로고침</button>
      ${details}
    </div>`
  if (busy) return line('공유 기억 정리 상태를 확인하고 있습니다.')
  if (reading.kind !== 'value') {
    const detail = reading.kind === 'failed' ? reading.error.message : reading.reason
    return line(`공유 기억 정리 상태를 읽지 못했습니다. ${detail ?? ''}`, false)
  }
  const { owner } = reading.data
  if (owner === null) return line('이 서버에는 지금 공유 기억을 정리하는 작업이 없습니다.')
  if ('phase' in owner) return line(html`<span role="status">${phaseWords[owner.phase]}</span>`)
  const last = owner.last_pass
  const gaps = inventoryRow('previous', last?.inventory)
  const previousProgress = progress(last?.progress)
  const history = decodeHistory(owner.assignment_history)
  const off = turnedOff(last) && owner.activity.kind === 'waiting' && !owner.pending
  // Turning off model classification leaves the inventory check running.
  const retryRead = off && owner.observation_retry
  const title = off ? '공유 기억 분류가 꺼져 있습니다.' : doing(owner)
  if (!gaps && off && !previousProgress && !retryRead && !history.ok) return line(title)
  const end = last && ending(last)
  const walk = owner.activity.kind === 'walking_lane' ? owner.activity : null
  const active = owner.activity.kind === 'waiting' ? null : owner.activity
  const stage = walk?.stage
  const visit = walk?.visit
  const current = active ? owner.current_inventory : null
  const currentProgress = active && progress(owner.current_progress)
  const details = Children.toArray([
    active?.since && html`<div key="start">
      <dt>단계 시작</dt><dd><${TimeAgo} timestamp=${active.since} mode="both" /></dd>
    </div>`,
    visit?.kind === 'classify' && html`<div key="coverage">
      <dt>비교 자료</dt><dd>다른 원문 ${count(visit.other_sources)}건${limits(visit.coverage, '이번 분류', walk?.facts)}</dd>
    </div>`,
    stage && 'slot_id' in stage && html`<div key="target">
      <dt>실행 대상</dt><dd>${identifiers(stage.kind === 'client' ? '클라이언트 ID' : '모델 후보 ID', [stage.slot_id])}</dd>
    </div>`,
    stage?.kind === 'waiting_for_slot' && stage.at_start && queueDetails(stage.at_start),
    inventoryRow('current', current),
    retryRead && html`<div key="retry">
      <dt>다음 점검</dt><dd><span role="note">확인하지 못한 자료를 다시 읽습니다.</span></dd>
    </div>`,
    active && owner.pending && html`<div key="pending"><dt>다음 정리</dt><dd>대기 중입니다.</dd></div>`,
    gaps,
    owner.set_aside > 0 && html`<div key="set-aside">
      <dt>보류</dt><dd>모든 모델이 거절한 기억 ${count(owner.set_aside)}건을 빼 두었습니다.</dd>
    </div>`,
  ])
  const well = current ? current.kind === 'collected' : !gaps && (end?.well ?? true)
  return line(title, well, html`
    <div className="kn-curator-report">
      <dl aria-label="공유 기억 분류 기록">
        ${currentProgress && html`<div><dt>이번 정리</dt><dd>${currentProgress.view}</dd></div>`}
        ${history.ok && assignmentHistory(history.value)}
        ${history.ok && workHistory(owner.work_history, history.value.since, workId, workExpanded,
          () => setWorkExpanded(value => !value))}
        ${history.ok && outcomeRows(history.value, outcomesId, expanded, () => setExpanded(value => !value))}
        <div><dt className=${end && !end.well ? 'kn-curator-warning' : undefined}>직전 정리</dt><dd>${last && end
          ? html`${previousProgress?.view}
              <${TimeAgo} timestamp=${last.ended_at} /> 종료${elapsed(last)} · ${end.words}
              ${limits(last.coverage, '직전 정리', previousProgress?.confirmed)}`
          : '아직 끝난 정리가 없습니다.'}</dd></div>
      </dl>
      ${details.length > 0 && html`<dl aria-label="공유 기억 정리 상세">${details}</dl>`}
    </div>
  `)
}
