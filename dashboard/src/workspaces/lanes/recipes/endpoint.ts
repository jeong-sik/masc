import { useState, type ChangeEvent } from 'react'
import { html } from '../../../lib/html'
import type { KeeperNowIndex } from '../patchbay-keeper-card'
import type { Choice, Output, Target } from './ports'

type Change = ChangeEvent<HTMLSelectElement>
type Input = ChangeEvent<HTMLInputElement>
type FilterKey = Output['family'] | 'any' | 'available' | 'goal' | 'quiet'
interface Filter {
  readonly key: FilterKey
  readonly name: string
  readonly items: readonly Choice[]
}

export function origins(sources: readonly Output[]) {
  const kinds: Filter[] = [
    { key: 'workspace', name: '작업공간 전체', items: sources.filter(s => s.family === 'workspace') },
    { key: 'group', name: '그룹', items: sources.filter(s => s.family === 'group') },
    { key: 'keeper', name: 'Keeper', items: sources.filter(s => s.family === 'keeper') },
    { key: 'module', name: '다른 모듈', items: sources.filter(s => s.family === 'module') },
  ]
  return { prefix: 'source', kinds } as const
}

export interface Guidance {
  readonly scope: string
  readonly now?: KeeperNowIndex | null
}

export function audiences(recipients: readonly Target[], { scope, now }: Guidance) {
  const kinds: Filter[] = [
    { key: 'group', name: '그룹', items: recipients.filter(r => r.group) },
    { key: 'available', name: '대기 인원 있는 그룹',
      items: recipients.filter(r => r.group?.members.some(m => m.status === 'IDLE')) },
    { key: 'keeper', name: 'Keeper', items: recipients.filter(r => !r.group) },
    // Only a completed read with no activity card qualifies. Unknown is not idle.
    { key: 'quiet', name: '진행 중인 일 없는 Keeper', items: recipients.filter(r => !r.group && now?.get(r.name) === null) },
  ]
  if (scope) kinds.push({ key: 'goal', name: '이 목표의 그룹', items: recipients.filter(r => r.group?.goals.includes(scope)) })
  return { prefix: 'filter', kinds } as const
}

/** Filters only narrow the menu. They never assign a jack, clear a selection
 * or turn a selection that disappeared on a reread into the first match. */
export function Endpoint({ label, id, choices, value, onPick, empty, filters, disabled = false }: {
  readonly disabled?: boolean
  readonly label: string
  readonly empty?: string
  readonly id: string
  readonly choices: readonly Choice[]
  readonly value: string
  readonly onPick: (value: string) => void
  readonly filters?: { readonly prefix: 'source' | 'filter'; readonly kinds: readonly Filter[] }
}) {
  const [filter, narrow] = useState<FilterKey>('any')
  const [query, setQuery] = useState('')
  const current = filters?.kinds.find(option => option.key === filter)
  // Retain even an empty active filter when the last idle member starts a task.
  const options = filters?.kinds.filter(option => option === current
    || (option.items.length > 0 && option.items.length < choices.length)) ?? []
  const matches = current?.items ?? choices
  const picked = choices.find(option => option.value === value)
  const keep = picked !== undefined && !matches.includes(picked)
  const candidates = keep ? [picked, ...matches] : matches
  const term = query.trim().normalize().toLowerCase()
  const visible = !term ? candidates : candidates.filter(item => item.value === value
    || [item.label, item.value].some(text => text.normalize().toLowerCase().includes(term)))
  const lost = !!value && !picked
  const tab = ({ key, name, items }: Filter) => html`
    <button type="button" disabled=${disabled} key=${key} className="pb-btn" aria-pressed=${(current?.key ?? 'any') === key}
      data-testid=${`setup-${filters?.prefix}-${key}`} onClick=${() => { narrow(key); setQuery('') }}>
      ${name} ${items.length}
    </button>
  `
  return html`
    <div className="pb-recipe-field">
      ${!!options.length && html`
        <div className="pb-setup-filters" role="group" aria-label=${`${label} 후보 좁히기`}>
          <small>${label} 후보 좁히기</small>
          ${tab({ key: 'any', name: '모든 후보', items: choices })}
          ${options.map(tab)}
        </div>
        ${current?.key === 'quiet' && html`<p>턴과 작업이 없는 것으로 확인된 Keeper입니다. 실제 수신 여부는 전달 기록에서 확인하세요.</p>`}
        ${current?.key === 'available' && html`<p>전달 시점에도 확인하려면 ‘전달 설정’에서 ‘쉬는 멤버가 있을 때만’을 켜세요.</p>`}
        ${current?.key === 'workspace' && html`<p>아래에서 전체 출력을 고르면 작업공간의 같은 종류 사건을 모두 받습니다. 목표 범위는 별도로 적용됩니다.</p>`}
        ${keep && html`<p>현재 선택은 필터 밖에 있어도 유지합니다.</p>`}
        ${!matches.length && !!choices.length && html`<p role="status">일치하는 항목이 없습니다. 모든 후보에서 다시 고르세요.</p>`}
      `}
      <label>
        <span>${label}</span>
        <select value=${value} name=${id} data-testid=${id} disabled=${disabled || (!candidates.length && !empty)}
          aria-invalid=${lost} onChange=${(e: Change) => { onPick(e.currentTarget.value); setQuery('') }}>
          <option value="">${empty ?? (candidates.length ? '선택하세요' : '사용 가능한 항목 없음')}</option>
          ${lost && html`<option value=${value} disabled>목록에서 사라짐 · 다시 선택</option>`}
          ${visible.map(item => html`<option key=${item.value} value=${item.value}>${item.label}</option>`)}
        </select>
      </label>
      ${(candidates.length > 8 || query !== '') && html`
        <input type="search" disabled=${disabled} aria-label=${`${label} 목록 좁히기`} placeholder="이름이나 ID로 목록 좁히기"
          value=${query} onChange=${(e: Input) => setQuery(e.currentTarget.value)} />
        ${term && !visible.some(item => item.value !== value) && html`<small role="status">다른 일치 항목 없음</small>`}
      `}
    </div>
  `
}
