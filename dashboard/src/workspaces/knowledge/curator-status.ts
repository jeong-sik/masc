import { useCallback, useEffect, useState } from 'react'
import { TimeAgo } from '../../components/common/time-ago'
import { type ApiError, apiReadOnce } from '../../core/transport'
import { html } from '../../lib/html'
import type { Result } from '../../lib/result'
import { useLatestRead } from '../../lib/use-request'
import { Schema } from '../../lib/wire-schema'

const PATH = '/api/v1/dashboard/workspace-memory-curator'

const CoverageSchema = Schema.Struct({
  original_only: Schema.NonNegativeInt,
  omitted_neighbors: Schema.NonNegativeInt,
})

const StageSchema = Schema.Union(
  Schema.Struct({ kind: Schema.Literal('choosing', 'waiting_for_slot') }),
  Schema.Struct({ kind: Schema.Literal('measuring', 'http', 'client'), slot_id: Schema.String }),
)

const InventorySchema = Schema.Union(
  Schema.Struct({ kind: Schema.Literal('not_collected', 'collected') }),
  Schema.Struct({
    kind: Schema.Literal('partial'),
    ordinary: Schema.NonNegativeInt,
    source_bound: Schema.NonNegativeInt,
    departures: Schema.NonNegativeInt,
  }),
)

const ActivitySchema = Schema.Union(
  Schema.Struct({ kind: Schema.Literal('waiting', 'reading_stores') }),
  Schema.Struct({
    kind: Schema.Literal('preparing_request', 'recording_answer'),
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

const PassEndSchema = Schema.Union(
  Schema.Struct({ kind: Schema.Literal('nothing_pending', 'drained', 'lane_silent', 'withdrawn') }),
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
    last_pass: Schema.NullOr(Schema.Struct({
      ended_at: Schema.String,
      inventory: Schema.optional(InventorySchema),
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

const count = (n: number) => html`<data value=${n}>${n}</data>`

function limits(coverage: Schema.Schema.Type<typeof CoverageSchema> | undefined) {
  if (!coverage) return null
  const { original_only, omitted_neighbors } = coverage
  if (original_only === 0 && omitted_neighbors === 0) return null
  return html`<span>
    ${original_only > 0 && html` 검색어를 만들지 못한 기억 ${count(original_only)}건은 원문으로만 찾았습니다.`}
    ${omitted_neighbors > 0 && html` 입력 한도로 참고 자료 ${count(omitted_neighbors)}건을 생략했습니다.`}
  </span>`
}

function currentStage(stage: Schema.Schema.Type<typeof StageSchema>) {
  switch (stage.kind) {
    case 'choosing': return '사용할 모델을 고르고 있습니다.'
    case 'waiting_for_slot': return '모델을 사용할 수 있을 때까지 기다리고 있습니다.'
    case 'measuring': return html`<span><code>${stage.slot_id}</code>에 보낼 입력 크기를 확인하고 있습니다.</span>`
    case 'http': return html`<span><code>${stage.slot_id}</code>에 요청을 시작했습니다.</span>`
    case 'client': return html`<span><code>${stage.slot_id}</code> 클라이언트를 실행하고 있습니다.</span>`
  }
}

// One Keeper can be missing from several observations. Keep the units separate.
function unread(inventory: LastPass['inventory']) {
  if (inventory?.kind !== 'partial') return null
  const { ordinary, source_bound, departures } = inventory
  return html`<span role="status">
    일부 자료를 확인하지 못했습니다.
    ${ordinary > 0 && html`<span>일반 기억 ${count(ordinary)}곳. </span>`}
    ${source_bound > 0 && html`<span>파일에 연결된 기억 ${count(source_bound)}곳. </span>`}
    ${departures > 0 && html`<span>변경 이력 ${count(departures)}곳. </span>`}
  </span>`
}

function doing({ activity, pending, observation_retry }: Owner) {
  switch (activity.kind) {
    case 'waiting':
      if (pending) return '곧 시작합니다.'
      if (observation_retry) return '다음 점검 때 다시 시도합니다.'
      return '새 기억을 기다리고 있습니다.'
    case 'reading_stores': return 'Keeper들의 기억을 읽고 있습니다.'
    case 'preparing_request': return `기억 ${activity.facts}건을 모델에 물을 준비를 하고 있습니다.`
    case 'walking_lane': {
      const { visit, facts, stage, since } = activity
      if (stage && visit) {
        return html`<span>
          기억 ${count(facts)}건 ${visit.kind === 'search' ? '검색어 선택' : '분류'} · ${currentStage(stage)}
          ${since && html`<span> (단계 시작 <${TimeAgo} timestamp=${since} />)</span>`}
          ${visit.kind === 'classify' && html`<span> 함께 보는 다른 원문은 ${count(visit.other_sources)}건입니다.${limits(visit.coverage)}</span>`}
        </span>`
      }
      if (visit?.kind === 'search') {
        return html`<span>기억 ${count(facts)}건과 대조할 원문을 찾기 위해 검색어를 고르고 있습니다.</span>`
      }
      if (visit?.kind === 'classify') {
        return html`<span>기억 ${count(facts)}건을 분류하고 있습니다.
          함께 보는 다른 원문은 ${count(visit.other_sources)}건입니다.${limits(visit.coverage)}</span>`
      }
      return `기억 ${facts}건을 모델이 분류하고 있습니다.`
    }
    case 'recording_answer': return `기억 ${activity.facts}건의 분류를 적고 있습니다.`
  }
}

/** What follows "마지막 정리(3분 전)", and whether that pass did what it was for. */
function ending(last: LastPass): { readonly words: string; readonly well: boolean } {
  const { outcome } = last
  if (outcome.kind === 'raised') return { words: `는 도중에 멈췄습니다: ${outcome.detail}`, well: false }
  const { classification } = outcome
  switch (classification.kind) {
    case 'drained': return { words: '에서는 읽은 기억의 검토를 마쳤습니다.', well: true }
    case 'nothing_pending': return { words: '에서 읽은 기억 중 새로 분류할 항목이 없었습니다.', well: true }
    case 'withdrawn': return { words: '에서는 조건이 바뀌어 진행 중이던 요청을 거두었습니다.', well: true }
    case 'lane_silent': return { words: '에서는 모델이 답하지 않았습니다.', well: false }
    case 'not_asked':
      if (turnedOff(last)) {
        return { words: '에서는 분류 기능이 꺼져 있었습니다.', well: true }
      }
      return classification.reason === 'replacing'
        ? { words: '에서는 모델 순서를 바꾸는 중이라 묻지 않았습니다.', well: true }
        : { words: `에서는 모델에 묻지 못했습니다: ${classification.detail}`, well: false }
    case 'host_failed': return { words: `는 실패했습니다: ${classification.detail}`, well: false }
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

/**
 * One line: what the job that sorts the shared memory is doing, and how its
 * last pass ended. It reads again with each reading of the shared memory, whose
 * time is `readAt`: a pass that failed leaves that memory as it was.
 */
export function CuratorStatus({ readAt }: { readonly readAt: number }) {
  const { run, loading } = useLatestRead()
  const [snapshot, setSnapshot] = useState<{
    readonly readAt: number
    readonly answer: Result<Answer, ApiError>
  } | null>(null)
  const refresh = useCallback(() => {
    void run(async (signal, wanted) => {
      const answer = await apiReadOnce({ method: 'GET', path: PATH, cache: 'no-store' }, { signal, decode })
      if (wanted()) setSnapshot({ readAt, answer })
    })
  }, [run, readAt])
  useEffect(refresh, [refresh])

  if (snapshot === null) return null
  const busy = snapshot.readAt !== readAt || loading
  const line = (words: unknown, well = true) => html`
    <p className=${well ? 'kn-curator-status kn-row-meta' : 'kn-curator-status kn-notice kn-notice--warn'} aria-busy=${busy}>
      <span>${words}</span>
      <button type="button" className="btn-ghost kn-btn-compact" aria-disabled=${busy} onClick=${busy ? undefined : refresh}
        aria-label="공유 기억 정리 상태 새로고침">상태 새로고침</button>
    </p>`
  // An earlier diagnostic may no longer belong to the reader. Withdraw
  // it in the render that requests a fresh observation, before the effect.
  if (busy) return line('공유 기억 정리 상태를 확인하고 있습니다.')
  const reading = snapshot.answer
  if (!reading.ok) return line(`공유 기억 정리의 상태를 읽지 못했습니다: ${reading.error.message}`, false)
  const { owner } = reading.value
  if (owner === null) return line('이 서버에는 지금 공유 기억을 정리하는 작업이 없습니다.')
  if ('phase' in owner) return line(html`<span role="status">${phaseWords[owner.phase]}</span>`)
  const last = owner.last_pass
  const gaps = unread(last?.inventory)
  if (!gaps && turnedOff(last) && owner.activity.kind === 'waiting' && !owner.pending) {
    return line('공유 기억 정리가 꺼져 있습니다.')
  }
  const end = last && ending(last)
  return line(html`
    공유 기억 정리: ${doing(owner)}
    ${last && end ? html` 마지막 정리(<${TimeAgo} timestamp=${last.ended_at} />)${end.words}${limits(last.coverage)}` : ' 아직 끝난 정리가 없습니다.'}
    ${gaps}
    ${owner.set_aside > 0 && ` 모든 모델이 거절한 기억 ${owner.set_aside}건은 빼 두었습니다.`}
  `, !gaps && (end?.well ?? true))
}
