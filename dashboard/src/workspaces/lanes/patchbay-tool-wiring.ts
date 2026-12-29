/** The rack can start a tool cable before the patch has a judge. The chosen
 *  effect never widens to "any" while the two ends are being connected. */
import {
  useId, useImperativeHandle, useLayoutEffect, useRef, useState,
  type ChangeEvent, type KeyboardEvent, type MouseEvent, type RefObject,
} from 'react'
import { html } from '../../lib/html'
import { isDismissEscape } from '../../lib/keyboard'
import { inJack, outJack } from '../../lib/patchbay-address'
import { approvalRuleLabel } from '../../lib/patchbay-approval-labels'
import { effectFilterLabel, parseEffectFilter } from '../../patchbay/patchbay-effect-filter'
import {
  cableSignature, parseGateExpr, parseOutJack, type PatchbayCable, type PatchbayJudge, type PatchbayPatch,
} from '../../patchbay/patchbay-model'
import { splitToolScope, type ToolConnection, type ToolSplit } from '../../patchbay/patchbay-tool-branch'
import { ApprovalEdge } from './patchbay-approval-nodes'
import { NewJudge, type JudgeEntry } from './patchbay-judges'
import { keeperKey } from './patchbay-rack-helpers'
import { ToolSplitPreview } from './patchbay-tool-split'

export type StartToolSplit = (keeper: string, plan: ToolSplit, origin: HTMLButtonElement | null) => void

interface ToolScope {
  readonly patch: PatchbayPatch
  readonly peers: readonly PatchbayPatch[]
  readonly keepers: readonly string[]
  readonly effects: readonly string[]
  readonly pause: string | null
  readonly entry: JudgeEntry
  readonly fromCable: RefObject<StartToolSplit | null>
  readonly inspect: (id: string) => void
}

interface Props extends ToolScope {
  readonly preferred?: string
  readonly startEditing?: () => void
  readonly connect: (request: ToolConnection) => boolean
}

// Include hidden cables and closed conditions. If the scope cannot be read,
// let the operator inspect it without treating it as a confirmed match.
function keeperWires({ patch, peers, effects }: ToolScope, keeper: string) {
  const key = keeperKey(keeper)
  const from = outJack(key, 'tool_input')
  const to = inJack(key, 'tool_run')
  const read = (patch: PatchbayPatch) => patch.cables.flatMap(cable => {
    if (cable.fromJack !== from || cable.toJack !== to) return []
    const filter = parseEffectFilter(cable.whenFilter)
    const covers = (effect: string) => filter.kind !== 'these' || filter.effects.includes(effect)
    return [{ patch, cable, filter, covers }]
  })
  const here = read(patch)
  const peersHere = peers.flatMap(read)
  const match = (effect: string) => {
    const local = here.filter(wire => wire.covers(effect))
    const other = peersHere.filter(wire => wire.covers(effect))
    const source = local.length === 1 && !other.length ? local[0]?.cable : null
    const candidate = source && patch.judges?.some(row => row.id === source.judge)
      ? splitToolScope(source, effect, effects) : null
    return { local, other, source, candidate }
  }
  // Group by the competing cable. A wire taking every call or an unreadable
  // scope needs one explanation, even when it affects many choices.
  const conflicts = (id: string) => {
    const selected = here.find(row => row.cable.id === id)
    // The effect picker already explains how to repair this wire. Until
    // then we cannot attribute an overlap to any of its neighbours.
    if (!selected || selected.filter.kind === 'unreadable') return null
    return [...here, ...peersHere].flatMap(row => {
      if (row === selected) return []
      const shared = effects.filter(effect => selected.covers(effect) && row.covers(effect))
      if (!shared.length) return []
      return [{ patch: row.patch, cable: row.cable, shared: row.filter.kind === 'unreadable' ? null : shared }]
    })
  }
  return { match, conflicts }
}

// Only the picker resets with the cable signature. The status announcing
// scope changes must survive a check, an uncheck and a change of condition.
function SplitPicker({ keeper, options, disabled, start }: {
  readonly keeper: string
  readonly options: readonly ToolSplit[]
  readonly disabled: boolean
  readonly start: RefObject<StartToolSplit | null>
}) {
  const [picked, pick] = useState('')
  const plan = options.find(item => item.key === picked)
  return html`
    <label>분리할 작업
      <select className="pb-dsl-select" value=${plan?.effect ?? ''} disabled=${disabled}
        onChange=${(event: ChangeEvent<HTMLSelectElement>) =>
          pick(options.find(item => item.effect === event.currentTarget.value)?.key ?? '')}>
        <option value="">작업 선택</option>
        ${options.map(item => html`<option key=${item.effect} value=${item.effect}>${approvalRuleLabel(item.effect)}</option>`)}
      </select>
    </label>
    <button type="button" className="pb-btn" disabled=${disabled || !plan}
      onClick=${(event: MouseEvent<HTMLButtonElement>) => {
        if (plan && !disabled) start.current?.(keeper, plan, event.currentTarget)
      }}>분리 미리보기</button>
  `
}

function alwaysClosed(cable: PatchbayCable) {
  return parseGateExpr(cable.gate).kind === 'always_closed'
}

/** The inspector can enter the same editor from either rack mode. */
export function SplitFromCable({ scope, cable }: { readonly scope: ToolScope; readonly cable: PatchbayCable }) {
  const from = parseOutJack(cable.fromJack)
  if (from?.owner.kind !== 'keeper' || from.port.kind !== 'tool_input') return null
  const keeper = from.owner.name
  if (!scope.keepers.includes(keeper)) return null
  const wires = keeperWires(scope, keeper)
  const options = scope.effects.flatMap(effect => {
    const { candidate } = wires.match(effect)
    return candidate?.source.id === cable.id ? [candidate] : []
  })
  const conflicts = wires.conflicts(cable.id)
  if (!conflicts) return null
  const rows = conflicts.map(({ patch, cable: other, shared }) => {
    const closed = alwaysClosed(other)
    const overlap = shared ? `작업 겹침 · ${shared.map(approvalRuleLabel).join(' · ')}` : '작업 범위 확인 불가'
    return { patch, other, closed, label: closed ? `${overlap} · 항상 차단` : overlap }
  })
  const gateNote = alwaysClosed(cable) ? '선택한 선을 ‘항상 차단’으로 설정해도 작업 범위는 그대로입니다.'
    : rows.some(row => row.closed) ? '‘항상 차단’은 실행만 막습니다. 작업 범위는 그대로입니다.' : ''
  const notice = rows.length
    ? [...rows.map(({ patch, other, label }) => `${patch.id} · ${other.id} · ${label}.`), gateNote].join(' ').trim()
    : '현재 작업 목록에서 겹치는 선이 없습니다.'
  const reason = scope.pause ?? (scope.entry.value ? '작성 중인 심판을 먼저 추가하거나 취소하세요.' : null)
  return html`
    <span className="sr-only" role="status" aria-label="작업 겹침 알림" aria-atomic="true">${notice}</span>
    ${(options.length > 0 || rows.length > 0) && html`<div className="pb-split-pick">
      ${options.length > 0 && html`<${SplitPicker} key=${cableSignature(cable)} keeper=${keeper}
        options=${options} disabled=${!!reason} start=${scope.fromCable} />`}
      ${rows.length > 0 && html`
        <div className="pb-split-conflicts" role="group" aria-label="함께 확인할 케이블">
          <strong>${conflicts.some(row => row.shared)
            ? '검토할 호출에서 겹친 작업을 한 선에만 남기세요.'
            : '다른 케이블의 검토 범위를 먼저 확인하세요.'}</strong>
          ${gateNote && html`<span>${gateNote}</span>`}
          ${rows.map(({ patch, other, label }) => html`
            <div key=${JSON.stringify([patch.id, other.id])}>
              <span>${label}</span>
              ${patch.id === scope.patch.id ? html`
                <button type="button" className="pb-btn" disabled=${!!reason}
                  onClick=${() => scope.inspect(other.id)}>이 패치 · ${other.judge || '심판 미지정'} · ${other.id} 열기</button>`
                : html`<span>${patch.name && patch.name !== patch.id ? `${patch.name} (${patch.id})` : patch.id} · ${other.id}</span>`}
            </div>
          `)}
        </div>
      `}
      ${reason && html`<span>${reason}</span>`}
    </div>`}
  `
}

export function ToolWiring(props: Props) {
  const { patch, keepers, preferred, effects, pause, entry, startEditing, inspect, connect } = props
  const wiring = entry.value?.wiring
  const [picked, pick] = useState(wiring?.keeper ?? preferred ?? (keepers.length === 1 ? keepers[0]! : ''))
  const [task, choose] = useState(wiring?.effect ?? '')
  const [assignment, assign] = useState('')
  const [dividing, divide] = useState<{ key: string; origin: HTMLButtonElement | null } | null>(null)
  const [open, show] = useState(!!wiring)
  const id = useId()
  const judgePicker = useRef<HTMLSelectElement>(null)
  const firstAction = useRef<HTMLButtonElement>(null)
  const splitButton = useRef<HTMLButtonElement>(null)
  const focusAfter = useRef<'new' | 'pick' | 'split' | HTMLButtonElement | null>(null)
  useLayoutEffect(() => {
    const next = focusAfter.current
    if (!next) return
    const target = typeof next === 'object' && next.isConnected && !next.disabled ? next
      : next === 'new' ? entry.field.current
      : next !== 'pick' && splitButton.current ? splitButton.current : judgePicker.current ?? firstAction.current
    focusAfter.current = null
    if (target && !target.disabled) target.focus()
    else entry.opener.current?.focus()
  }, [wiring, startEditing, entry.field, entry.opener, dividing])
  const judges = patch.judges ?? []
  // Keep an unfinished form bound to its original pair across a roster change.
  const keeper = wiring?.keeper ?? picked
  const effect = wiring?.effect ?? task
  const missingKeeper = keeper !== '' && !keepers.includes(keeper)
  const missingTask = effect !== '' && !effects.includes(effect)
  const match = open && keeper && effect && !missingKeeper && !missingTask ? keeperWires(props, keeper).match(effect) : null
  const { local, other, source, candidate } = match ?? { local: [], other: [], source: null, candidate: null }
  const requested = wiring ? wiring.splitKey : dividing?.key ?? null
  const split = candidate?.key === requested ? candidate : null
  const choices = judges.filter(row => row.id !== split?.judge)
  const judge = choices.some(row => row.id === assignment) ? assignment : ''
  const reset = () => { assign(''); divide(null) }
  const paused = pause ?? (entry.pending?.wiring === null ? '작성 중인 심판을 먼저 추가하거나 취소하세요.' : null)
  const startSplit: StartToolSplit = (name, plan, origin) => {
    if (paused || wiring || (origin && entry.value)) return
    focusAfter.current = 'pick'
    pick(name)
    choose(plan.effect)
    assign('')
    divide({ key: plan.key, origin })
    show(true)
    startEditing?.()
  }
  useImperativeHandle(props.fromCable, () => startSplit)
  const cancel = () => {
    focusAfter.current = requested ? dividing?.origin ?? 'split' : 'pick'
    reset()
    if (wiring) entry.clear()
  }
  const reason = paused ?? (missingKeeper || missingTask ? '선택한 Keeper나 작업이 목록에 없습니다. 다시 확인해 주세요.'
    : !match ? 'Keeper와 작업을 고르면 연결된 케이블을 먼저 확인합니다.'
    : requested && !split ? '기존 연결이나 작업 범위가 바뀌었습니다. 분리를 취소하고 다시 확인하세요.'
    : split ? null
    : candidate && !wiring ? '이 작업만 다른 심판에게 맡기거나 케이블 전체를 편집할 수 있습니다.'
    : source ? '이 작업의 심판을 바꾸려면 케이블을 여세요.'
    : local.length || other.length ? '같은 Keeper의 작업 범위가 겹치지 않도록 아래 케이블을 먼저 확인하세요.'
    : null)
  const submit = (choice: string | PatchbayJudge) => {
    if (startEditing || reason || !choice || !connect({ keeper, judge: choice, route: split ?? { kind: 'single', effect } })) return
    reset()
    entry.clear()
  }
  const destination = () => {
    if (!requested && local.length) return html`
      ${local.map(({ cable }, index) => html`
        <button type="button" key=${cable.id} className="pb-btn" ref=${index === 0 ? firstAction : undefined}
          disabled=${!!pause} onClick=${() => inspect(cable.id)}>
          ${cable.judge || '심판 미지정'} · 케이블 열기${local.length > 1 && ` · ${cable.id}`}
        </button>`)}
      ${candidate && !wiring && html`<button type="button" className="pb-btn" ref=${splitButton} disabled=${!!paused}
        onClick=${() => startSplit(keeper, candidate, null)}>이 작업만 분리</button>`}
    `
    if (!requested && other.length) return html`<strong>다른 패치의 케이블 확인</strong>`
    if (startEditing) return html`<button type="button" className="pb-btn" disabled=${!!paused}
      onClick=${() => { focusAfter.current = 'pick'; startEditing() }}>연결 편집 시작</button>`
    if (wiring) return html`<strong>새 심판</strong>`
    if (entry.pending) return html`<button type="button" className="pb-btn" onClick=${entry.focus}>작성 중인 심판으로 이동</button>`
    return html`
      ${choices.length > 0 && html`
        <label>패치 심판
          <select className="pb-dsl-select" ref=${judgePicker} value=${judge}
            onChange=${(e: ChangeEvent<HTMLSelectElement>) => assign(e.currentTarget.value)}>
            <option value="">심판 선택</option>
            ${choices.map(row => html`<option key=${row.id} value=${row.id}>${row.id}</option>`)}
          </select>
        </label>
        ${!requested && html`<button type="button" className="pb-btn" disabled=${!!reason || !judge}
          onClick=${() => submit(judge)}>초안에 연결</button>`}
      `}
      <button type="button" className="pb-btn" ref=${firstAction} disabled=${!!reason} onClick=${() => {
        focusAfter.current = 'new'
        entry.start(judges.map(row => row.id), { keeper, effect, splitKey: requested })
      }}>새 심판 만들기</button>
    `
  }
  return html`
    <section className="pb-tool-wiring" data-testid="pb-tool-wiring" aria-label="작업별 심판"
      onKeyDown=${(event: KeyboardEvent<HTMLElement>) => {
        if (open && isDismissEscape(event)) {
          event.stopPropagation()
          show(false)
          entry.opener.current?.focus()
        }
      }}>
      <button type="button" className="pb-btn" ref=${entry.opener} aria-expanded=${open} aria-controls=${id}
        onClick=${() => show(!open)}>패치 전용 심판 연결</button>
      <span>도구 호출 → 도구 실행${entry.pending?.wiring && ' · 심판 작성 중'}</span>
      <div className="pb-tool-body" id=${id} hidden=${!open}>
        ${(open || wiring) && html`
          <p>게시와 코드 실행에 다른 심판을 연결할 수 있습니다. 연결하지 않은 작업의 승인은 기존 Gate 설정을 따릅니다.</p>
          <p role="note">케이블을 하나만 켜도 이 Keeper는 내장 도구로 읽기만 할 수 있고, 클라이언트에 직접 연결한 MCP 서버는 해당 턴에서 빠집니다.</p>
          <div className="pb-node-path">
            <label>Keeper
              <select className="pb-dsl-select" disabled=${!!wiring} value=${keeper}
                onChange=${(e: ChangeEvent<HTMLSelectElement>) => { pick(e.currentTarget.value); reset() }}>
                <option value="">Keeper 선택</option>
                ${missingKeeper && html`<option value=${keeper} disabled>${keeper} (목록에 없음)</option>`}
                ${keepers.map(name => html`<option key=${name} value=${name}>${name}</option>`)}
              </select>
            </label>
            <${ApprovalEdge} />
            <label>검토할 작업
              <select className="pb-dsl-select" disabled=${!!wiring} value=${effect}
                onChange=${(e: ChangeEvent<HTMLSelectElement>) => { choose(e.currentTarget.value); reset() }}>
                <option value="">작업 선택</option>
                ${missingTask && html`<option value=${effect} disabled>${approvalRuleLabel(effect)} (목록에 없음)</option>`}
                ${effects.map(name => html`<option key=${name} value=${name}>${approvalRuleLabel(name)}</option>`)}
              </select>
            </label>
            <${ApprovalEdge} />
            <div className="pb-tool-destination">${destination()}</div>
          </div>
          ${split && html`<${ToolSplitPreview} split=${split} target=${wiring ? entry.value?.judge.id ?? '' : judge} />`}
          <div role="status">
            <p>${reason ?? (startEditing ? '연결을 만들려면 편집을 시작하세요.'
              : !wiring && !judge ? (choices.length ? '심판을 선택하거나 새로 만드세요.' : '새 심판을 만들어 이 작업에 연결하세요.')
              : '패치를 저장하고 켜면 적용됩니다. 저장할 때 다른 패치와 겹치는 작업을 확인합니다.')}</p>
            ${!split && (local.length > 0 || other.length > 0) && html`<ul>
              ${[...local, ...other].map(({ patch: source, cable, filter }) => html`
                <li key=${JSON.stringify([source.id, cable.id])}>
                  ${source.id === patch.id ? '이 패치' : source.name || source.id} · ${cable.id} · ${filter.kind === 'unreadable' ? '작업 범위 확인 불가' : effectFilterLabel(cable.whenFilter)}
                </li>`)}
            </ul>`}
          </div>
          ${requested && !wiring && html`<div className="pb-approval-actions">
            ${split && !startEditing && choices.length > 0 && html`
              <button type="button" className="pb-btn" disabled=${!!reason || !judge}
                onClick=${() => submit(judge)}>초안에서 분리</button>
            `}
            <button type="button" className="pb-btn pb-btn--quiet" onClick=${cancel}>분리 취소</button>
          </div>`}
          ${wiring && html`<div className="pb-approval" hidden=${!!startEditing}><${NewJudge} entry=${entry} takenIds=${judges.map(row => row.id)}
            onAdd=${submit} disabled=${!!reason}
            submitLabel=${requested ? '심판을 만들고 초안에서 분리' : '심판과 케이블을 초안에 추가'}
            onCancel=${cancel} /></div>`}
        `}
      </div>
    </section>
  `
}
