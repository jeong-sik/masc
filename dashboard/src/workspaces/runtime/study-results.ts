/** Read the published rows of exactly one installation. Scores belong to the
 *  package: a pending judgment and a void question never acquire a client grade. */
import { currentSessionEpoch } from '../../core/auth'
import { apiGet, decodeFailed, type ApiError } from '../../core/transport'
import { readStudyPages, studyPages, type StudyPages } from './study-pages'
import { findStudyAddress } from '../../api/addon-asks'
import { isCount, isNonBlank, isRecord } from '../../lib/type-guards'
import { modelWaits, type HostWait } from './addon-host-wait'
import { err, ok, type Result } from '../../lib/result'
import { resourceCache, type FetchReason, type Observed } from '../../core/resource-cache'
import { expectRequiredArrayField, expectRequiredNumberField, expectRequiredRecordField,
  expectRequiredStringField, expectStringElements, expectWireRecord } from '../../lib/wire-decode'
import type { StudyAddress, StudyNote } from './types'
import { roundVersions, type FileVersions } from './study-file-versions'

export interface StudyTarget {
  readonly declarationId: string
  readonly title: string
  /** An answer can be confirmed while no live worker serves its score. */
  readonly address: StudyAddress | null
  readonly askId: string | null
}

export interface Fraction { readonly n: number; readonly d: number }
export type Verdict = 'correct' | 'incorrect' | 'skipped' | 'void' | 'awaiting_judgment'
export interface Citation { readonly kind: string; readonly pin: string; readonly quote: string; readonly source: string }
type Grading = { readonly requestId: string | null } & (
  { readonly kind: 'waiting' } | { readonly kind: 'held' | 'failed'; readonly message: string })
export type GradeWaits = ReadonlyMap<string, HostWait | null>
export interface Feedback {
  readonly item: string
  readonly topic: string
  readonly prompt: string
  readonly choices: readonly string[]
  readonly mode: 'single' | 'multi' | 'written' | 'unknown'
  readonly at: number
  readonly response: string
  readonly expected: readonly string[] | null
  readonly verdict: Verdict
  readonly grading: Grading | null
  readonly explanation: string | null
  readonly studyNote: Pick<StudyNote, 'topic' | 'summary'> | null
  readonly judgmentId: string | null
  readonly rationale: string | null
  readonly sources: readonly Citation[]
}

interface RoundScore {
  readonly fileVersions?: FileVersions
  readonly score: Fraction
  readonly pending: number
  readonly skipped: number
  readonly voided: number
  readonly shortfall: { readonly requested: number; readonly posed: number; readonly rejected: number | null } | null
}
export interface StudyResults {
  readonly rounds: ReadonlyMap<string, RoundScore>
  readonly answers: readonly (Feedback & { readonly askId: string; readonly sessionId: string; readonly id: string })[]
  readonly review: readonly Feedback[]
  readonly topics: readonly { readonly name: string; readonly open: number; readonly misses: number; readonly attempts: number }[]
  readonly periods: readonly { readonly days: number | null; readonly date: string; readonly score: Fraction; readonly skipped: number }[]
  readonly measures: { readonly score: Fraction; readonly recovery: Fraction; readonly participation: Fraction } | null
  readonly latestSession: { readonly id: string; readonly at: number; readonly title: string; readonly failure: string | null } | null
}

type Fields = Record<string, unknown>
const record = (raw: unknown) => expectWireRecord(raw, 'study')
const array = (f: Fields, key: string) => expectRequiredArrayField(f, key, 'study')
const child = (f: Fields, key: string) => expectRequiredRecordField(f, key, 'study')
const text = (f: Fields, key: string) => expectRequiredStringField(f, key, 'study')
const number = (f: Fields, key: string) => expectRequiredNumberField(f, key, 'study')
const count = (f: Fields, key: string) => {
  const value = number(f, key)
  if (!isCount(value)) throw new Error(`학습 기록의 ${key} 값을 확인할 수 없습니다.`)
  return value
}

// A worker may discard extra drafts even after filling the round. Only the
// published request and question counts establish a shortfall. Keep reasons private.
function shortfall(fields: Fields): RoundScore['shortfall'] {
  const { questions_requested: requested, posed, rejected_drafts: drafts } = fields
  if (!isCount(requested) || !isCount(posed) || posed === 0 || posed >= requested) return null
  const rejected = Array.isArray(drafts)
    && drafts.every(draft => isRecord(draft) && isCount(draft.index) && typeof draft.reason === 'string')
    ? drafts.length : null
  return { requested, posed, rejected }
}

function fraction(f: Fields, key: string): Fraction {
  const ratio = child(f, key)
  const n = count(ratio, 'n')
  const d = count(ratio, 'd')
  if (n > d) throw new Error('학습 기록의 분자가 분모보다 큽니다.')
  return { n, d }
}

function verdictOf(raw: string): Verdict {
  switch (raw) {
    case 'correct': case 'incorrect': case 'skipped': case 'void': case 'awaiting_judgment': return raw
    default: throw new Error(`판정을 읽을 수 없습니다 (${raw}).`)
  }
}

function gradingOf(raw: unknown): Grading | null {
  if (raw === null) return null
  const grade = record(raw)
  const requestId = isNonBlank(grade.request_id) ? grade.request_id : null
  const held = (message: string): Grading => ({ kind: 'held', message, requestId })
  switch (text(grade, 'state')) {
    case 'failed': return { kind: 'failed', requestId, message: `채점 실패 · ${text(grade, 'kind')}` }
    case 'waiting': {
      if (grade.delivery === undefined) return { kind: 'waiting', requestId }
      const status = text(child(grade, 'delivery'), 'state')
      switch (status) {
        case 'grants_changed': return held('자료 권한이 달라져 채점 요청을 보류했습니다.')
        case 'body_unavailable': return held('저장한 답안을 읽지 못해 채점을 보류했습니다.')
        case 'exceeds_frame': return held('답안이 전송 한도를 넘어 채점을 보류했습니다.')
        default: throw new Error(`알 수 없는 채점 전송 상태입니다 (${status}).`)
      }
    }
    default: throw new Error('채점 상태를 읽을 수 없습니다.')
  }
}

function words(f: Fields, key: string): readonly string[] {
  return expectStringElements(array(f, key), key, 'study')
}

function studyNoteOf(fields: Fields, sources: Feedback['sources']): Feedback['studyNote'] {
  if (fields.study_note === undefined) return null
  const note = child(fields, 'study_note')
  const topic = text(note, 'topic')
  const summary = text(note, 'summary')
  if (!topic.trim() || !summary.trim()) throw new Error('출제 당시 노트의 주제나 본문이 비었습니다.')
  if (!sources.length || sources.some(source => !source.quote.trim())) throw new Error('출제 당시 노트의 인용이 비었습니다.')
  return { topic, summary }
}

function feedback(row: Fields, kind: 'answer' | 'review'): Feedback {
  const f = child(row, 'fields')
  const question = child(f, 'question')
  const choices = new Map(array(question, 'choices').map((value) => {
    const choice = record(value)
    return [text(choice, 'choice_id'), text(choice, 'label')] as const
  }))
  const labels = (field: Fields) => words(field, 'choice_ids').map((id) => {
    const label = choices.get(id)
    if (label === undefined) throw new Error(`선택지 ${id}를 찾을 수 없습니다.`)
    return label
  })
  const answer = child(f, 'response')
  let response: string
  switch (text(answer, 'kind')) {
    case 'chose': response = labels(answer).join(' · '); break
    case 'wrote': response = text(answer, 'text'); break
    case 'skipped': response = '건너뜀'; break
    default: throw new Error('제출한 답의 형식을 확인할 수 없습니다.')
  }
  const key = child(f, 'key')
  let expected: readonly string[]
  switch (text(key, 'kind')) {
    case 'choices': expected = labels(key); break
    case 'rubric': expected = words(key, 'points'); break
    default: throw new Error('채점 기준을 확인할 수 없습니다.')
  }
  const mode = text(question, 'mode')
  const last = array(f, 'judgments').at(-1)
  const verdict = verdictOf(text(f, kind === 'answer' ? 'verdict' : 'latest'))
  // The ledger keeps the original key even if an appeal overturned it.
  // Keep the verdict and its evidence. Never teach a contradicted key.
  let teachKey = verdict !== 'void'
  if (answer.kind === 'chose' && key.kind === 'choices') {
    const selected = new Set(words(answer, 'choice_ids'))
    const ids = words(key, 'choice_ids')
    const same = ids.length === selected.size && ids.every((id) => selected.has(id))
    if ((verdict === 'correct' && !same) || (verdict === 'incorrect' && same)) teachKey = false
  }
  const sources = array(f, 'sources').map((value) => {
    const source = record(value)
    return { kind: text(source, 'kind'), pin: text(source, 'pin'), source: text(source, 'source_id'), quote: text(source, 'quote') }
  })
  return {
    item: text(f, 'item_id'), topic: text(f, 'topic'), prompt: text(question, 'prompt'),
    choices: [...choices.values()], at: number(row, 'observed_at'),
    mode: key.kind === 'rubric' ? 'written' : mode === 'single' || mode === 'multi' ? mode : 'unknown',
    verdict, response, expected: teachKey ? expected : null,
    judgmentId: last === undefined ? null : text(record(last), 'request_id'),
    rationale: last === undefined ? null : text(record(last), 'rationale'),
    explanation: !teachKey || f.explanation === undefined ? null : text(f, 'explanation'),
    studyNote: teachKey ? studyNoteOf(f, sources) : null,
    grading: kind === 'review' ? null : gradingOf(f.grading),
    sources,
  }
}

export function readStudyRows(rows: readonly unknown[], address: StudyAddress): StudyResults {
  const lane = (name: string) => `${address.instance_id}/${name}`
  const rounds = new Map<string, RoundScore>()
  const answers: StudyResults['answers'][number][] = []
  const review: Feedback[] = []
  const topics: StudyResults['topics'][number][] = []
  const periods: StudyResults['periods'][number][] = []
  let measures: StudyResults['measures'] = null
  let latestSession: StudyResults['latestSession'] = null
  for (const raw of rows) {
    const row = record(raw)
    switch (text(row, 'lane_id')) {
      case lane(address.questions_lane): {
        const f = child(row, 'fields')
        answers.push({ ...feedback(row, 'answer'), askId: text(f, 'ask_id'), sessionId: text(f, 'session_id'), id: text(f, 'question_id') })
        break
      }
      case lane(address.review_lane):
        review.push(feedback(row, 'review'))
        break
      case lane(address.measures_lane): {
        if (measures !== null) throw new Error('한 설치에 누적 점수가 둘 이상입니다.')
        const f = child(row, 'fields')
        measures = { score: fraction(f, 'score'), recovery: fraction(f, 'recovery'), participation: fraction(f, 'participation') }
        break
      }
      case lane(address.topics_lane): {
        const f = child(row, 'fields')
        topics.push({ name: text(f, 'topic'), open: count(f, 'open_debt'), misses: count(f, 'misses'), attempts: count(f, 'attempts') })
        break
      }
      case lane(address.scorecard_lane): {
        const f = child(row, 'fields')
        periods.push({ days: f.days === null ? null : count(f, 'days'), date: text(f, 'anchor_local_date'),
          score: fraction(f, 'score'), skipped: count(f, 'skipped') })
        break
      }
      case lane(address.sessions_lane): {
        const f = child(row, 'fields')
        const at = number(f, 'opened_at')
        const id = text(f, 'session_id')
        if (rounds.has(id)) throw new Error('같은 회차의 점수가 여러 개입니다.')
        const counts = child(f, 'counts')
        rounds.set(id, {
          ...roundVersions(f),
          shortfall: shortfall(f),
          score: fraction(f, 'score'), pending: count(counts, 'awaiting_judgment'),
          skipped: count(counts, 'skipped'), voided: count(counts, 'void'),
        })
        if (latestSession === null || latestSession.at <= at) {
          latestSession = { at, id, title: text(row, 'title'), failure: f.failure === null ? null : text(child(f, 'failure'), 'kind') }
        }
      }
    }
  }
  return { rounds, answers: answers.sort((a, b) => b.at - a.at), review, measures, periods,
    topics: topics.sort((a, b) => b.open - a.open || b.misses - a.misses), latestSession }
}

export function studyCacheKey(target: StudyTarget): string {
  return JSON.stringify(['study', target.declarationId, target.askId, target.address])
}

export interface StudySnapshot {
  readonly address: StudyAddress
  readonly results: StudyResults
  readonly waits: GradeWaits
  readonly extent: 'round' | 'all'
}
class WorkerChanged extends Error {}

function addressGone(error: ApiError) {
  return error.cause instanceof WorkerChanged || error.status === 404 || error.status === 400 || error.status === 409
}

export function waitingForStudyWorker(read: Observed<StudySnapshot>) {
  return read.kind === 'absent' || (read.kind === 'failed' && addressGone(read.error))
}

interface StudyRead { readonly summary: StudyResults; readonly pages: StudyPages | null; readonly instance: Fields }

// Read the queue only from the GET that supplied these rows or their page
// marker. Keep provider details and unrelated jobs out of the study cache.
function gradeWaits(instance: Fields, results: StudyResults): GradeWaits {
  const host = instance.host_requests
  if (!isRecord(host) || host.waiting_complete !== true || host.issue != null
    || !isRecord(instance.configuration) || !isNonBlank(instance.configuration.revision)) return new Map()
  const ids = results.answers.flatMap(({ grading }) => grading?.requestId ? [grading.requestId] : [])
  const waits = modelWaits(instance, ids)
  for (const { grading } of results.answers) {
    if (grading?.requestId && grading.kind !== 'waiting') waits.delete(grading.requestId)
  }
  return waits
}

function sameTotals(a: StudyResults['measures'], b: StudyResults['measures']) {
  const matches = (x: Fraction, y: Fraction) => x.n === y.n && x.d === y.d
  return a !== null && b !== null && matches(a.score, b.score)
    && matches(a.recovery, b.recovery) && matches(a.participation, b.participation)
}

interface Material {
  readonly results: StudyResults
  readonly rows: readonly Record<string, unknown>[]
}

export async function readStudyMaterial(
  address: StudyAddress, pages: StudyPages, summary: StudyResults, askId: string | null, epoch: number, signal: AbortSignal,
): Promise<Result<Material, ApiError>> {
  const material = await readStudyPages(address, pages, askId, epoch, signal)
  if (!material.ok) return material
  try {
    const results = readStudyRows(material.value, address)
    if (!sameTotals(results.measures, summary.measures)
      || results.answers.some(item => !results.rounds.has(item.sessionId))
      || (askId !== null && results.rounds.size !== (results.answers.length ? 1 : 0))) {
      return err(decodeFailed('회차의 풀이와 학습 점수가 일치하지 않습니다.'))
    }
    return ok({ results, rows: material.value })
  } catch {
    return err(decodeFailed('이 버전의 학습 기록을 읽을 수 없습니다.'))
  }
}

async function snapshot(
  declarationId: string, address: StudyAddress, signal: AbortSignal, askId: string | null, epoch: number,
): Promise<Result<StudySnapshot, ApiError>> {
  const path = `/api/v1/lane-addons?instance_id=${encodeURIComponent(address.instance_id)}`
  const inspect = () => apiGet<StudyRead>(path, { signal, decode: (raw) => {
    const body = record(raw)
    const instances = array(body, 'instances')
    const instance = instances[0]
    if (instances.length !== 1 || !isRecord(instance) || instance.runtime_presence !== 'live' || instance.stopping !== false
      || instance.instance_id !== address.instance_id || !isRecord(instance.configuration)
      || instance.configuration.id !== declarationId) {
      throw new WorkerChanged('설치가 바뀌었습니다. 새 워커가 연결되면 기록을 다시 읽습니다.')
    }
    const rows = array(body, 'rows')
    return { instance, summary: readStudyRows(rows, address), pages: studyPages(instance.package, rows, address) }
  } })
  const first = await inspect()
  if (!first.ok) return first

  const read = async ({ summary, pages, instance }: StudyRead): Promise<Result<StudySnapshot, ApiError>> => {
    const sheet = (results: StudyResults, extent: StudySnapshot['extent']): StudySnapshot =>
      ({ address, results, extent, waits: gradeWaits(instance, results) })
    if (!pages) return ok(sheet(summary, 'all'))
    const material = await readStudyMaterial(address, pages, summary, askId, epoch, signal)
    return material.ok ? ok(sheet(material.value.results, askId === null ? 'all' : 'round')) : material
  }
  const result = await read(first.value)
  if (result.ok || signal.aborted ||
      (result.error.code !== 'study_changed' && result.error.code !== 'study_unavailable')) return result
  // The worker may have published between two pages. Begin at byte zero
  // only if the host now names a different version, never poll a refusal.
  const fresh = await inspect()
  if (!fresh.ok) return fresh
  return fresh.value.pages?.revision === first.value.pages?.revision ? result : read(fresh.value)
}

export function loadStudy(target: StudyTarget, reason: FetchReason, includeHistory = target.askId === null) {
  const key = studyCacheKey(target)
  const cached = resourceCache.observeKeepingLastValue<StudySnapshot>(key).peek()
  const address = cached.kind === 'value' ? cached.data.address : target.address
  const askId = includeHistory ? null : target.askId
  const epoch = currentSessionEpoch()
  return resourceCache.fetch<StudySnapshot>(key, async (signal) => {
    const first = address && await snapshot(target.declarationId, address, signal, askId, epoch)
    if (first && (first.ok || signal.aborted || !addressGone(first.error))) return first
    const lookup = await findStudyAddress(target.declarationId, target.askId, signal)
    if (!lookup.ok) return lookup
    const next = lookup.value.address
    if (signal.aborted || !next || next.instance_id === address?.instance_id) return first ?? ok(null)
    return snapshot(target.declarationId, next, signal, askId, epoch)
  }, { reason })
}
