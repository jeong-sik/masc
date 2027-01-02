import { UserPlus } from 'lucide-react'
import { useEffect, useState, type ChangeEvent } from 'react'
import { fetchConfiguredKeeperGroups } from '../../api/dashboard-shell-groups'
import { html } from '../../lib/html'
import { ROLES, type NewPerson, type Role, type Timetable } from './radio-programmes'

const LABELS: Record<Role, string> = { host: '진행자', panel: '패널', newsroom: '보도팀' }

type Keepers =
  | { readonly kind: 'reading' }
  | { readonly kind: 'failed'; readonly why: string }
  | { readonly kind: 'read'; readonly names: readonly string[] }

/** Puts any Keeper of the workspace on the lists of the station. */
export function AddRadioPerson({ people, busy, onAdd }: {
  people: Timetable['people']; busy: boolean; onAdd: (person: NewPerson) => void
}) {
  const [keepers, setKeepers] = useState<Keepers>({ kind: 'reading' })
  const [turn, setTurn] = useState(0)
  const [name, setName] = useState('')
  const [roles, setRoles] = useState<readonly Role[]>([])
  const [credit, setCredit] = useState('')

  useEffect(() => {
    const reading = new AbortController()
    void fetchConfiguredKeeperGroups(reading.signal).then(answer => {
      if (reading.signal.aborted) return
      setKeepers(answer.ok
        ? { kind: 'read', names: [...answer.value.configuredKeeperNames].sort((a, b) => a.localeCompare(b, 'ko')) }
        : { kind: 'failed', why: answer.error.message })
    })
    return () => reading.abort()
  }, [turn])

  const known = people.find(person => person.name === name)
  const now = (who: string) => {
    const person = people.find(item => item.name === who)
    return person ? ROLES.filter(role => person[role]).map(role => LABELS[role]).join(' · ') : ''
  }
  const shown = credit.trim()

  return html`
    <fieldset className="rv-form rprog-person" disabled=${busy} aria-label="사람 추가">
      ${keepers.kind === 'failed' && html`
        <p role="alert">Keeper 목록을 읽지 못했습니다. ${keepers.why}</p>
        <div className="rv-actions"><button type="button" onClick=${() => {
          setKeepers({ kind: 'reading' })
          setTurn(turn + 1)
        }}>목록 다시 불러오기</button></div>
      `}
      ${keepers.kind !== 'failed' && html`
        <div className="rprog-person-fields">
          <label className="rset-field">
            Keeper
            <select value=${name} disabled=${keepers.kind === 'reading'}
              onChange=${(e: ChangeEvent<HTMLSelectElement>) => setName(e.currentTarget.value)}>
              <option value="">${keepers.kind === 'reading' ? '목록을 읽는 중' : '고르기'}</option>
              ${keepers.kind === 'read' && keepers.names.map(who => html`
                <option key=${who} value=${who}>${now(who) ? `${who} (지금 ${now(who)})` : who}</option>`)}
            </select>
          </label>
          <label className="rset-field">
            방송에 보일 이름
            <input type="text" value=${credit} placeholder=${known?.credit ?? name}
              onChange=${(e: ChangeEvent<HTMLInputElement>) => setCredit(e.currentTarget.value)} />
          </label>
        </div>
        <div className="rset-switches" role="group" aria-label="맡을 일">
          ${ROLES.map(role => html`
            <label key=${role} className="rset-switch">
              <input type="checkbox" checked=${roles.includes(role)}
                onChange=${(e: ChangeEvent<HTMLInputElement>) => setRoles(e.currentTarget.checked
                  ? [...roles, role] : roles.filter(item => item !== role))} />
              ${LABELS[role]}
            </label>
          `)}
        </div>
        <div className="rv-actions">
          <button type="button" className="rv-save" disabled=${!name || !roles.length}
            onClick=${() => onAdd({ name, roles, ...(shown ? { credit: shown } : {}) })}>
            <${UserPlus} size=${14} />명단에 넣기</button>
        </div>
      `}
    </fieldset>
  `
}
