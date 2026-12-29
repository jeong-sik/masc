/** The rack can start a tool cable before the patch has a judge. The chosen
 *  effect never widens to "any" while the two ends are being connected. */
import { useId, useLayoutEffect, useRef, useState, type ChangeEvent } from 'react'
import { html } from '../../lib/html'
import { inJack, outJack } from '../../lib/patchbay-address'
import { approvalRuleLabel } from '../../lib/patchbay-approval-labels'
import { effectFilterLabel, parseEffectFilter } from '../../patchbay/patchbay-effect-filter'
import type { PatchbayCable, PatchbayJudge, PatchbayPatch } from '../../patchbay/patchbay-model'
import { ApprovalEdge } from './patchbay-approval-nodes'
import { NewJudge } from './patchbay-judges'
import { keeperKey } from './patchbay-rack-helpers'

interface Props {
  readonly patch: PatchbayPatch
  readonly peers: readonly PatchbayPatch[]
  readonly keepers: readonly string[]
  readonly preferred?: string
  readonly effects: readonly string[]
  readonly paused: boolean
  readonly startEditing?: () => void
  readonly inspect: (id: string) => void
  readonly connect: (keeper: string, effect: string, judge: string | PatchbayJudge) => boolean
}

// Include out-of-view cables and a cable whose condition is closed. The
// server checks the full set of enabled patches again when saving.
function claims(keeper: string, effect: string) {
  const key = keeperKey(keeper)
  const from = outJack(key, 'tool_input')
  const to = inJack(key, 'tool_run')
  return (cable: PatchbayCable) => {
    if (cable.fromJack !== from || cable.toJack !== to) return false
    const filter = parseEffectFilter(cable.whenFilter)
    return filter.kind !== 'these' || filter.effects.includes(effect)
  }
}

export function ToolWiring({ patch, keepers, preferred, effects, peers, paused, startEditing, inspect, connect }: Props) {
  const [picked, pick] = useState(preferred ?? (keepers.length === 1 ? keepers[0]! : ''))
  const [task, choose] = useState('')
  const [assignment, assign] = useState('')
  const [adding, add] = useState(false)
  const [open, show] = useState(false)
  const id = useId()
  const trigger = useRef<HTMLButtonElement>(null)
  const body = useRef<HTMLDivElement>(null)
  const focusAfter = useRef<'new' | 'pick' | null>(null)
  useLayoutEffect(() => {
    if (!focusAfter.current) return
    const target = focusAfter.current === 'new' ? 'input' : '.pb-tool-destination :is(select, button):enabled'
    focusAfter.current = null
    const control = body.current?.querySelector<HTMLElement>(target) ?? trigger.current
    control?.focus()
  }, [adding, startEditing])
  const judges = patch.judges ?? []
  // A fresh listing cannot silently move a selection to a different Keeper.
  const keeper = keepers.includes(picked) ? picked : ''
  const effect = effects.includes(task) ? task : ''
  const judge = judges.some(row => row.id === assignment) ? assignment : ''
  const match = keeper && effect ? claims(keeper, effect) : null
  const local = match && patch.cables.find(match)
  const other = match && peers.find(p => p.cables.some(match))
  const blocked = paused || !match || !!local || !!other || !!startEditing
  const submit = (choice: string | PatchbayJudge) => {
    if (blocked || !choice || !connect(keeper, effect, choice)) return
    assign('')
    add(false)
  }
  return html`
    <section className="pb-tool-wiring" data-testid="pb-tool-wiring" aria-label="작업별 심판">
      <button type="button" className="pb-btn" ref=${trigger} aria-expanded=${open} aria-controls=${id}
        onClick=${() => show(!open)}>패치 전용 심판 연결</button>
      <span>도구 호출 → 도구 실행</span>
      <div className="pb-tool-body" ref=${body} id=${id} hidden=${!open}>
        ${(open || adding) && html`
          <p>같은 Keeper라도 게시와 코드 실행에 다른 심판을 연결할 수 있습니다. 연결하지 않은 작업은 기존 Gate 설정을 따릅니다.</p>
          <div className="pb-node-path">
            <label>Keeper
              <select className="pb-dsl-select" disabled=${adding} value=${keeper}
                onChange=${(e: ChangeEvent<HTMLSelectElement>) => { pick(e.currentTarget.value); assign('') }}>
                <option value="">Keeper 선택</option>
                ${keepers.map(name => html`<option key=${name} value=${name}>${name}</option>`)}
              </select>
            </label>
            <${ApprovalEdge} />
            <label>검토할 작업
              <select className="pb-dsl-select" disabled=${adding} value=${effect}
                onChange=${(e: ChangeEvent<HTMLSelectElement>) => { choose(e.currentTarget.value); assign('') }}>
                <option value="">작업 선택</option>
                ${effects.map(name => html`<option key=${name} value=${name}>${approvalRuleLabel(name)}</option>`)}
              </select>
            </label>
            <${ApprovalEdge} />
            <div className="pb-tool-destination">
              ${local ? html`
                <button type="button" className="pb-btn" disabled=${paused} onClick=${() => inspect(local.id)}>
                  ${local.judge || '심판 미지정'} · 케이블 열기
                </button>
              ` : other ? html`<strong>다른 패치에 연결됨</strong>`
                : startEditing ? html`<button type="button" className="pb-btn" disabled=${paused}
                    onClick=${() => { focusAfter.current = 'pick'; startEditing() }}>연결 편집 시작</button>`
                : adding ? html`<strong>새 심판</strong>` : html`
                  ${judges.length > 0 && html`
                    <label>패치 심판
                      <select className="pb-dsl-select" value=${judge}
                        onChange=${(e: ChangeEvent<HTMLSelectElement>) => assign(e.currentTarget.value)}>
                        <option value="">심판 선택</option>
                        ${judges.map(row => html`<option key=${row.id} value=${row.id}>${row.id}</option>`)}
                      </select>
                    </label>
                    <button type="button" className="pb-btn" disabled=${blocked || !judge} onClick=${() => submit(judge)}>초안에 연결</button>
                  `}
                  <button type="button" className="pb-btn" disabled=${blocked}
                    onClick=${() => { focusAfter.current = 'new'; add(true) }}>새 심판 만들기</button>
                `}
            </div>
          </div>
          <p role="status">${local ? `이 패치의 ‘${effectFilterLabel(local.whenFilter)}’ 케이블을 확인하세요.`
            : other ? `‘${other.name || other.id}’ 패치에 해당 케이블이 있습니다. 같은 Keeper의 작업 범위는 켜진 패치끼리 겹칠 수 없습니다.`
            : !match ? 'Keeper와 작업을 고르면 연결된 케이블을 먼저 확인합니다.'
            : '이 패치를 저장하고 켜면 적용됩니다. 다른 패치와 겹치는 작업은 저장할 때 다시 확인합니다.'}</p>
          ${adding && html`<div className="pb-approval" hidden=${!!startEditing}><${NewJudge} takenIds=${judges.map(row => row.id)}
            onAdd=${submit} disabled=${blocked} submitLabel="심판과 케이블을 초안에 추가"
            onCancel=${() => { focusAfter.current = 'pick'; add(false) }} /></div>`}
        `}
      </div>
    </section>
  `
}
