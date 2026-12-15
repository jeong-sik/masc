import { useLayoutEffect, useRef, useState, type ChangeEvent } from 'react'
import { ArrowRight, Cable, RotateCw, Square } from 'lucide-react'
import { html } from '../../lib/html'
import { patchbayPath } from '../../routes/paths'
import { updateStudio, type StudioCommand, type StudioState } from './radio-studio'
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
  pending: 'Patchbay로 초대를 보내는 중',
  retained: '신호 접수 · 응답 대기 중',
  failed: '전달 실패 · 배선을 확인하고 중단한 뒤 다시 초대하세요.',
  changed: '역할이나 말투 지시가 달라졌습니다. 중단한 뒤 다시 초대하세요.',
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

function Transcript({ state }: { state: StudioState }) {
  const names = new Map(state.ports.map(row => [row.role, row.label]))
  return html`
    <ol className="rs-turns" aria-label="참여 기록">
      ${state.turns.map(turn => html`
        <li key=${turn.id} data-decision=${turn.decision}>
          <div><strong>${turn.actor}</strong> ${names.get(turn.role) ?? turn.role} · ${choice[turn.decision]}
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
  const [handoff, setHandoff] = useState(false)
  const [busy, setBusy] = useState(false)
  const [mixing, setMixing] = useState(false)
  const [issue, setIssue] = useState('')
  const [erase, setErase] = useState(false)
  const request = useRef<StudioCommand | null>(null)
  const [stopping, setStopping] = useState(false)
  const pending = state?.pending
  const installed = state?.ports.filter(row => row.installed) ?? []
  const selected = installed.find(port => port.role === role)
  const hasLines = state?.turns.some(t => t.decision === 'speak')

  async function send(command: StudioCommand) {
    if (!session.current() || suspended || mixing) return
    if (request.current && !(command.action === 'stop' && request.current.action === 'status')) return
    request.current = command
    const current = () => command === request.current && session.current()
    setStopping(command.action === 'stop')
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
        setHandoff(false)
      }
    } catch (error) {
      if (current()) setIssue(error instanceof Error ? error.message : '청음실을 다시 읽어 주세요.')
    } finally {
      if (current()) {
        request.current = null
        setStopping(false)
        setBusy(false)
      }
    }
  }
  useLayoutEffect(() => () => { request.current = null }, [session])
  useLayoutEffect(() => {
    if (!suspended && !state && !busy && !issue) void send({ action: 'status' })
  }, [session, suspended, state, busy, issue])
  useLayoutEffect(() => {
    if (busy || suspended || issue || !pending || !['pending', 'retained'].includes(pending.state)) return
    const timer = setTimeout(() => void send({ action: 'status' }), 2500)
    return () => clearTimeout(timer)
  }, [busy, suspended, issue, pending])

  function invite() {
    if (!state || !selected || pending || issue) return
    const target = { revision: state.revision, role: selected.role, handoff }
    void send(state.studio_id ? { action: 'invite', ...target } : { action: 'start', topic: topic.trim(), ...target })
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
        ${pending && state.studio_id && html`
          <div className="rs-waiting">
            <div role="status"><strong>${state.ports.find(row => row.role === pending.role)?.label ?? pending.role}</strong>
              <p>${invitation[pending.state]}</p>
            </div>
            <button type="button" disabled=${stopping} onClick=${() => void send({ action: 'stop', studio_id: state.studio_id! })}>
              <${Square} size=${13} /> 초대 중단
            </button>
            <p className="rv-hint">${state.handoff ? '다음 역할 초대 허용 중 · ' : ''}화면을 닫아도 초대는 유지됩니다.</p>
          </div>
        `}
        ${state.before !== null && html`
          <button type="button" disabled=${busy || !!issue}
            onClick=${() => void send({ action: 'status', before: state.before! })}>이전 기록 불러오기</button>
        `}
        ${state.turns.length > 0 && html`<${Transcript} state=${state} />`}
        ${!pending && hasLines && (state.before !== null ? html`<p className="rv-hint">이전 기록을 모두 불러오면 대화를 합성할 수 있습니다.</p>`
          : !catalog || voiceBlocked ? html`<p className="rv-hint">목소리 설정에서 저장과 미리듣기를 마친 후 청음할 수 있습니다.</p>`
          : html`<${StudioPlayer} key=${state.revision + catalog.revision} catalog=${catalog} session=${session}
              revision=${state.revision} turns=${state.turns} suspended=${suspended} disabled=${busy || !!issue || erase} onBusy=${setMixing} />`)}
        ${!pending && installed.length > 0 && html`
          <fieldset className="rv-form rs-direct" disabled=${busy || mixing || !!issue || erase}>
            ${!state.studio_id && html`<label>기획과 주제
              <textarea rows=${3} maxLength=${600} value=${topic} placeholder="무엇이 궁금한가요? 누구의 관점을 듣고 무엇을 알게 되면 마칠지 적어 주세요."
                onChange=${(e: ChangeEvent<HTMLTextAreaElement>) => setTopic(e.currentTarget.value)} />
            </label>`}
            <label>초대할 역할
              <select aria-label="초대할 역할" value=${selected?.role ?? ''}
                onChange=${(e: ChangeEvent<HTMLSelectElement>) => setRole(e.currentTarget.value)}>
                <option value="">역할 선택</option>
                ${installed.map(row => html`<option key=${row.role} value=${row.role}>${row.label} · ${row.role}</option>`)}
              </select>
            </label>
            ${selected && html`<code>${selected.output}</code>`}
            <label className="rv-ack">
              <input type="checkbox" checked=${handoff} onChange=${(e: ChangeEvent<HTMLInputElement>) => setHandoff(e.currentTarget.checked)} />
              Keeper가 다음 역할을 계속 초대할 수 있게 허용
            </label>
            <div className="rv-actions">
              <p className="rv-hint">${handoff ? '배선하지 않은 역할도 초대할 수 있습니다. 모든 역할의 연결을 확인하세요. 중단하거나 대화가 끝날 때까지 호출 비용이 누적될 수 있습니다.'
                : '초대받은 Keeper의 모델 호출 비용이 발생할 수 있습니다.'}</p>
              <button type="button" className="rv-save" onClick=${invite} disabled=${!selected || (!state.studio_id && !topic.trim())}>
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
