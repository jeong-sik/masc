import { useLayoutEffect, useRef, useState, type ChangeEvent } from 'react'
import { ArrowRight, Cable, RotateCw, Square } from 'lucide-react'
import { html } from '../../lib/html'
import { patchbayPath } from '../../routes/paths'
import { updateStudio, type StudioCommand, type StudioPlan, type StudioState } from './radio-studio'
import { StudioPlayer } from './radio-studio-player'
import type { RadioVoices, RadioVoiceSession } from './radio-voices'
import './addon-radio-studio.css'

interface Props {
  session: RadioVoiceSession
  catalog: RadioVoices | null
  voiceBlocked: boolean
  suspended: boolean
}

const invitation = {
  operator: '검수 기록을 확인하고 요청을 보낼지 선택하세요.',
  pending: 'Patchbay로 초대를 보내는 중',
  retained: '신호 접수 · 응답 대기 중',
  failed: '전달 실패 · 배선을 확인하고 중단한 뒤 다시 초대하세요.',
  changed: '방송 언어, 역할 또는 말투 지시가 달라졌습니다. 중단한 뒤 다시 초대하세요.',
}
const choice = { note: '제작 메모', speak: '발언', pass: '패스' }

function Ports({ ports }: Pick<StudioState, 'ports'>) {
  return html`
    <details className="rs-ports">
      <summary><${Cable} size=${14} /> 역할별 출력 · ${ports.length}</summary>
      <p className="rv-hint"><a href=${'#' + patchbayPath()}>Patchbay</a> → 프리셋 → 비공개 청음실에서 그룹을 연결하거나
        아래 출력을 Keeper에게 직접 연결하세요. 초대 전에 패치를 켜세요.</p>
      ${ports.map(port => html`
        <div key=${port.role}>
          <strong>${port.label} · ${port.role}</strong>
          <code>${port.output}</code>
          ${!port.installed && html`<span>애드온 재설치 필요</span>`}
        </div>
      `)}
    </details>
  `
}

const assignment = { contribute: '참여 요청', review: '검수 요청', revise: '수정 요청', redirect: '검수자 초대' }
const verdict = { approve: '승인', revise: '수정 요청', redirect: '다른 역할에 요청', hold: '보류', withdrawn: '중단' }
const direct = ':direct' // outside the role slug grammar

function ReviewLog({ state }: { state: StudioState }) {
  const plan = state.review
  if (plan?.mode === 'direct') return html`<p className="rv-hint">검수 없이 청음하는 기획입니다.</p>`
  const label = (role: string) => state.ports.find(port => port.role === role)?.label ?? role
  return html`
    ${!plan && html`<p role="status">검수 방식을 확인할 수 없어 합성과 재초대를 중지했습니다. 기록을 확인한 뒤 기획을 지우고 새로 시작하세요.</p>`}
    <details className="rs-reviews">
      <summary>검수 기록${plan && ' · ' + label(plan.role)}</summary>
      ${plan && html`<p className="rv-hint">${plan.auto_followup ? '수정과 재질문을 자동으로 보냅니다.' : '수정과 재질문은 운영자가 확인한 뒤 보냅니다.'}</p>`}
      <p className="rv-hint">승인된 응답만 참여 기록에 남습니다. 다른 역할에 답을 요청하면 기획이나 채택된 발언을 지정해 보냅니다. 검수 의견은 읽어 주지 않습니다.</p>
      <ol className="rs-turns" aria-label="검수 기록">
        ${state.reviews.map(row => html`
          <li key=${row.id}>
            <div>
              <strong>#${row.id} ${row.actor}</strong>
              ${choice[row.decision]} · ${row.next_role ? '초대 제안 → ' + label(row.next_role) : '마무리 제안'}
              ${row.previous_id && html`<small>#${row.previous_id} 후속</small>`}
              <span>${row.reviewer} ${row.verdict ? verdict[row.verdict] : '검수 대기'}
                ${row.redirect_role && ' → ' + label(row.redirect_role)}</span>
              ${row.redirect_role && html`<small>${row.redirect_turn_id ? '참여 기록 #' + row.redirect_turn_id : '기획 원문'}에 대한 답 요청</small>`}
            </div>
            ${row.text && html`<p>${row.text}</p>`}
            ${row.backchannel && html`<small>맞장구 · ${row.backchannel.text}</small>`}
            ${row.reviewer && html`<p className="rv-hint">검수 의견 · ${row.feedback ?? '기록 없음'}</p>`}
          </li>
        `)}
      </ol>
    </details>
  `
}

function Transcript({ state }: { state: StudioState }) {
  const names = new Map(state.ports.map(row => [row.role, row.label]))
  return html`
    <ol className="rs-turns" aria-label="참여 기록">
      ${state.turns.map(turn => html`
        <li key=${turn.id} data-decision=${turn.decision}>
          <div><strong>#${turn.id} ${turn.actor}</strong> ${names.get(turn.role) ?? turn.role} · ${choice[turn.decision]}
            ${turn.next_role && html`<span><${ArrowRight} size=${12} /> ${names.get(turn.next_role) ?? turn.next_role}</span>`}
          </div>
          ${turn.backchannel && html`<small>앞 발언 ${turn.backchannel.at_ms} ms 지점 · ${turn.backchannel.text}</small>`}
          ${turn.text && html`<p>${turn.text}</p>`}
        </li>
      `)}
    </ol>
  `
}

export function RadioStudio({ session, catalog, voiceBlocked, suspended }: Props) {
  const [state, setState] = useState<StudioState | null>(null)
  const [topic, setTopic] = useState('')
  const [role, setRole] = useState('')
  const [reviewChoice, setReviewChoice] = useState('')
  const [handoff, setHandoff] = useState(false)
  const [autoFollowup, setAutoFollowup] = useState(false)
  const [busy, setBusy] = useState(false)
  const [mixing, setMixing] = useState(false)
  const [issue, setIssue] = useState('')
  const [erase, setErase] = useState(false)
  const request = useRef<StudioCommand | null>(null)
  const [releasing, setReleasing] = useState(false)
  const [stopping, setStopping] = useState(false)
  const [unconfirmedStop, setUnconfirmedStop] = useState<string | null>(null)
  const pending = state?.pending
  const installed = state?.ports.filter(row => row.installed) ?? []
  const reviewer = installed.find(port => port.role === reviewChoice)
  const review: StudioPlan | null = state?.studio_id ? state.review
    : reviewer ? { mode: 'independent', role: reviewer.role, auto_followup: autoFollowup }
      : reviewChoice === direct ? { mode: 'direct' } : null
  const contributors = installed.filter(port => review?.mode !== 'independent' || port.role !== review.role)
  const selected = contributors.find(port => port.role === role)
  const hasLines = state?.turns.some(t => t.decision === 'speak')

  async function send(command: StudioCommand) {
    if (!session.current() || suspended || mixing) return
    if (request.current && !(command.action === 'stop' && request.current.action === 'status')) return
    request.current = command
    const current = () => command === request.current && session.current()
    if (command.action !== 'status') setUnconfirmedStop(null)
    setStopping(command.action === 'stop')
    setReleasing(command.action === 'follow_up')
    setBusy(true)
    setIssue('')
    setErase(false)
    try {
      const result = await session.studio(command)
      if (!current()) return
      const next = updateStudio(state, command, result)
      setState(next)
      // Another operator can replace the take while this invitation is being drafted.
      if (command.action !== 'status' || (state && state.studio_id !== next.studio_id)) {
        if (command.action !== 'status') setTopic('')
        setRole('')
        setReviewChoice('')
        setAutoFollowup(false)
        setHandoff(false)
      }
    } catch (error) {
      if (!current()) return
      if (command.action === 'follow_up' || command.action === 'stop') {
        // A lost reply or another operator's click can already have replaced the stop handle.
        // Read the current invitation once. Never resend a write to discover its result.
        try {
          const read = { action: 'status' } as const
          const result = await session.studio(read)
          if (!current()) return
          const fresh = updateStudio(state, read, result)
          setState(fresh)
          if (command.action === 'stop') {
            setUnconfirmedStop(fresh.pending ? fresh.studio_id : null)
            return
          }
          if (fresh.revision !== state?.revision || fresh.pending?.state !== 'operator') return
        } catch {
          if (current()) setIssue(command.action === 'stop' ? '중단 여부를 확인할 수 없습니다.' : '요청의 전송 여부를 확인할 수 없습니다.')
          return
        }
      }
      if (current()) setIssue(error instanceof Error ? error.message : '청음실을 다시 읽어 주세요.')
    } finally {
      if (current()) {
        request.current = null
        setStopping(false)
        setReleasing(false)
        setBusy(false)
      }
    }
  }
  useLayoutEffect(() => () => { request.current = null }, [session])
  useLayoutEffect(() => {
    if (!suspended && !state && !busy && !issue) void send({ action: 'status' })
  }, [session, suspended, state, busy, issue])
  useLayoutEffect(() => {
    if (busy || suspended || issue || !pending || !['pending', 'retained', 'operator'].includes(pending.state)) return
    const timer = setTimeout(() => void send({ action: 'status' }), 2500)
    return () => clearTimeout(timer)
  }, [busy, suspended, issue, pending])

  function invite() {
    if (!state || !selected || !review || pending || issue) return
    const target = { revision: state.revision, role: selected.role, handoff }
    void send(state.studio_id ? { action: 'invite', ...target } : { action: 'start', topic: topic.trim(), review, ...target })
  }

  return html`
    <div className="rv-desk rs-desk">
      <div className="rv-head">
        <strong>비공개 리허설</strong>
        <button type="button" onClick=${() => void send({ action: 'status' })} disabled=${busy || mixing}>
          <${RotateCw} size=${14} /> 새로고침
        </button>
      </div>
      <p className="rv-hint">초대받은 Keeper가 기획과 대화를 읽고 참여를 결정합니다. 발언이 모이면 대화 합성으로 청음 믹서를 엽니다. 공개 송출되지 않습니다.</p>
      ${issue && html`<p role="alert">${issue} 새로고침으로 결과를 확인하세요.</p>`}
      ${!state && busy && html`<p role="status">역할과 기록을 읽는 중</p>`}
      ${state && html`
        ${state.ports.length ? html`<${Ports} ports=${state.ports} />` : html`
          <p className="rv-empty">station.toml에 [studio.역할명]과 label을 추가하고 애드온을 다시 설치하면
            <a href=${'#' + patchbayPath()}>Patchbay</a>에 출력이 생깁니다.</p>
        `}
        ${state.next_after_role && !pending && html`
          <button type="button" disabled=${busy || mixing || !!issue}
            onClick=${() => void send({ action: 'status', after_role: state.next_after_role! })}>다음 역할 불러오기</button>
        `}
        ${state.topic && html`<div className="rs-topic"><small>이번 기획</small><p>${state.topic}</p></div>`}
        ${state.studio_id && html`<${ReviewLog} state=${state} />`}
        ${state.before_review !== null && html`
          <button type="button" disabled=${busy || mixing || !!issue}
            onClick=${() => void send({ action: 'status', before_review: state.before_review! })}>이전 검수 불러오기</button>
        `}
        ${pending && state.studio_id && html`
          <div className="rs-waiting">
            ${unconfirmedStop === state.studio_id && html`<p role="alert">현재 초대는 중단되지 않았습니다. 아래 초대의 역할을 확인하고 멈추려면 다시 중단하세요.</p>`}
            <div role="status"><strong>${assignment[pending.task]} · ${state.ports.find(row => row.role === pending.role)?.label ?? pending.role}</strong>
              <p>${releasing ? '전송 결과 확인 중' : stopping ? '중단 결과 확인 중'
                : issue ? '마지막으로 확인한 초대입니다.' : invitation[pending.state]}</p>
            </div>
            ${pending.state === 'operator' && html`
              <button type="button" className="rv-save" disabled=${busy || mixing || !!issue}
                onClick=${() => void send({ action: 'follow_up', revision: state.revision })}>
                ${pending.task === 'revise' ? '수정 요청 보내기' : '다른 역할에 질문 보내기'}
              </button>`}
            <button type="button" disabled=${stopping || releasing} onClick=${() => void send({ action: 'stop', studio_id: state.studio_id! })}>
              <${Square} size=${13} /> 초대 중단
            </button>
            <p className="rv-hint">${state.handoff ? '다음 역할 초대 허용 중 · ' : ''}화면을 닫아도 초대는 유지됩니다.</p>
          </div>
        `}
        ${state.before !== null && html`
          <button type="button" disabled=${busy || !!issue}
            onClick=${() => void send({ action: 'status', before: state.before! })}>이전 기록 불러오기</button>
        `}
        ${state.turns.length > 0 && html`<strong>참여 기록</strong><${Transcript} state=${state} />`}
        ${state.review && !pending && hasLines && (state.before !== null ? html`<p className="rv-hint">이전 기록을 모두 불러오면 대화를 합성할 수 있습니다.</p>`
          : !catalog || voiceBlocked ? html`<p className="rv-hint">목소리 설정에서 저장과 미리듣기를 마친 후 청음할 수 있습니다.</p>`
          : html`<${StudioPlayer} key=${state.revision + catalog.revision} catalog=${catalog} session=${session}
              revision=${state.revision} turns=${state.turns} suspended=${suspended} disabled=${busy || !!issue || erase} onBusy=${setMixing} />`)}
        ${!pending && (!state.studio_id || state.review) && installed.length > 0 && html`
          <fieldset className="rv-form rs-direct" disabled=${busy || mixing || !!issue || erase}>
            ${!state.studio_id && html`<label>기획과 주제
              <textarea rows=${3} maxLength=${600} value=${topic} placeholder="무엇이 궁금하십니까? 누구의 관점을 듣고 무엇을 알게 되면 마칠지 적어 주세요."
                onChange=${(e: ChangeEvent<HTMLTextAreaElement>) => setTopic(e.currentTarget.value)} />
            </label>`}
            ${!state.studio_id && html`
              <label>검수 방식
                <select aria-label="검수 방식" value=${review ? reviewChoice : ''}
                  onChange=${(e: ChangeEvent<HTMLSelectElement>) => {
                    const value = e.currentTarget.value
                    setReviewChoice(value)
                    setAutoFollowup(false)
                    if (value === role) setRole('')
                  }}>
                  <option value="">독립 검수 역할을 선택하세요</option>
                  ${installed.map(row => html`<option key=${row.role} value=${row.role}>${row.label} · ${row.role}</option>`)}
                  <option value=${direct}>검수 없이 바로 청음</option>
                </select>
              </label>
              <p className="rv-hint">${review?.mode === 'direct'
                ? '반복이나 빠진 답을 검토하지 않고 바로 기록합니다.'
                : '검수 역할을 별도 Keeper에게 연결하세요. 검수자가 승인하거나 수정 요청, 다른 역할에 질문 전달, 보류를 선택합니다. 검수와 재작성에도 모델 비용이 들 수 있습니다.'}</p>
              ${review?.mode === 'independent' && html`
                <label className="rv-ack">
                  <input type="checkbox" checked=${autoFollowup}
                    onChange=${(e: ChangeEvent<HTMLInputElement>) => setAutoFollowup(e.currentTarget.checked)} />
                  검수자가 요청한 수정과 재질문 자동 전송
                </label>
                <p className="rv-hint">${autoFollowup
                  ? '다음 역할 초대를 꺼도 수정과 검수는 반복될 수 있습니다. 중단할 때까지 모델 비용이 누적될 수 있습니다.'
                  : '승인된 대화는 초대 설정대로 이어집니다. 수정이나 재질문은 보낼 때마다 직접 확인합니다.'}</p>`}
            `}
            <label>초대할 역할
              <select aria-label="초대할 역할" value=${selected?.role ?? ''}
                onChange=${(e: ChangeEvent<HTMLSelectElement>) => setRole(e.currentTarget.value)}>
                <option value="">역할 선택</option>
                ${contributors.map(row => html`<option key=${row.role} value=${row.role}>${row.label} · ${row.role}</option>`)}
              </select>
            </label>
            ${selected && html`<code>${selected.output}</code>`}
            <label className="rv-ack">
              <input type="checkbox" checked=${handoff} onChange=${(e: ChangeEvent<HTMLInputElement>) => setHandoff(e.currentTarget.checked)} />
              Keeper가 다음 역할을 계속 초대할 수 있게 허용
            </label>
            ${state.studio_id && review?.mode === 'independent' && review.auto_followup && html`
              <p className="rv-hint">이 기획은 수정과 재질문을 자동으로 보냅니다. 다음 역할 초대를 꺼도 검수가 반복돼 비용이 누적될 수 있습니다.</p>`}
            <div className="rv-actions">
              <p className="rv-hint">${handoff ? '배선하지 않은 역할도 초대할 수 있습니다. 모든 역할의 연결을 확인하세요. 중단하거나 대화가 끝날 때까지 호출 비용이 누적될 수 있습니다.'
                : '초대받은 Keeper의 모델 호출 비용이 발생할 수 있습니다.'}</p>
              <button type="button" className="rv-save" onClick=${invite} disabled=${!selected || !review || (!state.studio_id && !topic.trim())}>
                ${state.studio_id ? '다음 역할 초대' : '기획 시작'}
              </button>
            </div>
          </fieldset>
        `}
        ${!pending && state.studio_id && html`
          <div className="rs-erase">
            ${erase ? html`
              <p>이번 기획과 모든 참여 기록을 청음실에서 지웁니다. 되돌릴 수 없습니다.</p>
              <button type="button" disabled=${busy || mixing || !!issue}
                onClick=${() => void send({ action: 'clear', revision: state.revision })}>지우기 확인</button>
              <button type="button" onClick=${() => setErase(false)}>취소</button>
            ` : html`<button type="button" disabled=${busy || mixing || !!issue}
              onClick=${() => setErase(true)}>이번 기획 지우기</button>`}
          </div>
        `}
      `}
    </div>
  `
}
