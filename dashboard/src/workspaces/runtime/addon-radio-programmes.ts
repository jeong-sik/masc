import { Check, RotateCw, Save } from 'lucide-react'
import { useLayoutEffect, useRef, useState, type ChangeEvent } from 'react'
import { html } from '../../lib/html'
import {
  planOf, TEXTS, type Channel, type Programme, type ProgrammeDraft, type ProgrammePlan, type TextKey, type Timetable,
} from './radio-programmes'
import type { RadioVoiceSession } from './radio-voices'

const LABELS: Record<TextKey, string> = {
  title: '제목', concept: '소개', aim: '목표', topic: '주제', audience: '듣는 사람', sound: '음악 분위기',
  lens: '보는 관점', direction: '진행 방향', credit: '화면에 보일 진행자 이름',
}
type Place = { readonly channel: string; readonly start: number }

function message(error: unknown) {
  return error instanceof Error ? error.message : 'Radio Add-on의 응답을 확인하지 못했습니다.'
}

function keyOf(place: Place) {
  return JSON.stringify([place.channel, place.start])
}

function hours(programme: Programme) {
  return [programme.start_hour, programme.end_hour].map(hour => `${hour}`.padStart(2, '0')).join('–')
}

function issueOf(plan: ProgrammePlan) {
  switch (plan.kind) {
    case 'valid': return ''
    case 'untitled': return '제목을 적어 주세요.'
    case 'too_long': return `${LABELS[plan.key]}: ${plan.limit}자까지 적을 수 있습니다. 지금 ${plan.length}자입니다.`
  }
}

export function ProgrammeDesk({ session }: { session: RadioVoiceSession }) {
  const [data, setData] = useState<Timetable | null>(null)
  const [picked, setPicked] = useState<Place | null>(null)
  const [drafts, setDrafts] = useState<Readonly<Record<string, ProgrammeDraft>>>({})
  const [busy, setBusy] = useState<'loading' | 'saving' | null>('loading')
  const [issue, setIssue] = useState('')
  const [notice, setNotice] = useState('')
  const lock = useRef(false)

  const channel = data?.channels.find(item => item.id === picked?.channel)
  const saved = channel?.programmes.find(item => item.start_hour === picked?.start)
  const draft = picked ? drafts[keyOf(picked)] ?? {} : {}
  const plan = data && saved ? planOf(saved, draft, data.limits) : null
  const dirty = !!plan && (plan.kind !== 'valid' || plan.changes.length > 0)
  const credit = (who: string) => data?.people.find(item => item.name === who)?.credit ?? who

  function keep(place: Place, next: ProgrammeDraft | null) {
    setDrafts(({ [keyOf(place)]: _, ...others }) => next ? { ...others, [keyOf(place)]: next } : others)
  }
  function edit(change: ProgrammeDraft) {
    if (!picked) return
    keep(picked, { ...draft, ...change })
    setIssue('')
    setNotice('')
  }
  async function request(save: boolean) {
    if (lock.current || !session.current()) return
    const change = save && data && picked && plan?.kind === 'valid' && plan.changes.length
      ? { revision: data.revision, place: picked, values: plan.changes } : null
    if (save && !change) return
    lock.current = true
    setBusy(save ? 'saving' : 'loading')
    setIssue('')
    setNotice('')
    try {
      const fresh = change
        ? await session.saveProgramme(change.revision, change.place.channel, change.place.start, change.values)
        : await session.programmes()
      if (!session.current()) return
      setData(fresh)
      if (change) {
        keep(change.place, null)
        setNotice('저장했습니다. station.toml에 쓰고 편성표를 다시 읽었습니다.')
      }
    } catch (error) {
      if (session.current()) setIssue(message(error))
    } finally {
      lock.current = false
      if (session.current()) setBusy(null)
    }
  }
  useLayoutEffect(() => { void request(false) }, [session])

  function text(key: TextKey, programme: Programme) {
    const value = draft[key] ?? programme[key]
    const wrong = plan?.kind === 'too_long' ? plan.key === key : plan?.kind === 'untitled' && key === 'title'
    return html`
      <label key=${key} className="rset-field" data-changed=${value !== programme[key] || undefined}>
        ${LABELS[key]}
        <textarea rows=${key === 'title' || key === 'credit' || key === 'sound' ? 1 : 2} value=${value}
          aria-invalid=${wrong || undefined}
          onChange=${(e: ChangeEvent<HTMLTextAreaElement>) =>
            edit({ [key]: e.currentTarget.value.replace(/\s*\n\s*/g, ' ') })}></textarea>
      </label>
    `
  }

  function people(timetable: Timetable, on: Channel, programme: Programme) {
    if (programme.format === 'reading') {
      return html`<p className="rv-hint">책을 읽는 프로그램이라 진행자와 패널이 없습니다.</p>`
    }
    const host = draft.host ?? programme.host
    const panel = draft.panelists ?? programme.panelists
    return html`
      <label className="rset-field" data-changed=${host !== programme.host || undefined}>
        진행자
        <select value=${host} onChange=${(e: ChangeEvent<HTMLSelectElement>) => edit({ host: e.currentTarget.value })}>
          <option value="">${on.default_host ? `채널 기본 진행자 (${credit(on.default_host)})` : '정하지 않음'}</option>
          ${timetable.people.filter(item => item.host).map(item =>
            html`<option key=${item.name} value=${item.name}>${item.credit}</option>`)}
        </select>
      </label>
      <div className="rset-switches" role="group" aria-label="패널">
        ${timetable.people.filter(item => item.panel).map(item => html`
          <label key=${item.name} className="rset-switch"
            data-changed=${panel.includes(item.name) !== programme.panelists.includes(item.name) || undefined}>
            <input type="checkbox" checked=${panel.includes(item.name)}
              onChange=${(e: ChangeEvent<HTMLInputElement>) => edit({
                panelists: e.currentTarget.checked ? [...panel, item.name] : panel.filter(who => who !== item.name),
              })} />
            ${item.credit}
          </label>
        `)}
      </div>
      <p className="rv-hint">여기에 없는 사람은 station.toml의 [participants]에 먼저 넣어 주세요.</p>
    `
  }

  return html`
    <div className="rv-desk rset-desk">
      <div className="rv-head">
        <p className="rv-hint">편성표는 station.toml 한 곳에 있습니다. 프로그램을 골라 고치면 그 파일에 씁니다.
          시간을 바꾸거나 프로그램을 더하는 일은 파일에서 해 주세요.</p>
        <button className="rv-reload" type="button" disabled=${!!busy} onClick=${() => void request(false)}>
          <${RotateCw} size=${14} />${busy === 'loading' ? '불러오는 중' : '다시 불러오기'}
        </button>
      </div>
      ${issue && html`<p role="alert">${issue}</p>`}
      ${notice && html`<p role="status" className="rv-ok"><${Check} size=${15} /> ${notice}</p>`}
      ${data?.channels.map(item => html`
        <section key=${item.id} className="rprog-channel" aria-label=${item.name}>
          <h4>${item.name}</h4>
          ${!item.programmes.length && html`<p className="rv-hint">정해 둔 프로그램이 없습니다.</p>`}
          <ol>
            ${item.programmes.map(programme => {
              const place = { channel: item.id, start: programme.start_hour }
              const edits = drafts[keyOf(place)]
              const edited = edits && planOf(programme, edits, data.limits)
              const host = programme.host || item.default_host
              return html`
                <li key=${programme.start_hour}>
                  <button type="button" aria-pressed=${programme === saved} disabled=${busy === 'saving'}
                    onClick=${() => { setPicked(place); setIssue(''); setNotice('') }}>
                    <span className="rprog-hours">${hours(programme)}</span>
                    <strong>${programme.title}</strong>
                    <span>${[host, ...programme.panelists].filter(Boolean).map(credit).join(' · ')}</span>
                    ${edited && (edited.kind !== 'valid' || edited.changes.length > 0)
                      && html`<span className="rprog-edited">저장 전</span>`}
                  </button>
                </li>
              `
            })}
          </ol>
        </section>
      `)}
      ${data && picked && channel && saved && html`
        <fieldset className="rv-form" disabled=${!!busy} aria-label=${`${saved.title} 고치기`}>
          <div className="rset-fields">
            ${TEXTS.filter(key => key !== 'credit').map(key => text(key, saved))}
          </div>
          <div className="rprog-people">
            ${people(data, channel, saved)}
            ${saved.format === 'hosted' && text('credit', saved)}
          </div>
          ${plan && plan.kind !== 'valid' && html`<p role="alert">${issueOf(plan)}</p>`}
          <p className="rv-hint">저장하면 이 프로그램에 준비해 둔 기획을 새로 짭니다.
            제목이나 소개처럼 방송에 보이는 글을 바꾸면 검수 중인 원고도 새로 씁니다.</p>
          <div className="rv-actions">
            ${dirty && html`<button type="button" onClick=${() => { keep(picked, null); setIssue('') }}>변경 취소</button>`}
            <button className="rv-save" type="button" disabled=${!dirty || plan?.kind !== 'valid'}
              onClick=${() => void request(true)}>
              <${Save} size=${15} />${busy === 'saving' ? '저장 중' : '프로그램 저장'}
            </button>
          </div>
        </fieldset>
      `}
    </div>
  `
}
