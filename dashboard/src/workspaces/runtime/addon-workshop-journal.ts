import { useEffect, useState, type SyntheticEvent } from 'react'
import { authSession, canManageWorkspaceContent, sessionEpoch } from '../../core/auth'
import { formatTimestampKo } from '../../lib/format-time'
import { html } from '../../lib/html'
import { isRecord } from '../../lib/type-guards'
import { callOperator, currentAdmin } from './addon-operator'
import { journalSchema, sameAction } from './addon-workshop-contract'
import { verifiedPng } from './addon-workshop-png'
import type { QuestionTarget } from './addon-workshop-request'
import { isServingWorker } from './types'

const roles = { design: '조사와 설계', story: '그림과 조작 설계', build: '제작과 수정', reader: '첫 독자', review: '완성본 검수' }
const states = { waiting: '배정 대기', working: '작업 중', recorded: '기록됨', failed: '중단됨', left: '응답 없이 종료' }
interface Frame { plate: number; view: number; viewport: string; key: string }
interface Answer { plate: number; answer: string; stuck: string }
interface Reading {
  slot: string
  answers: Answer[]
  frames: Frame[]
  questions?: { plate: number; question: string; reader?: string }[]
}
interface Seat {
  role: keyof typeof roles
  session: string
  keeper: string | null
  model: string | null
  started?: number
  assigned?: number
  ended?: number
  state: keyof typeof states
  handoff?: { finding: string; evidence: string; unresolved?: string }
  reading?: Reading
}
interface Round { kind: 'gate' | 'review'; ok: boolean; findings: string[] }
interface Attempt { attempt: number; opinion?: string; suggestion?: string; sessions: Seat[]; rounds: Round[] }
// Only the current suggestion and the latest reading can contribute to a revision.
// A plate can have several views but it contributes a single reader note.
export type RevisionSource =
  | { kind: 'suggestion'; attempt: number }
  | { kind: 'reading'; attempt: number; session: string; plate: number }
interface Props {
  target: QuestionTarget
  run: string
  sequence: number
  suggested?: boolean
  opinionSaved?: boolean
  opinionForAttempt?: number
  applied?: readonly RevisionSource[]
  suggest?: (id: RevisionSource, text: string) => void
}

function AddToRequest({ source, id, text }: { source: Props; id: RevisionSource; text: string }) {
  const { suggest, applied } = source
  if (!suggest) return null
  return html`<button type="button" className="lw-link" onClick=${() => suggest(id, text)}>
    ${applied?.some(item => sameAction(item, id)) ? '작성 중인 요청으로 이동'
      : id.kind === 'suggestion' ? '제안으로 수정 요청 쓰기' : '이 지점으로 수정 요청 쓰기'}
  </button>`
}
type Failure = 'stale' | 'invalid' | 'unavailable' | 'large'
const reasons: Record<Failure, string> = {
  stale: '새 작업 기록이 있습니다. 진행 상황을 새로 읽어 주세요.',
  invalid: '요청한 작업과 기록이 일치하는지 확인하지 못했습니다.',
  unavailable: '상세 기록을 읽을 수 없습니다. 연결과 관리자 권한을 확인하세요.',
  large: '상세 기록이 한 번에 읽을 수 있는 크기를 넘었습니다.',
}

const text = (x: unknown): x is string => typeof x === 'string' && !!x.trim()
const positive = (x: unknown): x is number => typeof x === 'number' && Number.isSafeInteger(x) && x > 0
function readingOf(raw: unknown): raw is Reading {
  return isRecord(raw) && text(raw.slot) && Array.isArray(raw.answers) && raw.answers.length > 0
    && raw.answers.every((a, i) => isRecord(a) && a.plate === i + 1 && text(a.answer) && typeof a.stuck === 'string')
    && validQuestions(raw.questions, raw.answers.length)
    && validFrames(raw.frames, raw.answers.length)
}
function validQuestions(raw: unknown, length: number) {
  return raw === undefined || (Array.isArray(raw) && raw.length === length
    && raw.every((q, i) => isRecord(q) && q.plate === i + 1 && text(q.question)
      && (q.reader === undefined || text(q.reader))))
}
function validFrames(frames: unknown, length: number) {
  return Array.isArray(frames) && frames.every(f => isRecord(f) && positive(f.plate) && f.plate <= length && positive(f.view)
      && text(f.viewport) && /^[1-9]\d*x[1-9]\d*$/.test(f.viewport) && text(f.key) && /^[a-f0-9]{64}$/.test(f.key))
}
function seatOf(raw: unknown): raw is Seat {
  if (!isRecord(raw) || !text(raw.role) || !Object.hasOwn(roles, raw.role) || !text(raw.session)
    || !text(raw.state) || !Object.hasOwn(states, raw.state)
    || ![raw.started, raw.assigned, raw.ended].every(t => t === undefined ||
      (typeof t === 'number' && Number.isFinite(t) && Number.isFinite(new Date(t * 1000).getTime())))
    || raw.keeper !== null && !text(raw.keeper) || raw.model !== null && !text(raw.model)) return false
  const h = raw.handoff
  if (raw.reading !== undefined && (raw.role !== 'reader' || raw.state !== 'recorded' || !readingOf(raw.reading))) return false
  return h === undefined || (raw.role !== 'reader' && raw.state === 'recorded' && isRecord(h) && text(h.finding) && text(h.evidence)
    && (h.unresolved === undefined || text(h.unresolved)))
}
function attemptsOf(raw: unknown): raw is Attempt[] {
  return Array.isArray(raw) && raw.length > 0 && raw.every((item, i) => isRecord(item) && positive(item.attempt)
    && (item.opinion === undefined || text(item.opinion))
    && (item.suggestion === undefined || text(item.suggestion))
    && (!i || item.attempt > raw[i - 1].attempt) && Array.isArray(item.sessions) && item.sessions.every(seatOf)
    && Array.isArray(item.rounds) && item.rounds.every(round => isRecord(round)
      && (round.kind === 'gate' || round.kind === 'review') && typeof round.ok === 'boolean'
      && Array.isArray(round.findings) && round.findings.every(text) && (!round.ok || !round.findings.length)))
}
async function inspect({ target: { epoch, instance }, run, sequence }: Props, signal: AbortSignal, frame?: Frame | 'plan_opinion'): Promise<Record<string, unknown> | Failure> {
  const response = await callOperator(epoch, signal, { instance_id: instance.instance_id, expected_incarnation: instance.incarnation },
    { mode: 'invoke', arguments: { tool: 'workshop_journal_v1', arguments: {
      run, expected_seq: sequence, ...(frame && frame !== 'plan_opinion'
        ? { operation: 'frame', key: frame.key } : { operation: frame ?? 'inspect' }),
    } } })
  if (!response || !isRecord(response.result)) return 'unavailable'
  const r = response.result
  if (response.status === 'failed_before_effect') {
    if (r.code === 'stale_run') return 'stale'
    if (r.code === 'journal_too_large') return 'large'
  }
  if (response.status !== 'confirmed') return 'unavailable'
  return r.run === run && r.schema === journalSchema && r.sequence === sequence ? r : 'invalid'
}

export async function readPlanOpinion(source: Pick<Props, 'target' | 'run' | 'sequence'>, signal: AbortSignal) {
  const reply = await inspect(source, signal, 'plan_opinion')
  if (typeof reply === 'string') return { error: reasons[reply] }
  return text(reply.opinion) ? { opinion: reply.opinion } : { error: reasons.invalid }
}

// A picture is requested only on demand. The original digest and the PNG envelope must both agree.
function Image({ source, frame }: { source: Props; frame: Frame }) {
  const [url, setUrl] = useState<string | null | undefined>()
  useEffect(() => {
    const controller = new AbortController()
    const { signal } = controller
    void inspect(source, signal, frame).then(async data => {
      const next = typeof data !== 'string' && data.key === frame.key
        ? await verifiedPng(data.data, frame) : null
      if (!signal.aborted && currentAdmin(source.target.epoch)) setUrl(next)
    }, () => { if (!signal.aborted) setUrl(null) })
    return () => controller.abort()
  }, [frame.key, frame.viewport])
  if (!url) return html`<p role="status">${url === undefined ? '그림을 여는 중입니다…' : '당시 그림이 없거나 달라져서 확인할 수 없습니다.'}</p>`
  return html`<img src=${url} alt=${`첫 독자가 본 ${frame.plate}번 그림의 ${frame.view}번 장면`} onError=${() => setUrl(null)} />`
}

function ReaderReport({ source, reading, title, current }: {
  source: Props; reading: Reading; title: string; current?: { attempt: number; session: string }
}) {
  const [index, setIndex] = useState(0)
  const [picture, setPicture] = useState(false)
  const frame = reading.frames[index]
  const answer = reading.answers.find(a => a.plate === (frame?.plate ?? 1))
  const shown = frame ? (answer ? [answer] : []) : reading.answers
  return html`<section className="lw-reader">
    <small><strong>${title}</strong> · 첫 독자 · ${reading.slot}</small>
    ${frame && html`
      <label>판독 장면
        <select value=${index} onChange=${(e: SyntheticEvent<HTMLSelectElement>) => setIndex(e.currentTarget.selectedIndex)}>
          ${reading.frames.map((f, i) => html`<option key=${i} value=${i}>그림 ${f.plate} · 장면 ${f.view} · ${f.viewport}</option>`)}
        </select>
      </label>
      <button type="button" className="lw-link" aria-expanded=${picture} onClick=${() => setPicture(!picture)}>
        ${picture ? '그림 접기' : '당시 그림 보기'}
      </button>
      ${picture && html`<${Image} key=${frame.key} source=${source} frame=${frame} />`}
    `}
    ${!frame && html`<small>당시 그림은 남아 있지 않습니다.</small>`}
    ${shown.map(a => html`<div key=${a.plate}>
      ${reading.questions?.map(q => q.plate === a.plate && html`<div key=${q.plate}>
        <small>첫 독자에게 한 질문${q.reader && ' · ' + q.reader}</small><p>${q.question}</p></div>`)}
      <strong>그림 ${a.plate}에서 읽은 답</strong><p>${a.answer}</p>
      ${a.stuck.trim() && html`<strong className="lw-warning">막힌 곳</strong><p>${a.stuck}</p>
        ${current && html`<${AddToRequest} source=${source} id=${{ kind: 'reading', ...current, plate: a.plate }}
          text=${`그림 ${a.plate}에서 첫 독자가 막힌 점을 확인하고, 같은 장면에서 수정 전후를 대조해 주세요.\n독자 메모 · ${a.stuck}`} />`}`}
    </div>`)}
  </section>`
}

function Independence({ item }: { item: Attempt }) {
  const staff = item.sessions.filter(s => s.keeper && s.state === 'recorded')
  const judges = staff.filter(s => s.role === 'review')
  const authors = staff.filter(s => s.role === 'build' || s.role === 'design' || s.role === 'story')
  if (!judges.length || !authors.length) return null
  const same = judges.some(j => authors.some(a => a.keeper === j.keeper))
  const model = judges.some(j => j.model && authors.some(a => a.model === j.model))
  if (!same && !model) return null
  return html`<p className="lw-warning">${same ? '제작에 참여한 Keeper가 검수도 맡았습니다.' : '제작과 검수에 같은 모델이 보고됐습니다.'}
    다른 관점이 필요하면 ‘연결과 설정’에서 검수 담당을 확인하세요.</p>`
}

function Reports({ source, attempts }: { source: Props; attempts: Attempt[] }) {
  const readers = attempts.flatMap(item => item.sessions.flatMap(s => s.reading
    ? [{ title: `${item.attempt}차 · ${s.session}`, reading: s.reading, attempt: item.attempt, session: s.session }] : []))
  const [prior, setPrior] = useState(Math.max(0, readers.length - 2))
  const latest = readers.at(-1)
  const current = attempts.at(-1)
  const change = current?.suggestion
  const history = attempts.filter(item => item.sessions.length || item.rounds.some(round => round.findings.length)
    || (item !== current && (item.suggestion || item.opinion)))
  return html`<div className="lw-report">
    ${current?.opinion && html`<section className="lw-reader"><h3>완성본에 남긴 의견</h3><p>${current.opinion}</p></section>`}
    ${current && change && html`<section className="lw-reader">
      <h3>이번 회차의 수정 제안</h3><p>${change}</p>
      <${AddToRequest} source=${source} id=${{ kind: 'suggestion', attempt: current.attempt }} text=${change} />
    </section>`}
    ${latest && html`
      <h3>${readers.length > 1 ? '수정 전후 · 첫 독자가 읽은 것' : '그림만 본 첫 독자의 답'}</h3>
      ${readers.length > 1 && html`<small>그림 번호는 각 판독의 순서입니다. 같은 장면인지 확인한 뒤 비교하세요.</small>`}
      ${readers.length > 2 && html`<label>비교할 이전 판독
        <select value=${prior} onChange=${(e: SyntheticEvent<HTMLSelectElement>) => setPrior(e.currentTarget.selectedIndex)}>
          ${readers.slice(0, -1).map((r, i) => html`<option key=${i} value=${i}>${r.title}</option>`)}
        </select>
      </label>`}
      <div className="lw-pair">
        ${readers.length > 1 && html`<${ReaderReport} key=${'before-' + prior} source=${source} ...${readers[prior]} />`}
        <${ReaderReport} source=${source} current=${latest.attempt === current?.attempt ? { attempt: latest.attempt, session: latest.session } : undefined}
          reading=${latest.reading} title=${readers.length > 1 ? latest.title : `${latest.attempt}차`} />
      </div>
    `}
    ${history.reverse().map(item => html`<section key=${item.attempt}>
      <h3>${item.attempt}차 제작 과정</h3>
      ${item !== current && item.opinion && html`<p>남긴 의견 · ${item.opinion}</p>`}
      ${item !== current && item.suggestion && html`<p>지난 수정 제안 · ${item.suggestion}</p>`}
      <${Independence} item=${item} />
      ${item.sessions.length > 0 && html`<ol className="lw-seats">
        ${item.sessions.map((s, i) => html`<li key=${i}>
          <div className="lw-row"><b>${roles[s.role]}</b><small>${states[s.state]}</small></div>
          <small>${[s.keeper, s.model, s.session].filter(Boolean).join(' · ')}</small>
          ${s.started && html`<small>${[
            '요청 ' + formatTimestampKo(s.started), s.assigned && '배정 ' + formatTimestampKo(s.assigned),
            s.ended && '응답 ' + formatTimestampKo(s.ended),
          ].filter(Boolean).join(' · ')}</small>`}
          ${!s.handoff && s.state === 'recorded' && s.role !== 'reader' && html`<small>별도 근거 메모 없음</small>`}
          ${s.handoff && html`<p>${s.handoff.finding}</p><p>확인 근거 · ${s.handoff.evidence}</p>
            ${s.handoff.unresolved && html`<p className="lw-warning">남은 의문 · ${s.handoff.unresolved}</p>`}`}
        </li>`)}
      </ol>`}
      ${item.rounds.map((r, i) => r.findings.length > 0 && html`
        <details key=${i}><summary>${i + 1}단계 · ${r.kind === 'review' ? '검수' : '자동 검사'} 당시 지적 ${r.findings.length}건</summary>
          <ol className="lw-findings" tabIndex=${0} aria-label=${`${i + 1}단계 ${r.kind === 'review' ? '검수' : '자동 검사'} 지적 목록`}>${r.findings.map((f, index) => html`<li key=${index}>${f}</li>`)}</ol>
        </details>`)}
    </section>`)}
    ${!current?.opinion && !change && !history.length && html`<small>아직 기록된 작업이나 검수 의견이 없습니다.</small>`}
    ${history.some(item => item.sessions.some(s => s.keeper || s.model)) && html`
      <small>담당자와 모델은 각 세션의 보고입니다. 최종 통과 여부는 검수 결과에서 확인하세요.</small>`}
  </div>`
}

function JournalContent({ source }: { source: Props }) {
  const [result, set] = useState<Attempt[] | Failure | null>(null)
  useEffect(() => {
    const controller = new AbortController()
    void inspect(source, controller.signal).then(raw => {
      if (controller.signal.aborted || !currentAdmin(source.target.epoch)) return
      const parsed: Attempt[] | Failure = typeof raw === 'string' ? raw : attemptsOf(raw.attempts) ? raw.attempts : 'invalid'
      set(parsed)
    }, () => { if (!controller.signal.aborted) set('unavailable') })
    return () => controller.abort()
  }, [source.run, source.sequence, source.target.epoch, source.target.instance.run_id])
  if (!result) return html`<p role="status">기록을 읽고 있습니다…</p>`
  if (typeof result === 'string') return html`<p><span role="alert">${reasons[result]}</span>
    <button type="button" className="lw-link" onClick=${source.target.refresh}>진행 상황 다시 읽기</button></p>`
  if (source.opinionForAttempt !== undefined) {
    const latest = result.at(-1)
    return latest && latest.attempt === source.opinionForAttempt && latest.opinion
      ? html`<p className="lw-opinion">${latest.opinion}</p>`
      : html`<p role="alert">이 원안에 남긴 의견을 확인할 수 없습니다.</p>`
  }
  return html`<${Reports} source=${source} attempts=${result} />`
}

export function WorkshopJournal(props: Props) {
  const [open, setOpen] = useState(false)
  const { epoch, instance } = props.target
  if (sessionEpoch.value !== epoch || !canManageWorkspaceContent(authSession.value) || !currentAdmin(epoch)
    || !isServingWorker(instance)) return null
  return html`<details className="lw-journal" onToggle=${(e: SyntheticEvent<HTMLDetailsElement>) => {
    if (e.target === e.currentTarget) setOpen(e.currentTarget.open)
  }}>
    <summary>${props.opinionForAttempt !== undefined ? '원안에 남긴 의견'
      : [props.opinionSaved && '남긴 의견', props.suggested && '수정 제안', '담당자별 작업과 첫 독자 판독'].filter(Boolean).join(' · ')}</summary>
    ${open && html`<${JournalContent} key=${JSON.stringify([instance.instance_id, instance.incarnation, instance.run_id, props.run, props.sequence, props.opinionForAttempt])} source=${props} />`}
  </details>`
}
