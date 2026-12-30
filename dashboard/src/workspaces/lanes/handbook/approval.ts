import { useId, useState, type ChangeEvent, type ReactNode } from 'react'
import { html } from '../../../lib/html'
import { approvalRuleLabel as label } from '../../../lib/patchbay-approval-labels'
import { gateDecisionLabel } from '../../../lib/gate-approval-labels'
import type { ShellIconName } from '../../../shell/icons'
import { ApprovalEdge, ApprovalNode, gateTemplate } from '../patchbay-approval-nodes'
import { savedApprovalChoices } from '../patchbay-saved-approvals'

const keeper = 'review-keeper'
const effects = ['answers_here', 'posts_elsewhere'] as const
const policy = { readable: true, problems: [], writers: ['guest', 'linked_person'], effects }
const signals = [
  { id: 'receive', name: '채널 요청' },
  { id: 'reply', name: '최종 답장' },
  ...effects.map(id => ({ id, name: label(id) })),
] as const

const devices = {
  receive: { icon: 'chat', title: 'Slack 채널', value: '#디자인-리뷰', description: '이 채널에서 주인을 부른 메시지가 Keeper의 받은함에 들어갑니다.' },
  keeper: { icon: 'keepers', title: 'Keeper', value: keeper, description: '원래 스레드로 보내는 최종 답장과 작업 도중 도구로 게시하는 글은 다른 경로를 거칩니다.' },
  reply: { icon: 'send', title: '최종 답장', value: '원래 스레드', description: '최종 답장 검토는 답장 케이블에 있습니다. 아래 도구 승인 규칙을 바꿔도 이 답장에는 영향을 주지 않습니다.' },
  tool: { icon: 'work', title: '도구로 게시', value: keeper, description: '연결된 사람과 초대받은 손님의 글을 처리할 때 승인을 요청할 동작을 고르세요.' },
  gate: { icon: 'lock', title: '승인 Gate', value: '요청자와 출처', description: '저장된 규칙과 도구 호출을 대조합니다. 자동 판정을 요청하거나 사람에게 바로 확인합니다.' },
  judge: { icon: 'models', title: '공용 Judge', value: gateTemplate.key, description: '요청과 게시 대상이 일치하는지 확인합니다. 추가 확인이 필요하면 사람에게 묻습니다.' },
  person: { icon: 'account', title: '사람에게 확인', value: '직접 또는 추가 확인', description: '응답을 기다리는 동안 도구 실행은 보류됩니다. 신호 추적에서 대기 중인 예시를 확인하세요.' },
} as const

type Device = keyof typeof devices
type Effect = typeof effects[number]
type Signal = typeof signals[number]['id']

// Match the sample's one saved rule. A match does not predict a real Gate verdict.
function testRoute(signal: Signal, saved: readonly Effect[]) {
  if (signal === 'receive') return { node: 'receive', outcome: 'received', message: '채널 요청이 Keeper 받은함까지 이어집니다.' } as const
  if (signal === 'reply') return { node: 'reply', outcome: 'reply', message: '최종 답장은 답장 케이블을 따라 원래 스레드로 갑니다.' } as const
  const snapshot = { id: 'channel', name: '채널', enabled: true, outsideText: [{ keeper, writers: policy.writers, ask: saved }] }
  const choices = savedApprovalChoices({ patches: [snapshot], read: 'loaded', hasRefusals: false }, policy, keeper, 'linked_person')
  if (choices === null) return { node: 'tool', outcome: 'unknown', message: '저장된 범위를 확인할 수 없습니다.' } as const
  if (choices.selected.some(row => row.effect === signal)) {
    return { node: 'gate', outcome: 'matched', message: '승인 Gate 도착 · 이 예시의 저장 규칙에 해당합니다.' } as const
  }
  return { node: 'tool', outcome: 'unmatched', message: '이 패치의 승인 범위 밖입니다. 다른 규칙과 도구 권한은 별도로 적용됩니다.' } as const
}

export function Rack({ next }: { readonly next: ReactNode }) {
  const settings = useId()
  const [picked, pick] = useState<Device>('tool')
  const [saved, save] = useState<readonly Effect[]>(effects)
  const [draft, edit] = useState<readonly Effect[]>(effects)
  const [signal, choose] = useState<Signal>('posts_elsewhere')
  const [result, report] = useState<ReturnType<typeof testRoute> | null>(null)
  const dirty = effects.some(id => saved.includes(id) !== draft.includes(id))
  function node(id: Device) {
    const { icon, title, value } = devices[id]
    return html`<${ApprovalNode} icon=${icon} title=${title} value=${value}
      action=${{ click: () => pick(id), expanded: picked === id, controls: settings }} />`
  }
  function run() {
    const next = testRoute(signal, saved)
    pick(next.node)
    report(next)
  }
  return html`
    <div className="split">
      <section className="bench">
        <div className="pb-route" data-outcome=${result?.outcome}>
          <h2>패치 케이블</h2>
          <div className="pb-node-path direct">
            ${node('receive')}<${ApprovalEdge} />${node('keeper')}<${ApprovalEdge} />${node('reply')}
          </div>
          <h2>서버 공용 승인 회로 <small>도구 실행 전</small></h2>
          <div className="pb-node-path pb-shared-path">
            ${node('tool')}<${ApprovalEdge} />${node('gate')}<${ApprovalEdge} />
            <div className="pb-approval-branches" data-branch="true">
              <div className="pb-approval-branch">${node('judge')}</div>
              <div className="pb-approval-branch">${node('person')}</div>
            </div>
          </div>
        </div>
        <div className="panel">
          <div className="row">
            <label>시험 신호<select value=${signal} onChange=${(event: ChangeEvent<HTMLSelectElement>) => {
              const next = signals.find(s => s.id === event.currentTarget.value)
              if (next) { choose(next.id); report(null) }
            }}>${signals.map(s => html`<option key=${s.id} value=${s.id}>${s.name}</option>`)}</select></label>
            <button type="button" className="run" onClick=${run}>신호 시험</button>
          </div>
          <p role="status" data-outcome=${result?.outcome}>${result?.message ?? '연결된 사람이 쓴 글을 기준으로 저장된 규칙을 확인합니다.'}</p>
        </div>
      </section>
      <aside id=${settings} className="panel">
        <p className="kicker">${devices[picked].value}</p>
        <h2>${devices[picked].title}</h2>
        <p>${devices[picked].description}</p>
        ${picked === 'tool' ? html`
          <fieldset>
            <legend>승인을 요청할 동작</legend>
            ${effects.map(id => html`<label key=${id}>
              <input type="checkbox" checked=${draft.includes(id)}
                onChange=${() => edit(effects.filter(e => e === id ? !draft.includes(e) : draft.includes(e)))} />
              ${label(id)}
            </label>`)}
          </fieldset>
          <p role="status">${!draft.length ? '동작을 하나 이상 선택하세요.'
            : dirty ? '초안 편집 중 · 시험은 저장본을 사용합니다.' : '저장된 예시와 같습니다.'}</p>
          <div className="row">
            <button type="button" className="run" disabled=${!dirty || !draft.length} onClick=${() => { save(draft); report(null) }}>예시 저장</button>
            <button type="button" disabled=${!dirty} onClick=${() => edit(saved)}>되돌리기</button>
          </div>
        ` : html`<button type="button" onClick=${() => pick('tool')}>승인 규칙 보기${dirty ? ' · 초안' : ''}</button>`}
        ${next}
      </aside>
    </div>`
}

const records = [
  { verdict: 'reject', time: '14:32', writer: 'linked_person', effect: 'posts_elsewhere',
    reason: '요청에서 다른 대화에 게시할 근거나 대상 채널을 확인하지 못했습니다.' },
  { verdict: 'waiting', time: '14:24', writer: 'guest', effect: 'answers_here',
    reason: '손님의 게시 요청을 운영자에게 전달했습니다. 아직 답이 없습니다.' },
  { verdict: 'approve', time: '14:07', writer: 'linked_person', effect: 'answers_here',
    reason: '요청받은 작업과 게시할 스레드가 일치합니다. 실행 허용 이후의 전송 결과는 이 기록에 없습니다.' },
] as const

type RecordRow = typeof records[number]
const verdictName = (row: RecordRow) => row.verdict === 'waiting' ? '사람 응답 대기' : gateDecisionLabel(row.verdict)

export function Trace({ next }: { readonly next: ReactNode }) {
  const [record, select] = useState<RecordRow>(records[0])
  const [filtered, filter] = useState(false)
  const [step, inspect] = useState<'call' | 'gate' | 'source' | 'end'>('end')
  const waiting = record.verdict === 'waiting'
  const verdict = verdictName(record)
  const notes = {
    call: `${keeper}가 ${label(record.writer)}의 요청을 처리하다 글 게시를 요청했습니다.`,
    gate: `요청 당시 저장된 승인 범위에 ‘${label(record.effect)}’가 포함되어 있었습니다.`,
    source: waiting ? 'Gate가 공용 Judge를 거치지 않고 직접 사람에게 확인했습니다.' : `공용 Judge가 ${gateTemplate.key} 지시문으로 요청과 게시 대상을 비교했습니다.`,
    end: record.reason,
  }
  function node(id: keyof typeof notes, icon: ShellIconName, title: string, value: string) {
    return html`<${ApprovalNode} icon=${icon} title=${title} value=${value}
      action=${{ click: () => inspect(id), expanded: step === id, controls: 'trace-note' }} />`
  }
  function open(next: RecordRow) { select(next); inspect('end') }
  return html`
    <div className="split trace">
      <section className="panel records">
        <h2>도구 승인 기록</h2>
        <label>판정 결과<select value=${filtered ? record.verdict : 'all'} onChange=${(event: ChangeEvent<HTMLSelectElement>) => {
          const choice = records.find(row => row.verdict === event.currentTarget.value)
          filter(choice !== undefined)
          if (choice) open(choice)
        }}>
          <option value="all">전체</option>
          ${records.map(row => html`<option key=${row.verdict} value=${row.verdict}>${verdictName(row)}</option>`)}
        </select></label>
        ${records.filter(row => !filtered || record === row).map(row => html`
          <button key=${row.time} type="button" data-verdict=${row.verdict} aria-pressed=${record === row} onClick=${() => open(row)}>
            <time>${row.time}</time><span>${verdictName(row)}</span><strong>${label(row.effect)}</strong>
          </button>`)}
      </section>
      <section className="bench">
        <div className="pb-route">
          <h2>${label(record.effect)} <small>${record.time} · ${label(record.writer)}</small></h2>
          <div className="pb-node-path pb-shared-path">
            ${node('call', 'keepers', '도구 호출', keeper)}<${ApprovalEdge} />
            ${node('gate', 'lock', '승인 Gate', '규칙 일치')}<${ApprovalEdge} />
            ${waiting ? node('source', 'account', '사람에게 확인', '직접 요청') : node('source', 'models', '공용 Judge', '자동 판정')}
            <${ApprovalEdge} />${node('end', waiting ? 'timeline' : record.verdict === 'reject' ? 'x' : 'check', '결과', verdict)}
          </div>
        </div>
        <div className="panel" id="trace-note" aria-live="polite" data-verdict=${record.verdict}>
          <h2>${step === 'end' ? verdict : '이 단계에서 한 일'}</h2>
          <p>${notes[step]}</p>
        </div>
        <p>호출 당시의 예시 기록입니다. 지금 수정한 규칙은 과거 기록을 바꾸지 않습니다. ${next}</p>
      </section>
    </div>`
}
