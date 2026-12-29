import { useEffect, useState } from 'react'
import { TimeAgo } from '../../components/common/time-ago'
import { type ApiError, apiGet } from '../../core/transport'
import { html } from '../../lib/html'
import type { Result } from '../../lib/result'
import { useLatestRead } from '../../lib/use-request'
import { Schema } from '../../lib/wire-schema'

const PATH = '/api/v1/dashboard/workspace-memory-curator'

const ActivitySchema = Schema.Union(
  Schema.Struct({ kind: Schema.Literal('waiting', 'reading_stores') }),
  Schema.Struct({
    kind: Schema.Literal('preparing_request', 'walking_lane', 'recording_answer'),
    facts: Schema.NonNegativeInt,
  }),
)

const PassEndSchema = Schema.Union(
  Schema.Struct({ kind: Schema.Literal('nothing_pending', 'drained', 'lane_silent') }),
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
    set_aside: Schema.NonNegativeInt,
    activity: ActivitySchema,
    last_pass: Schema.NullOr(Schema.Struct({
      ended_at: Schema.String,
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

function doing({ activity, pending }: Owner): string {
  switch (activity.kind) {
    case 'waiting': return pending ? '곧 시작합니다.' : '새 기억을 기다리고 있습니다.'
    case 'reading_stores': return 'Keeper들의 기억을 읽고 있습니다.'
    case 'preparing_request': return `기억 ${activity.facts}건을 모델에 물을 준비를 하고 있습니다.`
    case 'walking_lane': return `기억 ${activity.facts}건을 모델이 분류하고 있습니다.`
    case 'recording_answer': return `기억 ${activity.facts}건의 분류를 적고 있습니다.`
  }
}

/** What follows "마지막 정리(3분 전)", and whether that pass did what it was for. */
function ending({ outcome }: LastPass): { readonly words: string; readonly well: boolean } {
  if (outcome.kind === 'raised') return { words: `는 도중에 멈췄습니다: ${outcome.detail}`, well: false }
  const { classification } = outcome
  switch (classification.kind) {
    case 'drained': return { words: '는 끝까지 마쳤습니다.', well: true }
    case 'nothing_pending': return { words: '에는 새로 분류할 기억이 없었습니다.', well: true }
    case 'lane_silent': return { words: '에서는 모델이 답하지 않았습니다. 잠시 뒤 다시 묻습니다.', well: false }
    case 'not_asked': return classification.reason === 'replacing'
      ? { words: '에서는 모델 순서를 바꾸는 중이라 묻지 않았습니다. 잠시 뒤 다시 묻습니다.', well: true }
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
  asking: '공유 기억을 정리하기 위해 모델에 묻고 있습니다.',
  recording: '공유 기억 정리 결과를 기록하고 있습니다.',
}

/**
 * One line: what the job that sorts the shared memory is doing, and how its
 * last pass ended. It reads again with each reading of the shared memory, whose
 * time is `readAt`: a pass that failed leaves that memory as it was.
 */
export function CuratorStatus({ readAt }: { readonly readAt: number }) {
  const { run } = useLatestRead()
  const [snapshot, setSnapshot] = useState<{
    readonly readAt: number
    readonly answer: Result<Answer, ApiError>
  } | null>(null)
  useEffect(() => {
    void run(async (signal, wanted) => {
      const answer = await apiGet(PATH, { signal, cache: 'no-store', decode })
      if (wanted()) setSnapshot({ readAt, answer })
    })
  }, [run, readAt])

  if (snapshot === null) return null
  // An earlier diagnostic may no longer belong to the reader. Withdraw
  // it in the render that requests a fresh observation, before the effect.
  if (snapshot.readAt !== readAt) {
    return html`<p className="kn-row-meta" aria-busy="true">공유 기억 정리 상태를 확인하고 있습니다.</p>`
  }
  const reading = snapshot.answer
  const line = (words: unknown, well = true) =>
    html`<p className=${well ? 'kn-row-meta' : 'kn-notice kn-notice--warn'}><span>${words}</span></p>`
  if (!reading.ok) return line(`공유 기억 정리의 상태를 읽지 못했습니다: ${reading.error.message}`, false)
  const { owner } = reading.value
  if (owner === null) return line('이 서버에는 지금 공유 기억을 정리하는 작업이 없습니다.')
  if ('phase' in owner) return line(html`<span role="status">${phaseWords[owner.phase]}</span>`)
  const off = turnedOff(owner.last_pass)
  if (off && owner.activity.kind === 'waiting') return line('공유 기억 정리가 꺼져 있습니다.')
  const last = off ? null : owner.last_pass
  const end = last && ending(last)
  return line(html`
    공유 기억 정리: ${doing(owner)}
    ${last && end ? html` 마지막 정리(<${TimeAgo} timestamp=${last.ended_at} />)${end.words}` : ' 아직 끝난 정리가 없습니다.'}
    ${owner.set_aside > 0 && ` 모든 모델이 거절한 기억 ${owner.set_aside}건은 빼 두었습니다.`}
  `, end?.well ?? true)
}
