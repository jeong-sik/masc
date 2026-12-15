import { useId, useRef, useState, type KeyboardEvent, type SyntheticEvent } from 'react'
import { html } from '../../lib/html'
import { isDismissEscape } from '../../lib/keyboard'
import type { PatchbayGroup, PatchbayRefusedFile, PatchbayTemplateGroup } from './patchbay-model'

// The server moves one Keeper to one group. Only explicit changes may become
// writes. Existing members, including assignments from a partial save, stay put.
export function presetRoster(
  live: readonly PatchbayGroup[],
  refused: readonly PatchbayRefusedFile[],
  groups: readonly PatchbayTemplateGroup[],
  names: readonly string[],
  canJoin: (name: string) => boolean,
  choices: ReadonlyMap<string, string>,
) {
  const current = new Map<string, PatchbayGroup>()
  for (const group of live) {
    for (const member of group.members) current.set(member.name, group)
  }
  const moves = [...choices].filter(([name, id]) => current.get(name)?.id !== id)
  const invalid = moves.filter(([name, id]) =>
    !names.includes(name) || !canJoin(name) || !groups.some(group => group.id === id))
  const existing = new Map(live.map(group => [group.id, group]))
  const label = (group: { id: string; name: string }) => {
    const stored = existing.get(group.id)
    if (!stored) return group.name
    const name = stored.name.trim()
    return name && name !== stored.id ? `${name} (${stored.id})` : stored.id
  }
  // A failed read also omits a group from the live list. Neither Apply
  // action may replace its configuration, even when no Keepers move.
  const missing = groups.filter(group => !existing.has(group.id))
  const unread = missing.filter(group =>
    refused.some(file => file.reason === 'dir_error' || file.idOrFile === group.id))
  const creating = unread.length ? [] : missing
  // Applying uses a group the workspace has as it is, whatever the template says,
  // so its row shows the stored description.
  const reused = groups.filter(group => existing.has(group.id))
  const duty = (group: PatchbayTemplateGroup) => existing.get(group.id)?.description ?? group.description
  return { current, groups, names, canJoin, moves, invalid, creating, reused, unread, label, duty }
}

interface PresetRolesProps {
  roster: ReturnType<typeof presetRoster>
  saving: boolean
  disabledNote: (name: string) => string
  onChange: (choices: ReadonlyMap<string, string>) => void
}

export function PresetRoles({ roster, saving, disabledNote, onChange }: PresetRolesProps) {
  const [query, setQuery] = useState('')
  const search = useRef<HTMLInputElement>(null)
  const descriptionPrefix = useId()
  const term = query.trim().toLowerCase()
  const matches = term ? roster.names.filter(name => name.toLowerCase().includes(term)) : roster.names
  // If every group is new, the heading already says so.
  const mixed = roster.creating.length > 0 && roster.creating.length < roster.groups.length
  const changes = new Map(roster.moves)
  const select = (name: string, id: string) => {
    const next = new Map(changes)
    if (id) next.set(name, id)
    else next.delete(name)
    onChange(next)
  }
  const dismiss = (event: KeyboardEvent<HTMLDetailsElement>) => {
    if (!event.currentTarget.open || !isDismissEscape(event)) return
    event.preventDefault()
    event.stopPropagation()
    if (event.repeat) return
    if (query) {
      setQuery('')
      search.current?.focus()
    } else {
      event.currentTarget.open = false
      event.currentTarget.querySelector('summary')?.focus()
    }
  }

  return html`
    ${roster.unread.length > 0 && html`
      <div role="alert" className="pb-alert">
        ${roster.unread.map(group => group.id).join(', ')} 그룹 설정을 읽지 못했습니다. 설정을 확인한 뒤 목록을 새로고침해 주세요.
      </div>
    `}
    <ul className="pb-sheet-groups">
      ${roster.groups.map(group => html`
        <li key=${group.id}>
          <strong>${roster.label(group)}</strong>
          ${mixed && roster.creating.includes(group) && html`<span className="pb-tpl-note">신규</span>`}
          ${roster.reused.includes(group) && html`<span className="pb-tpl-note">기존 그룹 사용</span>`}
          <span className="pb-sheet-role-desc">${roster.duty(group)}</span>
        </li>
      `)}
    </ul>
    ${roster.names.length === 0 ? html`
      <p className="pb-sheet-sub" role="status">배정할 Keeper가 없습니다.</p>
    ` : html`
      <details className="pb-sheet-roster" inert=${saving} onKeyDown=${dismiss}>
        <summary>Keeper 배정${changes.size > 0 ? ` · ${changes.size}명 변경` : ' (선택)'}</summary>
        <div className="pb-roster-list">
          <input type="search" ref=${search} className="ap-input" aria-label="배정할 Keeper 검색" placeholder="Keeper 검색"
            value=${query} onInput=${(e: SyntheticEvent<HTMLInputElement>) => setQuery(e.currentTarget.value)} />
          ${term && html`<span role="status">${matches.length ? `검색 결과 ${matches.length}명` : '일치하는 Keeper가 없습니다.'}</span>`}
          ${matches.map(name => {
            const current = roster.current.get(name)
            const blocked = !roster.canJoin(name)
            return html`
              <label className="pb-roster-choice" key=${name}>
                <span>${name}</span>
                <select className="ap-input" aria-label=${`${name} 그룹`} data-testid=${`pb-preset-keeper-${name}`}
                  aria-describedby=${blocked ? `${descriptionPrefix}-${encodeURIComponent(name)}` : undefined}
                  disabled=${saving || blocked} value=${changes.get(name) ?? ''}
                  onChange=${(e: SyntheticEvent<HTMLSelectElement>) => select(name, e.currentTarget.value)}>
                  <option value="">${current ? `유지 · ${roster.label(current)}` : '배정 안 함'}</option>
                  ${roster.groups.filter(group => group.id !== current?.id).map(group => html`
                    <option key=${group.id} value=${group.id}>${roster.label(group)}</option>
                  `)}
                </select>
                ${blocked && html`<span id=${`${descriptionPrefix}-${encodeURIComponent(name)}`} className="pb-tpl-note">${disabledNote(name)}</span>`}
              </label>
            `
          })}
        </div>
      </details>
    `}
    ${roster.invalid.length > 0 && html`
      <div role="alert" className="pb-alert">
        배정할 수 없는 Keeper · ${roster.invalid.map(([name]) => name).join(', ')}
        <button type="button" className="pb-btn" disabled=${saving} onClick=${() => {
          const next = new Map(changes)
          for (const [name] of roster.invalid) next.delete(name)
          onChange(next)
        }}>해당 선택 지우기</button>
      </div>
    `}
  `
}
