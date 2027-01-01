import { useId, type SyntheticEvent } from 'react'
import { html } from '../../lib/html'
import {
  encodeFilterExpr, groupFileUnread, humanFilterLabel, humanToolName, parseFilterExpr, referenceLabels, signalFieldForFilter,
  type SignalFields,
  type ParsedFilterKind, type ParsedOutJack, type PatchbayCable, type PatchbayToolPort,
} from '../../patchbay/patchbay-model'
import type { GateBuilderContext } from './patchbay-rack-helpers'

type Kind = Exclude<ParsedFilterKind, 'custom'>
const names: Record<Kind, string> = {
  any: '모든 신호', verdict_approved: '승인 판정만', verdict_rejected: '반려 판정만',
  ...referenceLabels, tool: '특정 도구', goal: '특정 목표',
  group_goals: '그룹 목표 따라가기',
}

interface FilterProps {
  readonly source: ParsedOutJack | null
  readonly fields: SignalFields | null
  readonly whenFilter: string
  readonly locked: boolean
  readonly tools: readonly PatchbayToolPort[]
  readonly gateChoices: GateBuilderContext
  readonly onChange: (fields: Pick<PatchbayCable, 'whenFilter'>) => void
}

export function FilterField({ source, fields, whenFilter, locked, tools, gateChoices, onChange }: FilterProps) {
  const hintId = useId()
  const { goalFilterIds, goalTitleById } = gateChoices
  const { kind, value, raw: current } = parseFilterExpr(whenFilter)
  // Each option names one complete filter. Choosing a kind can never pick the
  // first goal or tool, or replace a missing choice with "any".
  const available = fields?.filters ?? []
  const options: { filter: string; label: string; kind: Kind }[] = []
  const add = (kind: Kind, label: string, value = '') => {
    const filter = encodeFilterExpr({ kind, value, raw: '' })
    if (filter !== null) options.push({ filter, label, kind })
  }
  add('any', names.any)
  for (const kind of available) {
    switch (kind) {
      case 'goal': {
        const targets = fields?.goals ?? goalFilterIds
        for (const id of targets) add(kind, '목표 · ' + (goalTitleById.get(id) || id), id)
        for (const group of gateChoices.groups) {
          const label = group.name && group.name !== group.id ? `${group.name} (${group.id})` : group.id
          add('group_goals', `${label} · 목표 ${group.goals.length}개`, group.id)
        }
        break
      }
      case 'tool': {
        const targets = fields?.tools ?? tools.map(tool => tool.toolName)
        for (const id of targets) add(kind, '도구 · ' + humanToolName(id), id)
        break
      }
      default: add(kind, names[kind])
    }
  }
  const existing = !options.some(o => o.filter === current)
  const incompatible = fields !== null && kind !== 'custom' && kind !== 'any' && (
    !available.includes(signalFieldForFilter(kind))
    || (kind === 'goal' && fields.goals && !fields.goals.includes(value))
    || (kind === 'tool' && fields.tools && !fields.tools.includes(value))
  )
  const guidance = () => {
    if (fields === null) {
      return source?.owner.kind === 'utility'
        ? '분기로 들어오는 신호를 확인할 수 없습니다. 입력 연결과 조건을 확인하세요.'
        : '이 출력이 보내는 정보를 확인할 수 없습니다. 저장된 조건은 유지됩니다.'
    }
    if (incompatible) return '이 출력의 신호는 현재 필터를 통과할 수 없습니다. 필터 조건을 바꿔 주세요.'
    if (kind === 'group_goals') {
      const group = gateChoices.groups.find(g => g.id === value)
      if (gateChoices.refusedGroups === undefined) return '그룹 목록을 불러와야 현재 목표를 확인할 수 있습니다.'
      if (groupFileUnread(gateChoices.refusedGroups, value)) {
        return '그룹 설정을 읽지 못했습니다. 목표를 확인해야 하는 사건은 보류됩니다. 복구할 때까지 같은 원장이나 대기열의 다음 사건도 늦어질 수 있습니다.'
      }
      if (!group) return '그룹을 찾지 못했습니다. 이 필터는 유지되며 신호가 전달되지 않습니다.'
      if (!group.goals.length) return '이 그룹에 목표를 추가할 때까지 신호가 전달되지 않습니다.'
      if (source?.owner.kind === 'goal') {
        return '이 출력은 한 목표로 고정됩니다. 그룹의 다른 목표도 받으려면 목표 전체 출력에 연결하세요.'
      }
      return '신호에 연결된 목표 중 하나가 이 그룹의 목록에 있으면 전달합니다. 그룹에서 목표를 바꾸면 다음 신호부터 반영됩니다.'
    }
    if (existing) return '현재 조건은 선택 목록에 없습니다. 직접 바꾸기 전까지 유지됩니다.'
    if (kind === 'verdict_approved' || kind === 'verdict_rejected'
        || source?.port.kind === 'verdict_approved' || source?.port.kind === 'verdict_rejected'
        || source?.port.kind === 'verdict_stopped'
        || (source?.owner.kind === 'domain' && source.owner.source === 'verifier')) {
      return '판정은 운영자나 검증 실행이 내립니다. 작업 제출자는 작성자 제외 대상이 아닙니다.'
    }
    if (available.length === 0) return '이 신호는 내용으로 거를 수 없습니다. 전달 시점의 조건은 아래에서 정하세요.'
    if (available.includes('goal') && (kind === 'goal' || kind === 'has_ref_goal')) {
      return '신호에 연결된 목표를 확인합니다. 목표의 현재 단계는 통과 조건에서 정하세요.'
    }
    if (available.includes('has_ref_addon_output') && available.length === 1) {
      return 'Add-on 출력에 목표는 실리지 않습니다. 목표의 현재 단계는 통과 조건에서 정하세요.'
    }
    return null
  }
  const hint = guidance()
  const show = (item: typeof options[number]) =>
    html`<option key=${item.filter} value=${item.filter}>${item.label}</option>`
  const targets = (kind: 'goal' | 'tool' | 'group_goals') => {
    if (!available.includes(signalFieldForFilter(kind))) return null
    const choices = options.filter(item => item.kind === kind)
    return html`<optgroup label=${names[kind]}>
      ${choices.length === 0 ? html`<option disabled>선택할 항목 없음</option>` : choices.map(show)}
    </optgroup>`
  }
  return html`<label className="pb-field pb-field--explained">
    <span>필터 조건</span>
    <select className="pb-dsl-select" data-testid="pb-cable-when-kind" aria-label="필터 조건"
      aria-describedby=${hint ? hintId : undefined}
      disabled=${locked || source === null || (!existing && available.length === 0)}
      value=${current}
      onChange=${(e: SyntheticEvent<HTMLSelectElement>) => {
        const selection = e.currentTarget.value
        if (options.some(o => o.filter === selection)) onChange({ whenFilter: selection })
      }}>
      ${existing && html`<option disabled value=${current}>현재 설정 · ${humanFilterLabel(current)}</option>`}
      ${options.filter(o => o.kind !== 'goal' && o.kind !== 'group_goals' && o.kind !== 'tool').map(show)}
      ${targets('goal')}
      ${targets('group_goals')}
      ${targets('tool')}
    </select>
    ${hint && html`<span id=${hintId} role="note" className="pb-cable-hint">${hint}</span>`}
  </label>`
}
