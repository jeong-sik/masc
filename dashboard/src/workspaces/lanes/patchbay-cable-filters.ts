/** The event on the selected output determines what a filter can inspect.
 * Patchbay_producer.envelope supplies the references. Patchbay_signal.filter_matches_envelope
 * reads verdicts and tool names from the fact itself, not from the references. */
import type { SyntheticEvent } from 'react'
import { html } from '../../lib/html'
import {
  encodeFilterExpr, humanFilterLabel, humanToolName, parseFilterExpr,
  type ParsedFilterKind, type ParsedOutJack, type PatchbayCable, type PatchbayToolPort,
} from '../../patchbay/patchbay-model'
import type { GateBuilderContext } from './patchbay-rack-helpers'

type Kind = Exclude<ParsedFilterKind, 'custom'>
const names: Record<Kind, string> = {
  any: '모든 신호', verdict_approved: '승인 판정만', verdict_rejected: '반려 판정만',
  has_ref_task: '작업 첨부됨', has_ref_goal: '목표 첨부됨', has_ref_verification: '검증 첨부됨',
  has_ref_addon_output: 'Add-on 출력', tool: '특정 도구', goal: '특정 목표',
}
const goals = ['has_ref_goal', 'goal'] as const
const tasks = ['has_ref_task', ...goals] as const
const submissions = ['has_ref_verification', ...tasks] as const
const verdicts = ['verdict_approved', 'verdict_rejected', ...submissions] as const
const addon = ['has_ref_addon_output'] as const

/** A switch or gate passes its input on. A module's "all" output takes the
 * union of its events. Never infer an event from the spelling of a jack ID. */
export function outputFields(source: ParsedOutJack | null): {
  readonly filters: readonly Kind[]
  /** An envelope for this output may name a Keeper as its actor. */
  readonly canNameActor: boolean
} {
  if (!source) return { filters: [], canNameActor: false }
  const { port, owner } = source
  switch (port.kind) {
    case 'addon_output':
    case 'addon_action_completed': return { filters: addon, canNameActor: false }
    case 'goal_event': return { filters: goals, canNameActor: true }
    case 'task_created':
    case 'task_claimed':
    case 'task_started':
    case 'task_done':
    case 'task_cancelled':
    case 'check_passed':
    case 'check_failed':
    case 'check_stopped':
    case 'check_invalid': return { filters: tasks, canNameActor: true }
    case 'task_submitted': return { filters: submissions, canNameActor: true }
    case 'verdict_approved': return { filters: ['verdict_approved', ...submissions], canNameActor: true }
    case 'verdict_rejected':
    case 'verdict_stopped': return { filters: ['verdict_rejected', ...submissions], canNameActor: true }
    case 'approval_requested':
    case 'approval_approved':
    case 'approval_rejected': return { filters: ['tool', ...tasks], canNameActor: true }
    case 'tool_called':
    case 'tool_succeeded':
    case 'tool_failed': return { filters: ['tool'], canNameActor: true }
    case 'utility_fire':
    case 'switch_branch': return { filters: ['tool', ...verdicts, ...addon], canNameActor: true }
    case 'all':
      switch (owner.kind) {
        case 'domain':
          switch (owner.source) {
            case 'tasks': return { filters: submissions, canNameActor: true }
            case 'verifier': return { filters: verdicts, canNameActor: true }
            case 'goals': return { filters: goals, canNameActor: true }
            case 'board': return { filters: [], canNameActor: true }
          }
        case 'addon': return { filters: addon, canNameActor: false }
        case 'goal': return { filters: goals, canNameActor: true }
        case 'tool': return { filters: ['tool'], canNameActor: true }
        case 'group':
        case 'keeper': return { filters: ['tool', ...verdicts], canNameActor: true }
        case 'utility': return { filters: ['tool', ...verdicts, ...addon], canNameActor: true }
        case 'schedule':
        case 'fusion':
        case 'walk': return { filters: [], canNameActor: false }
      }
    case 'board_event':
    case 'turn_closed': return { filters: [], canNameActor: true }
    case 'group_all_idle':
    case 'schedule_tick':
    case 'fusion_settled':
    case 'fusion_degraded':
    case 'walk_answered':
    case 'walk_blocked':
    case 'walk_failed':
    case 'connector_message':
    case 'connector_answer':
    case 'owner_mention':
    case 'tool_input': return { filters: [], canNameActor: false }
  }
}

interface FilterProps {
  readonly source: ParsedOutJack | null
  readonly fields: ReturnType<typeof outputFields>
  readonly whenFilter: string
  readonly locked: boolean
  readonly tools: readonly PatchbayToolPort[]
  readonly gateChoices: GateBuilderContext
  readonly onChange: (fields: Pick<PatchbayCable, 'whenFilter'>) => void
}

export function FilterField({ source, fields, whenFilter, locked, tools, gateChoices, onChange }: FilterProps) {
  const { goalFilterIds, goalTitleById } = gateChoices
  const { kind, value, raw: current } = parseFilterExpr(whenFilter)
  // Each option names one complete filter. Choosing a kind can never pick the
  // first goal or tool, or replace a missing choice with "any".
  const available = fields.filters
  const options: { filter: string; label: string; kind: Kind }[] = []
  const add = (kind: Kind, label: string, value = '') => {
    const filter = encodeFilterExpr({ kind, value, raw: '' })
    if (filter !== null) options.push({ filter, label, kind })
  }
  add('any', names.any)
  for (const kind of available) {
    switch (kind) {
      case 'goal': {
        const targets = source?.owner.kind === 'goal' ? [source.owner.id] : goalFilterIds
        for (const id of targets) add(kind, '목표 · ' + (goalTitleById.get(id) || id), id)
        break
      }
      case 'tool': {
        const targets = source?.owner.kind === 'tool' ? [source.owner.name] : tools.map(tool => tool.toolName)
        for (const id of targets) add(kind, '도구 · ' + humanToolName(id), id)
        break
      }
      default: add(kind, names[kind])
    }
  }
  const existing = !options.some(o => o.filter === current)
  const incompatible = source !== null && kind !== 'custom' && kind !== 'any' && (
    !available.includes(kind)
    || (kind === 'goal' && source.owner.kind === 'goal' && value !== source.owner.id)
    || (kind === 'tool' && source.owner.kind === 'tool' && value !== source.owner.name)
  )
  const show = (item: typeof options[number]) =>
    html`<option key=${item.filter} value=${item.filter}>${item.label}</option>`
  const targets = (kind: 'goal' | 'tool') => {
    if (!available.includes(kind)) return null
    const choices = options.filter(item => item.kind === kind)
    return html`<optgroup label=${names[kind]}>
      ${choices.length === 0 ? html`<option disabled>선택할 항목 없음</option>` : choices.map(show)}
    </optgroup>`
  }
  return html`<label className="pb-field pb-field--explained">
    <span>필터 조건</span>
    <select className="pb-dsl-select" data-testid="pb-cable-when-kind" aria-label="필터 조건"
      disabled=${locked || source === null || (!existing && available.length === 0)}
      value=${current}
      onChange=${(e: SyntheticEvent<HTMLSelectElement>) => {
        const selection = e.currentTarget.value
        if (options.some(o => o.filter === selection)) onChange({ whenFilter: selection })
      }}>
      ${existing && html`<option disabled value=${current}>현재 설정 · ${humanFilterLabel(current)}</option>`}
      ${options.filter(o => o.kind !== 'goal' && o.kind !== 'tool').map(show)}
      ${targets('goal')}
      ${targets('tool')}
    </select>
    ${incompatible
      ? html`<span role="note" className="pb-cable-hint">이 출력의 신호는 현재 필터를 통과할 수 없습니다. 필터 조건을 바꿔 주세요.</span>`
      : existing
        ? html`<span role="note" className="pb-cable-hint">현재 조건은 선택 목록에 없습니다. 직접 바꾸기 전까지 유지됩니다.</span>`
        : source?.owner.kind === 'addon' && html`<span role="note" className="pb-cable-hint">이 신호에는 Add-on 출력만 첨부됩니다. 목표의 현재 단계는 통과 조건에서 지정하세요.</span>`}
  </label>`
}
