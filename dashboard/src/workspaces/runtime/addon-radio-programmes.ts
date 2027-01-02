import { Check, Plus, RotateCw, Save, Trash2, Undo2, UserPlus } from 'lucide-react'
import { useLayoutEffect, useRef, useState, type ChangeEvent } from 'react'
import { html } from '../../lib/html'
import { AddRadioPerson } from './addon-radio-people'
import {
  gapsOf, liveDrafts, newProgramme, planOf, rowsOf, TEXTS,
  type Channel, type Draft, type NewPerson, type Problem, type Row, type TextKey, type Timetable, type Values,
} from './radio-programmes'
import type { RadioVoiceSession } from './radio-voices'

const LABELS: Record<TextKey, string> = {
  title: '제목', concept: '소개', aim: '목표', topic: '주제', audience: '듣는 사람', sound: '음악 분위기',
  lens: '보는 관점', direction: '진행 방향', credit: '화면에 보일 진행자 이름',
}
const ONE_LINE: readonly TextKey[] = ['title', 'sound', 'credit']
const STARTS = Array.from({ length: 24 }, (_, hour) => hour)
const ENDS = STARTS.map(hour => hour + 1)

function message(error: unknown) {
  return error instanceof Error ? error.message : 'Radio Add-on의 응답을 확인하지 못했습니다.'
}

function two(hour: number) {
  return `${hour}`.padStart(2, '0')
}

function problemText(problem: Problem) {
  switch (problem.kind) {
    case 'untitled': return '제목을 적어 주세요.'
    case 'backwards': return '끝나는 시각이 시작보다 늦어야 합니다.'
    case 'overlap': return `「${problem.title || '새 프로그램'}」과 시간이 겹칩니다.`
    case 'too_long':
      return `${LABELS[problem.key]}: ${problem.limit}자까지 적을 수 있습니다. 지금 ${problem.length}자입니다.`
  }
}

function draftLabel(draft: Draft) {
  switch (draft.kind) {
    case 'add': return '새로 넣음'
    case 'change': return '저장 전'
    case 'remove': return '뺄 예정'
  }
}

export function ProgrammeDesk({ session }: { session: RadioVoiceSession }) {
  const [data, setData] = useState<Timetable | null>(null)
  const [typed, setTyped] = useState<readonly Draft[]>([])
  const [opened, setOpened] = useState('')
  const [busy, setBusy] = useState<'loading' | 'saving' | null>('loading')
  const [issue, setIssue] = useState('')
  const [notice, setNotice] = useState('')
  const [adding, setAdding] = useState(false)
  const lock = useRef(false)
  const added = useRef(0)

  const drafts = data ? liveDrafts(data, typed) : []
  const plan = data ? planOf(data, typed) : null
  const credit = (who: string) => data?.people.find(item => item.name === who)?.credit ?? who

  function put(before: Draft | null, after: Draft | null) {
    setTyped(drafts.filter(draft => draft !== before).concat(after ?? []))
    setIssue('')
    setNotice('')
  }
  function edit(channel: Channel, row: Row, values: Partial<Values>) {
    if (row.draft?.kind === 'add') return put(row.draft, { ...row.draft, values: { ...row.draft.values, ...values } })
    if (!row.saved) return
    const earlier = row.draft?.kind === 'change' ? row.draft.values : {}
    put(row.draft, { kind: 'change', channel: channel.id, saved: row.saved, values: { ...earlier, ...values } })
  }
  function add(channel: Channel, start: number, end: number) {
    const id = `new-${added.current++}`
    put(null, { kind: 'add', channel: channel.id, id, values: newProgramme(start, end) })
    setOpened(JSON.stringify([channel.id, id]))
  }
  async function exchange(kind: 'loading' | 'saving', ask: () => Promise<Timetable>, show: (fresh: Timetable) => void) {
    if (lock.current || !session.current()) return
    lock.current = true
    setBusy(kind)
    setIssue('')
    setNotice('')
    try {
      const fresh = await ask()
      if (!session.current()) return
      setData(fresh)
      show(fresh)
    } catch (error) {
      if (session.current()) setIssue(message(error))
    } finally {
      lock.current = false
      if (session.current()) setBusy(null)
    }
  }
  async function load() {
    await exchange('loading', session.programmes, fresh => {
      const kept = liveDrafts(fresh, drafts)
      setTyped(kept)
      if (kept.length < drafts.length) {
        setOpened('')
        setNotice(`편성표를 다시 읽었습니다. 원래 프로그램이 바뀌었거나 이미 반영된 초안 ${drafts.length - kept.length}건을 제외했습니다.`)
      }
    })
  }
  async function save() {
    if (!data || !plan?.edits.length || plan.problems.length) return
    await exchange('saving', () => session.saveProgrammes(data.revision, plan.edits), () => {
      setTyped([])
      setOpened('')
      setNotice('저장했습니다. station.toml에 쓰고 편성표를 다시 읽었습니다.')
    })
  }
  async function addPerson(person: NewPerson) {
    if (!data) return
    const known = data.people.find(item => item.name === person.name)
    await exchange('saving', () => session.addPerson(data.revision, person), fresh => {
      setAdding(false)
      setNotice(`${person.name}: ${fresh.revision === data.revision ? '이미 명단에 있습니다.'
        : person.roles.every(role => known?.[role]) ? '저장했습니다.'
          : '명단에 넣었습니다. 방송국이 부를 수 있는 것은 다음 masc 설치 뒤부터입니다.'}`)
    })
  }
  useLayoutEffect(() => { void load() }, [session])

  function hourField(channel: Channel, row: Row, key: 'start_hour' | 'end_hour') {
    const hour = row.now[key]
    return html`
      <label className="rset-field" data-changed=${hour !== row.saved?.[key] || undefined}>
        ${key === 'start_hour' ? '시작' : '끝'}
        <select value=${hour} onChange=${(e: ChangeEvent<HTMLSelectElement>) =>
          edit(channel, row, { [key]: Number(e.currentTarget.value) })}>
          ${(key === 'start_hour' ? STARTS : ENDS).map(at => html`<option key=${at} value=${at}>${two(at)}:00</option>`)}
        </select>
      </label>
    `
  }

  function textField(channel: Channel, row: Row, key: TextKey, problem: Problem | undefined) {
    const value = row.now[key]
    const wrong = problem?.kind === 'too_long' ? problem.key === key : problem?.kind === 'untitled' && key === 'title'
    return html`
      <label key=${key} className="rset-field" data-changed=${value !== (row.saved?.[key] ?? '') || undefined}>
        ${LABELS[key]}
        <textarea rows=${ONE_LINE.includes(key) ? 1 : 2} value=${value} aria-invalid=${wrong || undefined}
          onChange=${(e: ChangeEvent<HTMLTextAreaElement>) =>
            edit(channel, row, { [key]: e.currentTarget.value.replace(/\s*\n\s*/g, ' ') })}></textarea>
      </label>
    `
  }

  function people(timetable: Timetable, channel: Channel, row: Row) {
    if (row.now.format === 'reading') {
      return html`<p className="rv-hint">책을 읽는 프로그램이라 진행자와 패널이 없습니다.</p>`
    }
    const { host, panelists } = row.now
    return html`
      <label className="rset-field" data-changed=${host !== (row.saved?.host ?? '') || undefined}>
        진행자
        <select value=${host} onChange=${(e: ChangeEvent<HTMLSelectElement>) =>
          edit(channel, row, { host: e.currentTarget.value })}>
          <option value="">${channel.default_host ? `채널 기본 진행자 (${credit(channel.default_host)})` : '정하지 않음'}</option>
          ${timetable.people.filter(item => item.host).map(item =>
            html`<option key=${item.name} value=${item.name}>${item.credit}</option>`)}
        </select>
      </label>
      <div className="rprog-people" role="group" aria-labelledby="rprog-panel">
        <span id="rprog-panel">패널</span>
        <div className="rset-switches">
          ${timetable.people.filter(item => item.panel).map(item => html`
            <label key=${item.name} className="rset-switch" data-changed=${
              panelists.includes(item.name) !== !!row.saved?.panelists.includes(item.name) || undefined}>
              <input type="checkbox" checked=${panelists.includes(item.name)}
                onChange=${(e: ChangeEvent<HTMLInputElement>) => edit(channel, row, {
                  panelists: e.currentTarget.checked ? [...panelists, item.name] : panelists.filter(who => who !== item.name),
                })} />
              ${item.credit}
            </label>
          `)}
        </div>
      </div>
      <p className="rv-hint">이 프로그램에만 등록된 사람은 편성에서 빼고 저장하면 목록에서도 사라집니다.
        계속 고를 사람이나 새로 추가할 사람은 위의 「사람 추가」로 명단에 넣어 주세요.</p>
    `
  }

  function editor(timetable: Timetable, channel: Channel, row: Row) {
    const problem = plan?.problems.find(item => item.channel === channel.id && item.row === row.key)?.problem
    return html`
      <fieldset className="rv-form" disabled=${!!busy} aria-label=${`${row.now.title || '새 프로그램'} 고치기`}>
        <div className="rprog-hour-fields">
          ${hourField(channel, row, 'start_hour')}${hourField(channel, row, 'end_hour')}
        </div>
        <div className="rset-fields">
          ${TEXTS.filter(key => key !== 'credit').map(key => textField(channel, row, key, problem))}
        </div>
        <div className="rprog-people">
          ${people(timetable, channel, row)}
          ${row.now.format === 'hosted' && textField(channel, row, 'credit', problem)}
        </div>
        <div className="rv-actions">
          ${row.draft?.kind === 'change' && html`<button type="button" onClick=${() => put(row.draft, null)}>
            <${Undo2} size=${14} />이 프로그램 되돌리기</button>`}
          <button type="button" onClick=${() => {
            setOpened('')
            put(row.draft, row.saved ? { kind: 'remove', channel: channel.id, saved: row.saved } : null)
          }}><${Trash2} size=${14} />편성에서 빼기</button>
        </div>
      </fieldset>
    `
  }

  function programme(timetable: Timetable, channel: Channel, row: Row) {
    const key = JSON.stringify([channel.id, row.key])
    const gone = row.draft?.kind === 'remove'
    const open = opened === key && !gone
    const host = row.now.format === 'reading' ? '' : row.now.host || channel.default_host
    return html`
      <li key=${key} data-gone=${gone || undefined}>
        <button type="button" className="rprog-row" aria-expanded=${open} disabled=${busy === 'saving' || gone}
          onClick=${() => setOpened(open ? '' : key)}>
          <span className="rprog-hours">${two(row.now.start_hour)}–${two(row.now.end_hour)}</span>
          <strong>${row.now.title || '새 프로그램'}</strong>
          <span>${[host, ...row.now.panelists].filter(Boolean).map(credit).join(' · ')}</span>
          ${row.draft && html`<span className="rprog-edited">${draftLabel(row.draft)}</span>`}
        </button>
        ${gone && html`<button type="button" disabled=${!!busy} onClick=${() => put(row.draft, null)}>
          <${Undo2} size=${14} />되돌리기</button>`}
        ${open && editor(timetable, channel, row)}
      </li>
    `
  }

  function gap(channel: Channel, start: number, end: number) {
    const fallback = channel.default_host ? `기본 진행자 ${credit(channel.default_host)}` : '기본 편성'
    return html`
      <li key=${`gap-${start}`}>
        <button type="button" className="rprog-row rprog-gap" disabled=${!!busy} onClick=${() => add(channel, start, end)}>
          <span className="rprog-hours">${two(start)}–${two(end)}</span>
          <span>${start === 0 && end === 24 ? `종일 · ${fallback}` : '비어 있음'}</span>
          <span className="rprog-edited"><${Plus} size=${13} /> 프로그램 넣기</span>
        </button>
      </li>
    `
  }

  const wrong = data && plan?.problems[0]
  const wrongRow = wrong && data.channels.filter(item => item.id === wrong.channel)
    .flatMap(item => rowsOf(item, drafts)).find(row => row.key === wrong.row)
  return html`
    <div className="rv-desk rset-desk rprog-desk">
      <div className="rv-head">
        <p className="rv-hint">편성표는 station.toml 한 곳에 있습니다. 여기서 시간과 내용을 고치고, 프로그램을 넣거나 뺀 뒤 한 번에 저장합니다.</p>
        <button type="button" aria-expanded=${adding} disabled=${!!busy || !data} onClick=${() => setAdding(!adding)}>
          <${UserPlus} size=${14} />사람 추가</button>
        <button className="rv-reload" type="button" disabled=${!!busy} onClick=${() => void load()}>
          <${RotateCw} size=${14} />${busy === 'loading' ? '불러오는 중' : '다시 불러오기'}
        </button>
      </div>
      ${adding && data && html`<${AddRadioPerson} people=${data.people} busy=${!!busy}
        onAdd=${(person: NewPerson) => void addPerson(person)} />`}
      ${data?.channels.map(channel => {
        const rows = rowsOf(channel, drafts)
        const items = [
          ...rows.map(row => ({ at: row.now.start_hour, shown: programme(data, channel, row) })),
          ...gapsOf(rows).map(({ start, end }) => ({ at: start, shown: gap(channel, start, end) })),
        ].sort((a, b) => a.at - b.at)
        return html`
          <section key=${channel.id} className="rprog-channel" aria-label=${channel.name}>
            <h4>${channel.name}${!channel.enabled && html` <span className="rv-hint">꺼진 채널</span>`}</h4>
            <ol>${items.map(item => item.shown)}</ol>
          </section>
        `
      })}
      <div className="rprog-save">
        ${issue && html`<p role="alert">${issue}</p>`}
        ${notice && html`<p role="status" className="rv-ok"><${Check} size=${15} /> ${notice}</p>`}
        ${wrong && html`<p role="alert">${wrongRow?.now.title || '새 프로그램'}: ${problemText(wrong.problem)}</p>`}
        ${!!plan?.edits.length && html`
          <p className="rv-hint">저장하면 바꾼 프로그램에 준비해 둔 기획과 곡 목록은 쓰지 않고 새로 짭니다.</p>
          <div className="rv-actions">
            <button type="button" disabled=${!!busy} onClick=${() => { setTyped([]); setOpened(''); setIssue('') }}>모두 취소</button>
            <button className="rv-save" type="button" disabled=${!!busy || plan.problems.length > 0}
              onClick=${() => void save()}>
              <${Save} size=${15} />${busy === 'saving' ? '저장 중' : `바꾼 프로그램 ${plan.edits.length}개 저장`}
            </button>
          </div>
        `}
      </div>
    </div>
  `
}
