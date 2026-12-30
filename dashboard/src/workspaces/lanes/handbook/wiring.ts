import { exampleSignals } from '../patchbay-example-signals'
import { useLayoutEffect, useRef, useState, type ChangeEvent } from 'react'
import { html } from '../../../lib/html'
import { inJack, moduleAddrKey, outJack } from '../../../lib/patchbay-address'
import { gateText } from '../../../patchbay/patchbay-gate'
import {
  APPROVAL_CLEAR_LABEL, GROUP_HAS_IDLE_LABEL, canConnectJacks, newCable, rejectReasonCode, type PatchbayGroup,
} from '../../../patchbay/patchbay-model'
import { useCableActivity } from '../patchbay-cable-activity'
import { PatchbayCablesSvg, type PatchbayCablesSvgProps } from '../patchbay-cables-svg'
import { traceSignalFlow, type SignalWave } from '../patchbay-signal-flow'
import '../patchbay-jacks.css'
import '../patchbay-cables.css'
import '../patchbay-walkthrough.css'

const source = outJack('domain:tasks', 'task_submitted')
const teams = [
  { id: 'design', name: '디자인 검수팀' },
  { id: 'docs', name: '문서 검수팀' },
].map(team => ({ ...team, jack: inJack(moduleAddrKey({ kind: 'group', id: team.id }), 'dispatch_one') }))
const reply = { name: '채널로 답장', jack: inJack('keeper:review-keeper', 'connector_reply') }
const groupNameById = new Map(teams.map(team => [team.id, team.name]))
const gates = [
  { kind: 'idle', name: GROUP_HAS_IDLE_LABEL },
  { kind: 'any', name: '조건 없음' },
  { kind: 'approval', name: APPROVAL_CLEAR_LABEL },
] as const
type Gate = typeof gates[number]['kind']
type Team = typeof teams[number]
type Connection =
  | { kind: 'empty' }
  | { kind: 'armed'; error?: string }
  | { kind: 'linked'; team: Team; wave: SignalWave | null }

function condition(kind: Gate, groupId: string) {
  switch (kind) {
    case 'idle': return gateText({ kind: 'group_has_idle', groupId })
    case 'any': return null
    case 'approval': return gateText({ kind: 'approval_clear' })
  }
}

function feedback(connection: Connection) {
  if (connection.kind === 'empty') return '내보냄 잭에서 작업 제출을 누르세요.'
  if (connection.kind === 'armed') return connection.error ?? '아래에서 받을 팀의 잭을 누르세요.'
  const { team, wave } = connection
  if (!wave) return `${team.name}에 연결했습니다. 선을 눌러 통과 조건을 확인하고 제출 신호를 보내 보세요.`
  switch (wave.hops[0]?.stop) {
    case 'closed': return `조건에서 멈췄습니다. ${team.name}에 쉬는 구성원이 없습니다.`
    case 'dynamic': return '사건 확인 필요 · 기다리는 승인이 있는지 확인해야 통과 여부를 알 수 있습니다.'
    case null: return `조건 통과 · ${team.name}의 받음 잭까지 이어집니다.`
    case undefined: return '연결을 찾지 못했습니다.'
  }
}

export function Wiring() {
  const [connection, connect] = useState<Connection>({ kind: 'empty' })
  const [gate, setGate] = useState<Gate>('idle')
  const [busy, setBusy] = useState(false)
  const [chassis, setChassis] = useState<HTMLDivElement | null>(null)
  const [hover, setHover] = useState<string | null>(null)
  const gateSelect = useRef<HTMLSelectElement>(null)
  const outcome = useRef<HTMLParagraphElement>(null)
  const sequence = useRef(0)
  const team = connection.kind === 'linked' ? connection.team : null
  const wave = connection.kind === 'linked' ? connection.wave : null
  // On narrow racks the send button and the cable's status are in successive panels.
  useLayoutEffect(() => {
    if (wave) outcome.current?.scrollIntoView({ block: 'nearest', behavior: 'instant' })
  }, [wave])
  const cables = team ? [{ ...newCable([], source, team.jack, { fields: exampleSignals.submission }), gate: condition(gate, team.id) }] : []
  const groups = teams.map(({ id, name }): PatchbayGroup => ({
    id, name, description: '', instructions: '', goals: [], requiredIdentities: [], outJacks: [], checks: [], checkRuns: null,
    members: [{ name: id + '-reviewer', status: busy ? 'BUSY' : 'IDLE' }],
  }))
  const activity = useCableActivity(null, cables, 0, wave)
  const overlay: PatchbayCablesSvgProps = {
    chassisEl: chassis, cables, utilities: [], groupNameById, gateContext: { groups },
    producedByJack: new Map([[source, true]]), nowSec: Date.now() / 1000,
    selectedCableId: cables[0]?.id ?? null, hoveredCableId: hover, focusedCableIds: null,
    unsavedCableIds: new Set(), ghostWire: null, activity, workByCable: new Map(),
    previewStops: new Map(wave?.hops.flatMap(hop => hop.stop ? [[hop.cableId, hop.stop] as const] : [])),
    layoutSignature: team?.id ?? '', onHoverCable: setHover,
    onSelectCable: focusCondition, onInspectCable: focusCondition,
  }

  function focusCondition() {
    const select = gateSelect.current
    if (!select) return
    select.focus({ preventScroll: true })
    select.scrollIntoView({ block: 'nearest', behavior: 'instant' })
  }

  function receive(jack: string) {
    const check = canConnectJacks(source, jack)
    if (!check.ok) {
      connect({ kind: 'armed', error: `${rejectReasonCode(check.reason)} · 작업 제출은 검수팀에 이을 수 있습니다.` })
      return
    }
    const target = teams.find(t => t.jack === jack)
    if (target) connect({ kind: 'linked', team: target, wave: null })
  }
  function clearSignal() {
    if (connection.kind === 'linked') connect({ ...connection, wave: null })
  }
  function send() {
    if (!team) return
    const wave = traceSignalFlow(source, cables, [], { waveId: ++sequence.current, gateContext: { groups } })
    connect({ kind: 'linked', team, wave })
  }

  return html`
    <div className="split wiring">
      <section className="pb-route">
        <div className="chassis" ref=${setChassis}>
          <button type="button" className="jack source" aria-pressed=${connection.kind === 'armed'}
            onClick=${() => connect(connection.kind === 'armed' ? { kind: 'empty' } : { kind: 'armed' })}>
            <small>내보냄</small><strong>작업 제출</strong>
            <span className="pb-sock pb-sock--out" data-pb-shelf="top" data-pb-jack=${source} data-wired=${team !== null} data-tone="green">
              <span className="pb-sock-emitter"></span>
            </span>
          </button>
          <div data-pb-corridor="true"></div>
          <div className="targets">
            ${[...teams, reply].map(({ jack, name }) => html`
              <button type="button" className="jack" key=${jack} aria-pressed=${team?.jack === jack}
                disabled=${connection.kind !== 'armed'} onClick=${() => receive(jack)}>
                <span className="pb-sock pb-sock--in" data-pb-shelf="bot" data-pb-jack=${jack} data-wired=${team?.jack === jack}
                  data-flashing=${activity.reachedJacks.has(jack)} data-tone="green"><span className="pb-sock-cup"></span></span>
                <strong>${name}</strong><small>받음</small>
              </button>`)}
          </div>
          <${PatchbayCablesSvg} ...${overlay} />
        </div>
        <p ref=${outcome} role="status" data-outcome=${wave?.hops[0]?.stop ?? (wave?.reachedJacks.includes(team?.jack ?? '') ? 'passed' : connection.kind)}>
          ${feedback(connection)}
        </p>
      </section>
      <aside className="panel">
        <h2>연결 조건</h2>
        <label>통과 조건
          <select value=${gate} ref=${gateSelect} onChange=${(event: ChangeEvent<HTMLSelectElement>) => {
            const next = gates.find(g => g.kind === event.currentTarget.value)
            if (next) { setGate(next.kind); clearSignal() }
          }}>${gates.map(g => html`<option key=${g.kind} value=${g.kind}>${g.name}</option>`)}</select>
        </label>
        <label className="toggle">
          <input type="checkbox" checked=${busy} onChange=${() => { setBusy(!busy); clearSignal() }} />
          검수팀 모두 바쁨
        </label>
        <button type="button" className="run" disabled=${!team} onClick=${send}>제출 신호 보내기</button>
        ${team && html`<button type="button" onClick=${() => connect({ kind: 'empty' })}>연결 해제</button>`}
        <p>신호가 받음 잭까지 닿는지 미리 봅니다. 실제로 팀에 일을 맡기지는 않습니다.</p>
      </aside>
    </div>`
}
