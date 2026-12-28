import { useState, type ChangeEvent } from 'react'
import { authSession } from '../../../core/auth'
import { html } from '../../../lib/html'
import { useLatestRead } from '../../../lib/use-request'
import { isSignedInAccountMember } from '../../keepers/keeper-access'
import type { PersonalKeeper } from '../../keepers/personal-keepers-wire'

export type PersonalReader = Pick<PersonalKeeper, 'keeper_id' | 'engine_name'>

// The Board resolves engine names. A person's own names stay in the picker.
export function addressedBody(chosen: readonly PersonalReader[], body: string) {
  if (!chosen.length) return body
  return chosen.map(k => `@${k.engine_name}`).join(' ') + '\n' + body
}

export function readerLabel(chosen: readonly PersonalReader[], name: string) {
  const keeper = chosen.find(k => k.engine_name === name)
  return keeper ? `${keeper.keeper_id} (@${name})` : `@${name}`
}

export function BoardPersonalReaders({ chosen, disabled, onChange }: {
  readonly chosen: readonly PersonalReader[]
  readonly disabled: boolean
  readonly onChange: (next: readonly PersonalReader[]) => void
}) {
  const read = useLatestRead()
  const [choices, setChoices] = useState<readonly PersonalReader[] | 'failed' | null>(null)
  if (!isSignedInAccountMember(authSession.value)) return null

  const refresh = () => read.run(async (signal, wanted) => {
    try {
      const { fetchPersonalKeepersApi } = await import('../../keepers/personal-keepers-wire')
      if (!wanted()) return
      const answer = await fetchPersonalKeepersApi(signal)
      if (wanted()) setChoices(answer.ok ? answer.value : 'failed')
    } catch {
      if (wanted()) setChoices('failed')
    }
  })
  const available = choices === 'failed' || choices === null ? [] : choices
  const picked = (name: string) => chosen.some(k => k.engine_name === name)
  function add(event: ChangeEvent<HTMLSelectElement>) {
    const keeper = available.find(k => k.engine_name === event.currentTarget.value)
    if (!keeper || picked(keeper.engine_name)) return
    onChange([...chosen, { keeper_id: keeper.keeper_id, engine_name: keeper.engine_name }])
  }

  return html`
    <div className="kn-field">
      <div className="kn-actions">
        ${available.length > 0 && html`
          <select aria-label="내 Keeper 추가" className="kn-select" value=""
            disabled=${disabled || read.loading} onChange=${add}>
            <option value="">내 Keeper 추가</option>
            ${available.map(k => html`
              <option key=${k.engine_name} value=${k.engine_name} disabled=${picked(k.engine_name)}>
                ${k.keeper_id}
              </option>
            `)}
          </select>
        `}
        <button type="button" className="btn-ghost" disabled=${disabled || read.loading} onClick=${refresh}>
          ${read.loading ? '불러오는 중…' : choices === null ? '내 Keeper 고르기' : '내 Keeper 다시 읽기'}
        </button>
      </div>
      ${choices === 'failed' && html`
        <p role="alert" className="kn-notice kn-notice--err">내 Keeper 목록을 읽지 못했습니다. @로 직접 지목할 수 있습니다.</p>
      `}
      ${choices !== null && choices !== 'failed' && choices.length === 0 && html`
        <p className="kn-body-sm">내가 만든 Keeper가 없습니다.</p>
      `}
      ${chosen.length > 0 && html`
        <div className="kn-board-confirm-readers">
          ${chosen.map(k => html`
            <button key=${k.engine_name} type="button" className="btn-ghost" disabled=${disabled}
              onClick=${() => onChange(chosen.filter(c => c.engine_name !== k.engine_name))}>
              ${k.keeper_id} 빼기
            </button>
          `)}
        </div>
        <p className="kn-body-sm">선택한 Keeper의 게시판용 이름을 본문 첫 줄에 붙입니다. 개인 Keeper는 이 글로 깨어나지 않습니다.</p>
      `}
    </div>
  `
}
