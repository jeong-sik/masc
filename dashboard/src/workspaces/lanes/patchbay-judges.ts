/**
 * The models that judge tool calls for a patch (`[[judges]]`): what each is told, and the model order it asks.
 *
 * A judge is no Keeper. It reads its own instructions, the record of the turn and the call, and takes no Keeper's
 * instructions, memory or model. It is written in the patch file alone, so it goes when the patch goes. A tool cable
 * names its judge by id, so the id is chosen once, when the judge is added.
 */

import { useId, useRef, useState, type SyntheticEvent } from 'react'
import { useStoreRead } from '../../core/relay-store-read'
import { html } from '../../lib/html'
import { preventRepeatedEnter } from '../../lib/keyboard'
import { modelsRead } from '../models/models-read'
import { modelsHeld } from '../runtime/model-names'
import { isBlank } from '../../lib/patchbay-address'
import { validatePatchSlug } from '../../lib/patchbay-slug'
import type { NewPatchJudge } from '../../patchbay/patchbay-drafts'
import { effectFilterLabel } from '../../patchbay/patchbay-effect-filter'
import './patchbay-approval-rules.css'
import './patchbay-judges.css'
import {
  nextUniqueSlug, parseInJack, parseOutJack, quoteTomlString, type PatchbayCable, type PatchbayJudge,
} from '../../patchbay/patchbay-model'
import { JUDGE_READS_MORE } from '../settings/judge-reading-name'
import { ApprovalEdge, ApprovalNode, patchJudgeTemplate } from './patchbay-approval-nodes'

export interface JudgesProps {
  readonly entry?: JudgeEntry
  readonly judges: readonly PatchbayJudge[]
  readonly wiring?: {
    readonly cables: readonly PatchbayCable[]
    readonly state: 'enabled' | 'off' | 'draft'
    readonly inspect: (cableId: string) => void
  }
  readonly editable: boolean
  readonly onChange: (judges: readonly PatchbayJudge[]) => void
}

function idProblem(id: string, taken: readonly string[]): string | null {
  if (!validatePatchSlug(id)) return 'ID는 영문 소문자와 숫자로 64자까지 씁니다. 하이픈은 글자 사이에 하나씩만 넣습니다.'
  return taken.includes(id) ? '이 패치에 같은 ID의 심판이 있습니다.' : null
}

/** A select collapses outside spaces. Keep two distinct order names distinguishable there. */
export function orderLabel(name: string) {
  return name === name.trim() ? name : quoteTomlString(name)
}

export function OrderField({ order, unset, className, testId = 'pb-judge-order', onChange }: {
  readonly order: string | null
  /** What naming no order means. Without it, the default order of the workspace. */
  readonly unset?: string
  readonly className?: string
  readonly testId?: string
  readonly onChange: (order: string | null) => void
}) {
  useStoreRead(modelsRead)
  const { settings, failure } = modelsHeld.value
  const names = settings?.orders.map(({ name }) => name) ?? []
  const unlisted = order !== null && !names.includes(order)
  return html`<label className=${className}><span>모델 순서</span>
    <select className="pb-dsl-select" data-testid=${testId} value=${order ?? ''}
      aria-invalid=${unlisted && settings !== null}
      onChange=${(event: SyntheticEvent<HTMLSelectElement>) => {
        const name = event.currentTarget.value
        onChange(name === '' ? null : name)
      }}>
      <option value="">${unset ?? `기본 순서${settings?.defaultOrder ? ` (${orderLabel(settings.defaultOrder)})` : ''}`}</option>
      ${names.map((name) => html`<option key=${name} value=${name}>${orderLabel(name)}</option>`)}
      ${unlisted && html`<option value=${order}>${orderLabel(order)}${settings !== null && ' (목록에 없음)'}</option>`}
    </select>
  </label>
  ${failure !== null && html`<span role="status">${failure}</span>`}`
}

export function Instructions({ value, placeholder, onChange }: {
  readonly value: string
  readonly placeholder: string
  readonly onChange: (instructions: string) => void
}) {
  return html`
    <label className="pb-judge-instructions">
      <span>지시문</span>
      <textarea rows="5" data-testid="pb-judge-instructions" value=${value} required
        placeholder=${placeholder} aria-invalid=${isBlank(value)}
        onInput=${(event: SyntheticEvent<HTMLTextAreaElement>) => onChange(event.currentTarget.value)}></textarea>
    </label>
    ${isBlank(value) && html`<p role="status">지시문이 있어야 패치를 저장할 수 있습니다.</p>`}
  `
}

function judgeInstructions(judge: PatchbayJudge, onChange: (judge: PatchbayJudge) => void) {
  return html`<${Instructions} value=${judge.instructions}
    placeholder="어떤 호출을 실행하고, 멈추고, 사람에게 넘길지 적으세요."
    onChange=${(instructions: string) => onChange({ ...judge, instructions })} />`
}

/** Both entry points edit the same unfinished judge. Keep it outside the
 *  patch so a save cannot implicitly accept a partial instruction. */
export function useJudgeEntry(key: string, initial?: NewPatchJudge) {
  const [state, setState] = useState(() => ({ key, value: initial }))
  if (state.key !== key) setState({ key, value: undefined })
  const value = state.key === key ? state.value : undefined
  const field = useRef<HTMLInputElement>(null)
  const opener = useRef<HTMLButtonElement>(null)
  const pending = value && (value.judge.id !== value.initialId || value.judge.order !== null
    || value.judge.instructions !== '') ? value : undefined
  const focus = () => {
    const target = field.current
    const details = target?.closest('details')
    if (details) details.open = true
    if (target && !target.closest('[hidden]')) target.focus()
    else opener.current?.focus()
  }
  return {
    value, pending, field, opener, focus,
    start: (taken: readonly string[], wiring: NewPatchJudge['wiring'] = null) => {
      if (pending) return focus()
      const id = nextUniqueSlug('judge', taken)
      setState({ key, value: { initialId: id, judge: { id, order: null, instructions: '' }, wiring } })
    },
    update: (judge: PatchbayJudge) => { if (value) setState({ key, value: { ...value, judge } }) },
    clear: () => setState({ key, value: undefined }),
  }
}

export type JudgeEntry = ReturnType<typeof useJudgeEntry>

export function NewJudge({ entry, takenIds, onAdd, onCancel, submitLabel = '패치에 추가', disabled }: {
  readonly entry: JudgeEntry
  readonly takenIds: readonly string[]
  readonly onAdd: (judge: PatchbayJudge) => void
  readonly onCancel: () => void
  readonly submitLabel?: string
  readonly disabled?: boolean
}) {
  const problemId = useId()
  if (!entry.value) return null
  const { judge } = entry.value
  const setJudge = entry.update
  const problem = idProblem(judge.id, takenIds)
  return html`
    <div className="pb-approval-row" data-testid="pb-judge-new">
      <div className="pb-judge-new">
        <span>ID</span>
        <input type="text" className="pb-judge-id mono" aria-label="심판 ID" data-testid="pb-judge-id" value=${judge.id} ref=${entry.field}
          aria-invalid=${problem !== null} aria-describedby=${problem === null ? undefined : problemId}
          onInput=${(event: SyntheticEvent<HTMLInputElement>) => setJudge({ ...judge, id: event.currentTarget.value })} />
        <${OrderField} order=${judge.order} onChange=${(order: string | null) => setJudge({ ...judge, order })} />
      </div>
      ${problem !== null && html`<p role="status" id=${problemId}>${problem}</p>`}
      ${judgeInstructions(judge, setJudge)}
      <div className="pb-approval-actions">
        <button type="button" data-testid="pb-judge-add" disabled=${disabled || problem !== null || isBlank(judge.instructions)}
          onClick=${() => onAdd(judge)}>${submitLabel}</button>
        <button type="button" onClick=${onCancel}>취소</button>
      </div>
    </div>
  `
}

export function Judges({ judges, wiring, editable, onChange, entry: shared }: JudgesProps) {
  const local = useJudgeEntry('standalone')
  const entry = shared ?? local
  const adding = entry.value?.wiring === null
  const details = useRef<HTMLDetailsElement>(null)
  const rows = useRef(new Map<string, HTMLDivElement>())
  // Shown because a tool cable needs a judge: open while there is none to choose.
  const [startsOpen] = useState(judges.length === 0 || adding)
  if (!editable && judges.length === 0) return null
  const reveal = (id: string, control: 'textarea' | 'select') => {
    const row = rows.current.get(id)
    if (!details.current || !row) return
    details.current.open = true
    const target = row.querySelector<HTMLElement>(control === 'textarea' ? 'textarea, .pb-judge-text' : 'select') ?? row
    target.focus()
    target.scrollIntoView({ block: 'nearest' })
  }
  // Only a tool cable referencing a judge in this very patch creates a path.
  // An unbound draft still uses the normal cable picker and its validation.
  const paths = wiring?.cables.flatMap(cable => {
    const from = parseOutJack(cable.fromJack)
    const to = parseInJack(cable.toJack)
    if (from?.port.kind !== 'tool_input' || from.owner.kind !== 'keeper'
      || to?.port.kind !== 'tool_run' || to.target.kind !== 'keeper' || to.target.name !== from.owner.name) return []
    const judge = judges.find(item => item.id === cable.judge)
    if (!judge) return []
    return [html`<div className="pb-node-path" key=${cable.id}>
      <${ApprovalNode} title=${effectFilterLabel(cable.whenFilter)} icon="lanes" value=${from.owner.name}
        action=${{ click: () => wiring.inspect(cable.id) }} />
      <${ApprovalEdge} />
      <${ApprovalNode} title="패치 Judge" icon="models" value=${judge.id}
        action=${{ click: () => reveal(judge.id, 'select') }} />
      <${ApprovalEdge} input=${true} />
      <${ApprovalNode} title="전용 지시문" icon="knowledge" value=${editable ? '지시문 편집' : '지시문 보기'}
        action=${{ click: () => reveal(judge.id, 'textarea') }} />
    </div>`]
  })
  return html`
    ${paths && paths.length > 0 && html`
      <section className="pb-local-judge-paths" aria-label="패치 전용 심판" data-testid="pb-local-judges">
        <div className="pb-path-title">
          <strong>도구 호출 케이블</strong>
          <span>패치 전용${wiring?.state === 'draft' ? ' · 편집본' : wiring?.state === 'off' ? ' · 패치 꺼짐' : ''}</span>
        </div>
        ${paths}
      </section>
    `}
    <div className="pb-approval" data-testid="pb-judges">
      <details ref=${details} open=${startsOpen}>
        <summary>도구 호출 심판 · ${judges.length}개</summary>
        <div className="pb-approval-body">
          <div className="pb-approval-actions">
            <p>서버는 각 심판의 지시문을 공용 템플릿의 <code>{{instructions}}</code> 자리에 넣습니다.</p>
            <a className="pb-btn" href=${patchJudgeTemplate.href}>${patchJudgeTemplate.key} 열기</a>
          </div>
          <p>심판은 Keeper와 별개인 모델입니다. 여기 적은 지시문, 그 턴의 기록, 도구 호출을 읽고 실행할지, 멈출지, 사람에게 넘길지 정합니다. 설정에서 「${JUDGE_READS_MORE}」를 켜면 도구 결과와 함께 스킬 읽기·도구 찾기·연결한 서비스 호출의 입력도 읽습니다. 패치를 지우면 함께 없어집니다.</p>
          <p>심판이 허용한 호출은 Gate 방식이 무엇이든 실행됩니다. 이미 승인한 호출과 늘 허용한 Keeper나 호출은 심판에게 가지 않습니다.</p>
          ${judges.map((judge) => {
            const change = (next: PatchbayJudge) => onChange(judges.map((other) => (other.id === judge.id ? next : other)))
            return html`
              <div className="pb-approval-row" key=${judge.id} tabIndex=${-1}
                ref=${(row: HTMLDivElement | null) => {
                  if (row) rows.current.set(judge.id, row)
                  else rows.current.delete(judge.id)
                }}>
                <div className="pb-approval-head">
                  <strong className="mono">${judge.id}</strong>
                  ${editable
                    ? html`<${OrderField} order=${judge.order} onChange=${(order: string | null) => change({ ...judge, order })} />
                        <button type="button" onKeyDown=${preventRepeatedEnter} onClick=${() => onChange(judges.filter((other) => other.id !== judge.id))}>심판 삭제</button>`
                    : html`<span>${judge.order === null ? '기본 모델 순서' : `모델 순서 ${orderLabel(judge.order)}`}</span>`}
                </div>
                ${editable
                  ? judgeInstructions(judge, change)
                  : html`<p className="pb-judge-text" tabIndex=${-1}>${judge.instructions}</p>`}
              </div>
            `
          })}
          ${editable && (adding
            ? html`<${NewJudge} entry=${entry} takenIds=${judges.map(({ id }) => id)} onCancel=${entry.clear}
                onAdd=${(judge: PatchbayJudge) => {
                  onChange([...judges, judge])
                  entry.clear()
                }} />`
            : html`<button type="button" data-testid="pb-judge-start"
                onClick=${() => entry.start(judges.map(j => j.id))}>${entry.pending ? '작성 중인 심판으로 이동' : '심판 추가'}</button>`)}
        </div>
      </details>
    </div>
  `
}
