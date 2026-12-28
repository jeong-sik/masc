import { createContext, useContext, useState, type ChangeEvent, type ReactNode } from 'react'
import { authSession } from '../../../core/auth'
import { html } from '../../../lib/html'
import { useLatestRead } from '../../../lib/use-request'
import { isSignedInAccountMember } from '../../keepers/keeper-access'
import type { PersonalKeeper } from '../../keepers/personal-keepers-wire'

export type PersonalReader = Pick<PersonalKeeper, 'keeper_id' | 'engine_name'>

// Only Board addresses leave the screen. A personal name belongs to its owner.
export function addressedBody(chosen: readonly PersonalReader[], body: string) {
  if (!chosen.length) return body
  return chosen.map(k => `@${k.engine_name}`).join(' ') + '\n' + body
}

export function readerLabel(name: string, keeper: PersonalReader | undefined) {
  return keeper ? `${keeper.keeper_id} (@${name})` : `@${name}`
}

type Readers = ReadonlyMap<string, PersonalReader>
const Directory = createContext<{
  readonly choices: Readers | 'failed' | null
  readonly loading: boolean
  readonly refresh: () => Promise<void>
} | null>(null)

// The picker and the open post share one on-demand read. Unmount it with
// the Board session so a later account starts without the previous names.
export function BoardReaderDirectory({ children }: { readonly children: ReactNode }) {
  const session = authSession.value
  if (!isSignedInAccountMember(session)) return children
  return html`<${AccountReaders} key=${session.accountId}>${children}<//>`
}

function AccountReaders({ children }: { readonly children: ReactNode }) {
  const read = useLatestRead()
  const [choices, setChoices] = useState<Readers | 'failed' | null>(null)
  const refresh = () => read.run(async (signal, wanted) => {
    try {
      const { fetchPersonalKeepersApi } = await import('../../keepers/personal-keepers-wire')
      if (!wanted()) return
      const answer = await fetchPersonalKeepersApi(signal)
      if (!wanted()) return
      setChoices(answer.ok ? new Map(answer.value.map(({ keeper_id, engine_name }) =>
        [engine_name, { keeper_id, engine_name }] as const)) : 'failed')
    } catch {
      if (wanted()) setChoices('failed')
    }
  })
  return html`<${Directory.Provider} value=${{ choices, loading: read.loading, refresh }}>${children}<//>`
}

export function useReaderNames(): Readers | null {
  const directory = useContext(Directory)
  return directory && directory.choices !== 'failed' ? directory.choices : null
}

export function BoardReaderLookup({ targets }: { readonly targets: readonly string[] }) {
  const directory = useContext(Directory)
  if (!directory || targets.length === 0) return null
  const { choices, loading, refresh } = directory
  // A newer post can address a Keeper created after the last lookup.
  const known = choices === 'failed' ? null : choices
  if (known && targets.every(name => known.has(name))) return null
  return html`
    ${!loading && known && !targets.some(name => known.has(name)) && html`
      <span className="kn-body-sm">내 Keeper와 일치하는 주소가 없습니다.</span>
    `}
    ${!loading && choices === 'failed' && html`<span className="kn-body-sm">이름을 불러오지 못했습니다.</span>`}
    <button type="button" className="btn-ghost" disabled=${loading} onClick=${refresh}>
      ${loading ? '확인 중…' : choices === null ? '내 Keeper 이름 확인' : '내 Keeper 이름 다시 확인'}
    </button>
  `
}

export function BoardPersonalReaders({ chosen, disabled, onChange }: {
  readonly chosen: readonly PersonalReader[]
  readonly disabled: boolean
  readonly onChange: (next: readonly PersonalReader[]) => void
}) {
  const directory = useContext(Directory)
  if (!directory) return null
  const { choices, loading, refresh } = directory
  const loaded = choices === 'failed' ? null : choices
  const available = loaded ? Array.from(loaded.values()) : []
  const picked = (name: string) => chosen.some(k => k.engine_name === name)
  function add(event: ChangeEvent<HTMLSelectElement>) {
    const keeper = loaded?.get(event.currentTarget.value)
    if (!keeper || picked(keeper.engine_name)) return
    onChange([...chosen, keeper])
  }

  return html`
    <div className="kn-field">
      <div className="kn-actions">
        ${available.length > 0 && html`
          <select aria-label="내 Keeper 추가" className="kn-select" value=""
            disabled=${disabled || loading} onChange=${add}>
            <option value="">내 Keeper 추가</option>
            ${available.map(k => html`
              <option key=${k.engine_name} value=${k.engine_name} disabled=${picked(k.engine_name)}>
                ${k.keeper_id}
              </option>
            `)}
          </select>
        `}
        <button type="button" className="btn-ghost" disabled=${disabled || loading} onClick=${refresh}>
          ${loading ? '불러오는 중…' : choices === null ? '내 Keeper 고르기' : '내 Keeper 다시 읽기'}
        </button>
      </div>
      ${choices === 'failed' && html`
        <p role="alert" className="kn-notice kn-notice--err">내 Keeper 목록을 읽지 못했습니다. @로 직접 지목할 수 있습니다.</p>
      `}
      ${loaded?.size === 0 && html`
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
