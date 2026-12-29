import { useId, useRef, useState, type KeyboardEvent, type SyntheticEvent } from 'react'
import { html } from '../../lib/html'
import { isDismissEscape, preventRepeatedEnter } from '../../lib/keyboard'
import {
  qualificationNote,
  qualificationRank,
  type MemberQualification,
} from './patchbay-group-qualification'
import type { PatchbayGroup, PatchbayRefusedFile, PatchbayTemplateGroup } from '../../patchbay/patchbay-model'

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
  // so its row shows the stored description and asks for the stored services.
  const reused = groups.filter(group => existing.has(group.id))
  const duty = (group: PatchbayTemplateGroup) => existing.get(group.id)?.description ?? group.description
  const requires = (group: PatchbayTemplateGroup) =>
    existing.get(group.id)?.requiredIdentities ?? group.requiredIdentities
  return { current, groups, names, canJoin, moves, invalid, creating, reused, unread, label, duty, requires }
}

export type PresetRoster = ReturnType<typeof presetRoster>

interface PresetRolesProps {
  roster: PresetRoster
  saving: boolean
  disabledNote: (name: string) => string
  qualificationOf: (requires: readonly string[], name: string) => MemberQualification
  onChange: (choices: ReadonlyMap<string, string>) => void
}

/** One Keeper as the open step lists it. */
interface Seat {
  readonly name: string
  /** In the group already and not moving away: it stays, so its box cannot be cleared. */
  readonly member: boolean
  readonly seated: boolean
  readonly blocked: boolean
  readonly qualification: MemberQualification
  /** The group the Keeper is in now, when it is another one. */
  readonly now: string | null
  /** The other group of this template the operator chose for the Keeper. */
  readonly chosenOther: string | null
}

/**
 * The groups of a template, one step each. A step lists the Keepers to seat in its group: the ones holding the
 * services the group asks for come first, then the ones in no group yet. Nothing is picked for the operator.
 * The order reads only what a choice does not change, so a row stays where it is when it is checked.
 */
export function PresetRoles({ roster, saving, disabledNote, qualificationOf, onChange }: PresetRolesProps) {
  const [stepId, setStepId] = useState<string | null>(null)
  const [query, setQuery] = useState('')
  const search = useRef<HTMLInputElement>(null)
  const descriptionPrefix = useId()
  const changes = new Map(roster.moves)
  const destination = (name: string) => changes.get(name) ?? roster.current.get(name)?.id
  const stepIndex = Math.max(0, roster.groups.findIndex(group => group.id === stepId))
  const step = roster.groups[stepIndex]
  // If every group is new, the heading already says so.
  const mixed = roster.creating.length > 0 && roster.creating.length < roster.groups.length
  const term = query.trim().toLowerCase()

  const seatsOf = (group: PatchbayTemplateGroup): readonly Seat[] => {
    const requires = roster.requires(group)
    return roster.names
      .filter(name => !term || name.toLowerCase().includes(term))
      .map((name, order) => {
        const now = roster.current.get(name)
        const chosen = changes.get(name)
        const other = chosen === undefined || chosen === group.id
          ? undefined
          : roster.groups.find(g => g.id === chosen)
        const seat: Seat = {
          name,
          member: now?.id === group.id && chosen === undefined,
          seated: destination(name) === group.id,
          blocked: !roster.canJoin(name),
          qualification: qualificationOf(requires, name),
          now: now === undefined || now.id === group.id ? null : roster.label(now),
          chosenOther: other === undefined ? null : roster.label(other),
        }
        return { seat, order }
      })
      .sort((a, b) =>
        Number(roster.current.get(b.seat.name)?.id === group.id) - Number(roster.current.get(a.seat.name)?.id === group.id)
        || Number(a.seat.blocked) - Number(b.seat.blocked)
        || qualificationRank(a.seat.qualification) - qualificationRank(b.seat.qualification)
        || Number(roster.current.has(a.seat.name)) - Number(roster.current.has(b.seat.name))
        || a.order - b.order)
      .map(({ seat }) => seat)
  }

  const toggle = (group: PatchbayTemplateGroup, name: string, seated: boolean) => {
    const next = new Map(changes)
    if (seated && roster.current.get(name)?.id !== group.id) next.set(name, group.id)
    else next.delete(name)
    onChange(next)
  }

  // At the first or last step the button stays focusable and does nothing: a disabled button would drop the
  // focus out of the dialog.
  const stepButton = (testId: string, text: string, target: PatchbayTemplateGroup | undefined) => html`
    <button type="button" className="pb-btn" data-testid=${testId} aria-disabled=${target === undefined}
      onKeyDown=${preventRepeatedEnter}
      onClick=${() => { if (target !== undefined) setStepId(target.id) }}>${text}</button>
  `

  // A filtered seat still belongs to the search. Escape clears it before it can discard the moves.
  const clearQuery = (event: KeyboardEvent<HTMLElement>) => {
    if (!query || !isDismissEscape(event)) return
    event.preventDefault()
    event.stopPropagation()
    if (event.repeat) return
    setQuery('')
    search.current?.focus()
  }

  const seatRow = (group: PatchbayTemplateGroup, seat: Seat) => {
    const notes = [
      seat.member ? '지금 구성원' : null,
      qualificationNote(seat.qualification),
      seat.chosenOther !== null ? `${seat.chosenOther}에 고름`
        : seat.now === null ? null
        : seat.seated ? `${seat.now}에서 옮김` : `지금 · ${seat.now}`,
      seat.blocked ? disabledNote(seat.name) : null,
    ].filter((note): note is string => note !== null)
    const noteId = `${descriptionPrefix}-${group.id}-${encodeURIComponent(seat.name)}`
    return html`
      <label className="pb-roster-choice" key=${seat.name} data-qualification=${seat.qualification.kind}>
        <input type="checkbox" data-testid=${`pb-preset-seat-${group.id}-${seat.name}`}
          checked=${seat.seated} disabled=${saving || seat.member || seat.blocked}
          aria-describedby=${notes.length ? noteId : undefined}
          onChange=${(e: SyntheticEvent<HTMLInputElement>) => toggle(group, seat.name, e.currentTarget.checked)} />
        <span>${seat.name}</span>
        ${notes.length > 0 && html`<span id=${noteId} className="pb-tpl-note">${notes.join(' · ')}</span>`}
      </label>
    `
  }

  return html`
    ${roster.unread.length > 0 && html`
      <div role="alert" className="pb-alert">
        ${roster.unread.map(group => group.id).join(', ')} 그룹 설정을 읽지 못했습니다. 설정을 확인한 뒤 목록을 새로고침해 주세요.
      </div>
    `}
    <ol className="pb-sheet-groups" aria-label="그룹별 Keeper 배정 단계">
      ${roster.groups.map((group, index) => {
        const seated = roster.names.filter(name => destination(name) === group.id).length
        return html`
          <li key=${group.id}>
            <button type="button" className="pb-sheet-step" data-testid=${`pb-preset-step-${group.id}`}
              aria-current=${index === stepIndex ? 'step' : undefined} disabled=${saving}
              onClick=${() => setStepId(group.id)}>
              <span className="pb-sheet-step-no">${index + 1}</span>
              <strong>${roster.label(group)}</strong>
              ${mixed && roster.creating.includes(group) && html`<span className="pb-tpl-note">신규</span>`}
              ${roster.reused.includes(group) && html`<span className="pb-tpl-note">기존 그룹 사용</span>`}
              <span className="pb-sheet-role-desc">${roster.duty(group)}</span>
              <span className="pb-sheet-step-count">${seated ? `${seated}명` : '비어 있음'}</span>
            </button>
          </li>
        `
      })}
    </ol>
    ${roster.names.length === 0 ? html`
      <p className="pb-sheet-sub" role="status">배정할 Keeper가 없습니다.</p>
    ` : step !== undefined && html`
      <section className="pb-sheet-seats" inert=${saving} onKeyDown=${clearQuery} aria-label=${`${roster.label(step)}에 앉힐 Keeper`}>
        <div className="pb-sheet-seats-head">
          <strong>${stepIndex + 1}/${roster.groups.length} · ${roster.label(step)}에 앉힐 Keeper</strong>
          ${changes.size > 0 && html`<span className="pb-tpl-note">${changes.size}명 변경</span>`}
        </div>
        <input type="search" enterKeyHint="search" ref=${search} className="ap-input" aria-label="배정할 Keeper 검색" placeholder="Keeper 검색"
          value=${query}
          onInput=${(e: SyntheticEvent<HTMLInputElement>) => setQuery(e.currentTarget.value)} />
        ${(() => {
          const seats = seatsOf(step)
          return html`
            ${term && html`
              <span role="status">${seats.length ? `검색 결과 ${seats.length}명` : '일치하는 Keeper가 없습니다.'}</span>
              ${seats.length === 0 && html`
                <button
                  type="button"
                  className="pb-btn pb-btn--sm pb-btn--quiet"
                  onClick=${() => {
                    setQuery('')
                    search.current?.focus()
                  }}
                >검색어 지우기</button>
              `}
            `}
            <div className="pb-roster-list">${seats.map(seat => seatRow(step, seat))}</div>
          `
        })()}
        ${roster.groups.length > 1 && html`
          <div className="pb-sheet-seats-nav">
            ${stepButton('pb-preset-step-prev', '이전 그룹', roster.groups[stepIndex - 1])}
            ${stepButton('pb-preset-step-next', '다음 그룹', roster.groups[stepIndex + 1])}
          </div>
        `}
      </section>
    `}
    ${roster.invalid.length > 0 && html`
      <div className="pb-alert">
        <span role="alert">배정할 수 없는 Keeper · ${roster.invalid.map(([name]) => name).join(', ')}</span>
        <button type="button" className="pb-btn" disabled=${saving} onClick=${() => {
          const next = new Map(changes)
          for (const [name] of roster.invalid) next.delete(name)
          onChange(next)
        }}>해당 선택 지우기</button>
      </div>
    `}
  `
}
