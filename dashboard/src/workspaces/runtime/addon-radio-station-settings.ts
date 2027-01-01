import { Check, RotateCw, Save } from 'lucide-react'
import { useLayoutEffect, useRef, useState, type ChangeEvent } from 'react'
import { html } from '../../lib/html'
import {
  draftOf, planOf, type SettingsDraft, type StationSetting, type StationSettings,
} from './radio-station-settings'
import type { RadioVoiceSession } from './radio-voices'

function message(error: unknown) {
  return error instanceof Error ? error.message : 'Radio Add-on의 응답을 확인하지 못했습니다.'
}

export function StationSettingsDesk({ session }: { session: RadioVoiceSession }) {
  const [data, setData] = useState<StationSettings | null>(null)
  const [draft, setDraft] = useState<SettingsDraft>({})
  const [busy, setBusy] = useState<'loading' | 'saving' | null>('loading')
  const [issue, setIssue] = useState('')
  const [notice, setNotice] = useState('')
  const lock = useRef(false)
  const plan = data ? planOf(data, draft) : null
  const changed = plan?.kind === 'valid' ? plan.changes.map(change => change.key) : []
  const invalid = plan?.kind === 'invalid' ? plan.keys : []
  const outOfRange = plan?.kind === 'invalid' ? plan.outOfRange : []
  const dirty = !!data && JSON.stringify(draft) !== JSON.stringify(draftOf(data))

  function edit(key: string, value: boolean | string) {
    setDraft({ ...draft, [key]: value })
    setIssue('')
    setNotice('')
  }
  async function request(save: boolean) {
    if (lock.current || !session.current()) return
    if (save && (!data || plan?.kind !== 'valid' || !plan.changes.length)) return
    lock.current = true
    setBusy(save ? 'saving' : 'loading')
    setIssue('')
    setNotice('')
    try {
      const fresh = save && data && plan?.kind === 'valid'
        ? await session.saveSettings(data.revision, plan.changes) : await session.settings()
      if (!session.current()) return
      setData(fresh)
      setDraft(draftOf(fresh))
      if (save) setNotice('저장했습니다. station.toml에 쓰고 방송국 설정을 다시 읽었습니다.')
    } catch (error) {
      if (session.current()) setIssue(message(error))
    } finally {
      lock.current = false
      if (session.current()) setBusy(null)
    }
  }
  useLayoutEffect(() => { void request(false) }, [session])

  function row(item: StationSetting) {
    const entry = draft[item.key]
    const marked = changed.includes(item.key) || undefined
    if (item.kind === 'boolean') {
      return html`
        <label key=${item.key} className="rset-switch" data-changed=${marked}>
          <input type="checkbox" checked=${entry === true}
            onChange=${(e: ChangeEvent<HTMLInputElement>) => edit(item.key, e.currentTarget.checked)} />
          <bdi className="mono">${item.key}</bdi>
        </label>
      `
    }
    return html`
      <label key=${item.key} className="rset-field" data-changed=${marked}>
        <bdi className="mono">${item.key}</bdi>
        <input type="text" spellCheck=${false} value=${typeof entry === 'string' ? entry : ''}
          inputMode=${item.kind === 'integer' ? 'numeric' : undefined}
          aria-invalid=${invalid.includes(item.key) || outOfRange.includes(item.key) || undefined}
          onChange=${(e: ChangeEvent<HTMLInputElement>) => edit(item.key, e.currentTarget.value)} />
      </label>
    `
  }

  const switches = data?.settings.filter(item => item.kind === 'boolean') ?? []
  const fields = data?.settings.filter(item => item.kind !== 'boolean') ?? []
  return html`
    <div className="rv-desk rset-desk">
      <div className="rv-head">
        <p className="rv-hint">station.toml의 [station] 표에서 한 줄짜리 값만 보입니다.
          프로그램은 「편성」에서, 목록과 채널은 파일에서 고치세요.</p>
        <button className="rv-reload" type="button" disabled=${!!busy} onClick=${() => void request(false)}>
          <${RotateCw} size=${14} />${busy === 'loading' ? '불러오는 중' : dirty ? '변경 취소 후 다시 불러오기' : '다시 불러오기'}
        </button>
      </div>
      ${issue && html`<p role="alert">${issue}</p>`}
      ${data && !data.settings.length && html`<p>station.toml의 [station] 표에 한 줄짜리 값이 없습니다.</p>`}
      ${data && data.settings.length > 0 && html`
        <fieldset className="rv-form" disabled=${!!busy}>
          ${switches.length > 0 && html`<div className="rset-switches" role="group" aria-label="켜고 끄는 설정">
            ${switches.map(row)}</div>`}
          ${fields.length > 0 && html`<div className="rset-fields" role="group" aria-label="숫자와 글자 설정">
            ${fields.map(row)}</div>`}
          ${invalid.length > 0 && html`<p role="alert">정수를 확인해 주세요. ${invalid.join(', ')}</p>`}
          ${outOfRange.length > 0 && html`<p role="alert">${outOfRange.join(', ')} 값이 정수 범위를 벗어났습니다.
            ${Number.MIN_SAFE_INTEGER}부터 ${Number.MAX_SAFE_INTEGER}까지 입력할 수 있습니다.</p>`}
          <div className="rv-actions">
            ${dirty && html`<button type="button" onClick=${() => { setDraft(draftOf(data)); setIssue('') }}>변경 취소</button>`}
            <button className="rv-save" type="button" disabled=${!changed.length || invalid.length > 0}
              onClick=${() => void request(true)}>
              <${Save} size=${15} />${busy === 'saving' ? '저장 중' : changed.length ? `설정 ${changed.length}개 저장` : '설정 저장'}
            </button>
          </div>
          ${notice && html`<p role="status" className="rv-ok"><${Check} size=${15} /> ${notice}</p>`}
        </fieldset>
      `}
    </div>
  `
}
