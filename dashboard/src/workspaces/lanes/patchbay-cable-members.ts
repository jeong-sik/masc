/** Which members of a group a cable reaches. */

import { html } from '../../lib/html'
import { parseInJack, type PatchbayCable, type PatchbayGroup } from '../../patchbay/patchbay-model'
import './patchbay-connector-filter.css'

interface Props {
  readonly cable: PatchbayCable
  readonly groups: readonly PatchbayGroup[]
  readonly disabled: boolean
  readonly onChange: (fields: Pick<PatchbayCable, 'members'>) => void
}

export function CableMembers({ cable, groups, disabled, onChange }: Props) {
  const to = parseInJack(cable.toJack)
  if (to?.target.kind !== 'group') return null
  const { id } = to.target
  const group = groups.find((one) => one.id === id)
  const present = group?.members.map(({ name }) => name) ?? []
  const named = cable.members ?? null
  const chosen = named ?? []
  // A name the group does not have now stays in view, so it can be taken out.
  const absent = chosen.filter((name) => !present.includes(name))
  const listed = [...present, ...absent]
  const label = (name: string) => absent.includes(name) ? `${name} (지금 그룹에 없음)` : name
  if (disabled) {
    return html`
      <div className="pb-connector-filter" data-testid="pb-cable-members">
        받을 구성원 <strong>${named === null ? '모두' : named.map(label).join(', ')}</strong>
      </div>
    `
  }
  const reached = chosen.length - absent.length
  const required = to.port.kind === 'group_quorum' ? to.port.required : 1
  return html`
    <fieldset className="pb-connector-filter" data-testid="pb-cable-members">
      <legend>받을 구성원</legend>
      <div>
        <button type="button" className="pb-seg-item" aria-pressed=${named === null}
          onClick=${() => onChange({ members: null })}>모두</button>
        ${listed.map((name) => {
          const checked = chosen.includes(name)
          return html`
            <label key=${name}>
              <input type="checkbox" checked=${checked} disabled=${checked && chosen.length === 1}
                onChange=${() => onChange({
                  members: listed.filter((other) => other === name ? !checked : chosen.includes(other)),
                })} />
              ${label(name)}
            </label>
          `
        })}
      </div>
      ${named !== null && named.length < required ? html`
        <p role="status">${required}명이 함께 받는 연결입니다. ${required - named.length}명을 더 골라야 저장됩니다.</p>
      ` : named !== null && group && reached < required && html`
        <p role="status">고른 사람 중 지금 그룹에 있는 사람은 ${reached}명입니다. ${required}명이 되어야 신호를 전합니다.</p>
      `}
    </fieldset>
  `
}
