import { err, ok, type Result } from '../../../../lib/result'
import { Schema as S } from '../../../../lib/wire-schema'

// One row is the unit chosen before looking at outcomes. New evidence (including
// a retraction or a different head) belongs to that row, never to another arm.
const text = S.NonEmptyString.pipe(S.filter<string>(s => s === s.trim()))
const timestamp = text.pipe(S.filter<string>(s => {
  const d = new Date(s)
  return Number.isFinite(d.getTime()) && d.toISOString() === s
}))
const plan = S.Struct({
  design: S.Literal('random', 'observed'),
  population: text,
  baseline: text,
  candidate: text,
  metric: text,
  unit: text,
  differenceUnit: text,
  prefer: S.Literal('lower', 'higher'),
  horizon: text,
  safeguard: text,
  costUnit: text,
})
const fact = {
  at: timestamp,
  revision: text,
  evidence: text,
  // Total to date for the case, never the cost of a notification.
  cost: S.NullOr(S.Finite.pipe(S.nonNegative())),
}
const record = S.Union(
  S.Struct({ ...fact, state: S.Literal('delivered', 'approved', 'revoked', 'rework', 'executed', 'unknown') }),
  S.Struct({
    ...fact,
    state: S.Literal('accepted', 'declined', 'assessed'),
    value: S.NullOr(S.Finite),
    quality: S.Literal('clear', 'harm', 'unknown'),
  }),
)
const entry = S.Struct({
  id: text,
  origin: S.Literal('live', 'practice', 'unknown'),
  arm: S.Literal('baseline', 'candidate'),
  registeredAt: timestamp,
  history: S.Array(record),
})
const ledger = S.Struct({
  format: S.Literal('masc.patchbay.study.v1'),
  recipe: text,
  plan,
  entries: S.Array(entry),
})

export type Study = typeof ledger.Type
export type Plan = Study['plan']
export type Entry = Study['entries'][number]
export type Fact = Entry['history'][number]
export type Origin = Entry['origin']
export type Arm = Entry['arm']

export const origins: Record<Origin, string> = { live: '운영', practice: '모의', unknown: '출처 미확인' }
export const stages: Record<Fact['state'], string> = {
  delivered: '전달', approved: '승인', revoked: '승인 철회', executed: '실행',
  rework: '수정 요청', accepted: '채택 확인', declined: '미채택 확인',
  assessed: '기간 관찰 완료', unknown: '결과 미확인',
}
export const qualities = { clear: '문제 없음', harm: '문제 발생', unknown: '평가 전' } as const

const decode = S.decodeUnknownResult(ledger, { onExcessProperty: 'error' })

export function readStudy(raw: unknown, recipe: string): Result<Study, string> {
  const result = decode(raw)
  if (!result.ok) {
    const path = result.error.issues[0]?.path.join('.')
    return err(path ? `비교 기록의 ${path} 항목을 확인하세요.` : '비교 기록 형식을 확인하세요.')
  }
  const study = result.value
  if (study.recipe !== recipe) return err('선택한 업무 조합과 파일의 조합이 다릅니다.')
  if (study.plan.baseline === study.plan.candidate) return err('비교할 두 집단에 서로 다른 이름을 붙이세요.')
  const ids = new Set<string>()
  for (const row of study.entries) {
    if (ids.has(row.id)) return err('같은 업무 ID가 있습니다. 기존 업무에서 근거를 추가하세요.')
    ids.add(row.id)
    let lastAt = row.registeredAt
    for (const fact of row.history) {
      if (fact.at < lastAt) return err('등록 시각과 근거의 기록 순서를 확인하세요.')
      lastAt = fact.at
    }
  }
  return ok(study)
}

export function startStudy(recipe: string, settings: Plan) {
  return readStudy({ format: 'masc.patchbay.study.v1', recipe, plan: settings, entries: [] }, recipe)
}

export function enroll(study: Study, id: string, origin: Origin, observed: Arm | null): Result<Study, string> {
  if (study.entries.some(row => row.id === id)) return err('같은 업무 ID가 있습니다. 기존 업무에서 근거를 추가하세요.')
  // Each new work item gets one fair coin flip, never one per event or per revision.
  const arm = study.plan.design === 'random'
    ? crypto.getRandomValues(new Uint8Array(1))[0]! % 2 === 0 ? 'baseline' : 'candidate'
    : observed
  if (!arm) return err('관찰한 집단을 골라 주세요.')
  const row: Entry = { id, origin, arm, registeredAt: new Date().toISOString(), history: [] }
  return readStudy({ ...study, entries: [...study.entries, row] }, study.recipe)
}

export function appendFact(study: Study, row: Entry, next: Fact): Result<Study, string> {
  if (!study.entries.includes(row)) return err('업무가 바뀌었습니다. 최신 기록을 다시 열어 주세요.')
  return readStudy({
    ...study,
    entries: study.entries.map(item => item === row ? { ...item, history: [...item.history, next] } : item),
  }, study.recipe)
}

export function results(entries: readonly Entry[], arm: Arm) {
  const cohort = entries.filter(entry => entry.arm === arm)
  const values: number[] = []
  let checked = 0
  let harm = 0
  let accepted = 0
  let decided = 0
  let cost = 0
  let priced = 0
  for (const row of cohort) {
    const latest = row.history.at(-1)
    if (!latest) continue
    if (latest.cost !== null) {
      cost += latest.cost
      priced++
    }
    if (!('value' in latest)) continue
    if (latest.state !== 'assessed') decided++
    if (latest.state === 'accepted') accepted++
    if (latest.quality !== 'unknown') checked++
    if (latest.quality === 'harm') harm++
    if (latest.value !== null) values.push(latest.value)
  }
  const avg = values.length ? values.reduce((sum, x) => sum + x / values.length, 0) : null
  return {
    total: cohort.length, accepted, decided, checked, harm, measured: values.length, priced,
    mean: avg !== null && Number.isFinite(avg) ? avg : null,
    cost: priced > 0 && priced === cohort.length && Number.isFinite(cost) ? cost : null,
  }
}
