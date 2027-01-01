import { err, ok, type Result } from '../../../../lib/result'
import { Schema as S } from '../../../../lib/wire-schema'
import { passageRef, referenceKey, type PassageRef } from '../../../../patchbay/study-reference'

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
  passages: S.optional(S.Array(passageRef)),
})
const original = 'masc.patchbay.study.v1'
const withPassages = 'masc.patchbay.study.v2'
const ledger = S.Struct({
  format: S.Literal(original, withPassages),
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
const duplicate = (origin: Origin) => err(`${origins[origin]}에 같은 업무 ID가 있습니다. 기존 업무에서 근거를 추가하세요.`)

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
  const passages = new Set<string>()
  for (const row of study.entries) {
    const key = JSON.stringify([row.origin, row.id])
    if (ids.has(key)) return duplicate(row.origin)
    ids.add(key)
    if (row.passages !== undefined && study.format === original) return err('신호 근거가 있는 파일은 v2 형식으로 열어 주세요.')
    for (const line of row.passages ?? []) {
      const ref = referenceKey(line)
      if (passages.has(ref)) return err('이 신호는 같은 비교의 업무에 이미 연결됐습니다. 기존 연결을 먼저 확인하세요.')
      passages.add(ref)
    }
    let lastAt = row.registeredAt
    for (const fact of row.history) {
      if (Date.parse(fact.at) < Date.parse(lastAt)) return err(`${row.id}의 근거가 이전 기록(${lastAt})보다 이릅니다. 기기 시계와 파일의 기록 순서를 확인하세요.`)
      lastAt = fact.at
    }
  }
  // Older readers reject even an empty passages field. Check the declared
  // format first, then keep only the version the remaining evidence needs.
  if (study.format === original) return ok(study)
  return ok({
    ...study, format: passages.size ? withPassages : original,
    entries: study.entries.map(({ passages: lines, ...entry }) =>
      lines?.length ? { ...entry, passages: lines } : entry),
  })
}

export function fileVersion(study: Study) {
  return study.format === withPassages ? 'v2' : 'v1'
}

export function startStudy(recipe: string, settings: Plan) {
  return readStudy({ format: original, recipe, plan: settings, entries: [] }, recipe)
}

export function enroll(study: Study, id: string, origin: Origin, observed: Arm | null): Result<Study, string> {
  if (study.entries.some(row => row.origin === origin && row.id === id)) return duplicate(origin)
  // Each new work item gets one fair coin flip, never one per event or per revision.
  let arm = observed
  if (study.plan.design === 'random') {
    try {
      arm = crypto.getRandomValues(new Uint8Array(1))[0]! % 2 === 0 ? 'baseline' : 'candidate'
    } catch {
      return err('이 환경에서는 무작위 배정을 할 수 없어 등록하지 않았습니다.')
    }
  }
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

// A link can explain a case. It must not become the latest disposition,
// invalidate an existing result, enrol a second case or change assignment.
export function linkPassage(study: Study, row: Entry, line: PassageRef, action: 'add' | 'remove'): Result<Study, string> {
  if (!study.entries.includes(row)) return err('업무가 바뀌었습니다. 최신 기록을 다시 열어 주세요.')
  const current = row.passages ?? []
  if (action === 'remove' && !current.includes(line)) return err('다시 열어 연결된 신호를 확인하세요.')
  const passages = action === 'add' ? [...current, line] : current.filter(item => item !== line)
  return readStudy({
    ...study, format: withPassages,
    entries: study.entries.map(item => item === row ? { ...item, passages } : item),
  }, study.recipe)
}

// A problem belongs to the whole case until explicitly reassessed. A clean
// assessment covers only that revision, and a withdrawal ends its validity
// even if a later action refers to the very same revision again.
export function assessedQuality(row: Entry) {
  const latest = row.history.at(-1)
  let needsReview = false
  let clearedElsewhere = false
  for (let i = row.history.length - 1; i >= 0; i--) {
    const fact = row.history[i]!
    if (fact.revision !== latest?.revision || fact.state === 'revoked' || fact.state === 'rework'
      || fact.state === 'unknown') needsReview = true
    if (!('quality' in fact)) continue
    if (fact.quality === 'harm' && (!clearedElsewhere || fact.revision === latest?.revision)) return 'harm'
    if (fact.quality === 'clear') {
      if (fact.revision === latest?.revision) return needsReview ? 'unknown' : 'clear'
      // A fix in B can settle the case, but it cannot repair A if A is restored.
      clearedElsewhere = true
    }
    needsReview = true
  }
  return 'unknown'
}

// Compensate for rounding when adding observations of different magnitudes.
// Never display an overflow as a measurement.
function average(values: number[]) {
  if (!values.length) return null
  let sum = 0
  let correction = 0
  for (const value of values) {
    const next = sum + value
    correction += Math.abs(sum) >= Math.abs(value) ? (sum - next) + value : (value - next) + sum
    sum = next
  }
  const result = (sum + correction) / values.length
  return Number.isFinite(result) ? result : null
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
    const quality = assessedQuality(row)
    if (quality !== 'unknown') checked++
    if (quality === 'harm') harm++
    if (!('value' in latest)) continue
    if (latest.state !== 'assessed') decided++
    if (latest.state === 'accepted') accepted++
    if (latest.value !== null) values.push(latest.value)
  }
  return {
    total: cohort.length, accepted, decided, checked, harm, measured: values.length, priced,
    mean: average(values),
    cost: priced > 0 && priced === cohort.length && Number.isFinite(cost) ? cost : null,
  }
}
