import { html } from '../../../lib/html'
import type { PlanEffect, Rehearsal, TrialResult } from '../../../api/patchbay-plan-wire'
import { parseGate, gateText, type Gate } from '../../../patchbay/patchbay-gate'
import {
  humanGateLabel, parseFilterExpr, parseInJack, parseOutJack, shortJackLabel, verdictBranch, type PatchbayCable,
} from '../../../patchbay/patchbay-model'
import { outcomes } from '../patchbay-trial-outcomes'
import type { Ports } from './ports'
import type { Composition, RecipientField } from './wiring'

export function verifierInput(source: string, ports: Ports): boolean {
  const jack = parseOutJack(source)
  return ports.verdictSource !== null && jack?.owner.kind === 'domain' && jack.owner.source === 'verifier'
}

function gateLabel(gate: Gate, ports: Ports): string {
  if (gate.kind === 'all') return gate.gates.map(part => gateLabel(part, ports)).join(' · ')
  if (gate.kind === 'not') return `다음 조건이 성립하지 않을 때 (${gateLabel(gate.gate, ports)})`
  return humanGateLabel(gateText(gate), ports.names)
}

export function TrialRoute({ cable, composition, ports, repair }: {
  readonly cable: PatchbayCable; readonly composition: Composition; readonly ports: Ports
  readonly repair?: { readonly label: string; readonly open: () => void }
}) {
  const names = ports.names
  const utilities = new Map(composition.patch.utilities.map(u => [u.id, u]))
  const guard = cable.gate && parseGate(cable.gate)
  const scope = parseFilterExpr(cable.whenFilter)
  const role = composition.labels.get(cable.id) ?? '기존 연결'
  return html`
    <div className="pb-trial-route">
      <strong>${role} → ${shortJackLabel(cable.toJack, names, utilities)}</strong>
      <small>${shortJackLabel(cable.fromJack, names, utilities)}
        ${scope.kind === 'goal' && ` · 목표 ${scope.value} 범위`}
        ${guard && ` · ${gateLabel(guard, ports)}`}
      </small>
      ${repair && html`<button type="button" className="pb-btn" aria-label=${role + ' ' + repair.label}
        onClick=${repair.open}>${repair.label}</button>`}
    </div>
  `
}

const held = new Set<PlanEffect['kind']>([
  'gate_shut', 'gate_unread', 'links_unread', 'no_member', 'quorum_short', 'unread', 'withheld', 'loop',
])

function column(sample: TrialResult) {
  const byCable = new Map<string, PlanEffect[]>()
  for (const effect of sample.effects) {
    for (const id of effect.cables) {
      const list = byCable.get(id) ?? []
      list.push(effect)
      byCable.set(id, list)
    }
  }
  return { sample, byCable }
}

function Decision({ result, cable, title, ports, split }: {
  readonly result: ReturnType<typeof column>; readonly cable: PatchbayCable; readonly title: string; readonly ports: Ports
  readonly split: Composition['verdictSplit']
}) {
  const effects = result.byCable.get(cable.id)
  const counts = new Map<PlanEffect['kind'], number>()
  for (const effect of effects ?? []) counts.set(effect.kind, (counts.get(effect.kind) ?? 0) + 1)
  const output = parseOutJack(cable.fromJack)
  const arm = split && output?.owner.kind === 'utility' && output.owner.id === split.id
    && output.port.kind === 'switch_branch' ? output.port.branch : null
  const input = arm && split ? split.input : cable
  const filter = parseFilterExpr(input.whenFilter)
  const { sample } = result
  const target = parseInJack(cable.toJack)?.target
  const source = parseOutJack(sample.from)
  const direct = input.fromJack === sample.from || (input.fromJack === ports.verdictSource && verifierInput(sample.from, ports))
  const excluded = direct && (source?.owner.kind === 'domain' || source?.port.kind === 'task_submitted' || source?.port.kind === 'task_created')
    && cable.excludeActor && target?.kind === 'keeper' && target.name === sample.actor
  const scope = direct && source?.port.kind !== 'goal_event' && filter.kind === 'goal' && filter.value !== sample.goalId
  const otherBranch = arm && result.byCable.get(input.id)?.some(e => e.kind === 'forward')
    && arm !== (source?.port.kind === 'verdict_approved' ? verdictBranch.approved : verdictBranch.rejected)
  return html`
    <div className="pb-trial-decision">
      <small>${title}</small>
      ${!effects && html`<span data-effect=${scope ? 'outside' : otherBranch ? 'other' : excluded ? 'excluded' : 'none'}>
        ${scope ? '목표 범위 밖' : otherBranch ? '다른 판정 분기' : excluded ? '작성자 제외' : '전달 결정 없음'}
      </span>`}
      ${[...counts].map(([kind, count]) => html`
        <b key=${kind} data-effect=${kind} className=${held.has(kind) ? 'pb-recipe-warn' : 'pb-trial-next'}>
          ${outcomes[kind]}${count > 1 ? ` · ${count}건` : ''}
        </b>
      `)}
      ${effects?.some(effect => effect.kind === 'wake' && effect.cables.length > 1) && html`
        <small>같은 Keeper에게 가는 다른 연결과 한 번으로 합칩니다.</small>
      `}
    </div>
  `
}

export function TrialReport({ answer, composition, ports, revise }: {
  readonly answer: Rehearsal; readonly composition: Composition; readonly ports: Ports
  readonly revise: (field: RecipientField) => void
}) {
  if (answer.kind === 'blocked') return html`<p role="alert" className="pb-recipe-warn">
    켤 수 없는 구성이라 시험하지 않았습니다. ${answer.reason}
  </p>`
  const primary = column(answer.sample)
  const other = answer.withoutGoal && column(answer.withoutGoal)
  const split = verifierInput(answer.sample.from, ports) ? composition.verdictSplit : null
  const selected = (c: PatchbayCable) => c.fromJack === answer.sample.from
    || (c.fromJack === ports.verdictSource && verifierInput(answer.sample.from, ports))
  const visible = composition.patch.cables.filter(c => {
    const owner = parseOutJack(c.fromJack)?.owner
    return selected(c) || primary.byCable.has(c.id) || other?.byCable.has(c.id)
      || (owner?.kind === 'utility' && owner.id === split?.id)
  })
  const title = answer.sample.goalId ? `목표 ${answer.sample.goalId}` : '선택한 사건'
  const includesPanel = answer.sample.effects.some(effect => effect.kind === 'panel')
  const repair = (id: string) => {
    const fields = composition.recipientFields.get(id)
    if (!fields) return
    const saw = (kind: PlanEffect['kind']) => [primary, other].some(run =>
      run?.byCable.get(id)?.some(decision => decision.kind === kind))
    // Lowering a count cannot help an empty group or a request for one.
    const { count, target } = fields
    const empty = saw('no_member')
    if (!empty && !saw('quorum_short')) return
    return !empty && count
      ? { label: '배정 인원 조정', open: () => revise(count) }
      : { label: '받는 곳 변경', open: () => revise(target) }
  }
  return html`
    <section className="pb-trial-results" aria-label="서버의 경로 판정" data-testid="recipe-trial-results">
      <h4>${shortJackLabel(answer.sample.from, ports.names)} · ${other ? '연결된 목표만 바꾼 결과' : '서버의 경로 판정'}</h4>
      ${visible.some(c => !selected(c) && parseOutJack(c.fromJack)?.owner.kind !== 'utility') && html`
        <p className="pb-recipe-warn">같은 사건을 듣는 다른 출력의 연결도 있습니다.</p>
      `}
      ${visible.map(cable => html`
        <div className="pb-trial-row" key=${cable.id} data-cable=${cable.id}>
          <${TrialRoute} cable=${cable} composition=${composition} ports=${ports} repair=${repair(cable.id)} />
          <div className="pb-trial-pair">
            <${Decision} title=${title} result=${primary} cable=${cable} ports=${ports} split=${split} />
            ${other && html`<${Decision} title="목표 연결 없음" result=${other} cable=${cable} ports=${ports} split=${split} />`}
          </div>
        </div>
      `)}
      ${includesPanel && html`<p>심의 요청에서 시험을 마쳤습니다. 실제 모델의 답이나 심의 실패는 별도 사건입니다.</p>`}
      <p>시험 당시의 판정입니다. 수신 여부는 저장하고 켠 패치의 통과 기록에서 확인하세요.</p>
    </section>
  `
}
