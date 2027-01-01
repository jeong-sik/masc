import { Activity, AudioLines, CalendarClock, Check, ChevronDown, RotateCw, Save, Settings2, X } from 'lucide-react'
import { useLayoutEffect, useRef, useState, type ChangeEvent } from 'react'
import { authSession, canManageWorkspaceContent, sessionEpoch } from '../../core/auth'
import { html } from '../../lib/html'
import { ProgrammeDesk } from './addon-radio-programmes'
import { StationSettingsDesk } from './addon-radio-station-settings'
import { VoiceHealthDesk } from './radio-voice-health'
import { RadioVoicePlan } from './radio-voice-plan'
import {
  bindRadioVoices, canUse, radioVoiceCandidate, RadioVoiceRetryable, type RadioVoiceModel, type RadioVoiceProfile,
  type RadioVoiceRoute, type RadioVoices, type RadioVoiceSession, type VoiceSection,
} from './radio-voices'
import type { LaneAddonInstanceRow } from './types'
import './addon-radio-voices.css'

interface Props { instance: LaneAddonInstanceRow; epoch: number; unavailable?: boolean }
interface Audition { route: RadioVoiceRoute; label: string; text: string; back: boolean; paid: boolean }
type Clip = { sample: Audition; id?: string; audio?: Blob; error?: string }

function message(error: unknown) {
  return error instanceof Error ? error.message : 'Radio Add-on의 응답을 확인하지 못했습니다.'
}

function speakerRole(role: string) {
  switch (role) {
    case 'host': return '진행자'
    case 'panel': return '패널'
    case 'standby': return '대체 진행자'
    case 'newsroom': return '뉴스룸'
    default: return role
  }
}

function profileOf(draft: RadioVoiceProfile): RadioVoiceProfile {
  return {
    dialect: draft.dialect?.trim() || undefined, direction: draft.direction?.trim() || undefined,
    models: draft.models?.length ? draft.models : undefined,
    backchannel_models: draft.backchannel_models?.length ? draft.backchannel_models : undefined,
  }
}

function Player({ audio }: { audio: Blob }) {
  const ref = useRef<HTMLAudioElement>(null)
  useLayoutEffect(() => {
    const element = ref.current
    if (!element) return
    const url = URL.createObjectURL(audio)
    element.src = url
    return () => {
      element.pause()
      element.removeAttribute('src')
      URL.revokeObjectURL(url)
    }
  }, [audio])
  return html`<audio controls preload="metadata" aria-label="미리듣기 재생" ref=${ref} />`
}

type Room = 'voices' | 'programmes' | 'settings' | 'health'

function Desk({ session, shown, suspended }: { session: RadioVoiceSession; shown: boolean; suspended: boolean }) {
  const [catalog, setCatalog] = useState<RadioVoices | null>(null)
  const [selected, select] = useState('')
  const [section, setSection] = useState<VoiceSection>('models')
  const [draft, setDraft] = useState<RadioVoiceProfile>({})
  const [line, setLine] = useState('')
  const [clip, setClip] = useState<Clip | null>(null)
  const [confirm, setConfirm] = useState<Audition | null>(null)
  const [busy, setBusy] = useState<'loading' | 'saving' | null>('loading')
  const [issue, setIssue] = useState('')
  const [notice, setNotice] = useState('')
  const [ack, setAck] = useState(false)
  const lock = useRef(false)
  const generation = useRef(0)
  const [listening, setListening] = useState(false)
  const working = useRef(false)
  const person = catalog?.speakers.find(item => item.speaker === selected)
  const dirty = JSON.stringify(profileOf(draft)) !== JSON.stringify(profileOf(person?.profile ?? {}))
  const routes = [...draft.models ?? [], ...draft.backchannel_models ?? []]
  const hasCost = !draft.models?.length || routes.some(route => catalog?.models.find(m => m.model === route.model)?.may_charge)
  const invalid = (['models', 'backchannel_models'] as const).find(key => draft[key]?.some(route => {
    const model = catalog?.models.find(m => m.model === route.model)
    if (!model) return true
    if (canUse(route, model, selected)) return false
    // An offline optional preset may be saved unchanged, even if it cannot be auditioned now.
    return model.voice_required || model.speaker_mapping || !person?.profile[key]?.some(previous =>
      previous.model === route.model && previous.voice === route.voice)
  }))

  function stopPreview() {
    ++generation.current
    working.current = false
    setListening(false)
    setClip(null)
    setConfirm(null)
  }
  function change(next: RadioVoiceProfile) {
    setDraft(next)
    setIssue('')
    setNotice('')
    setAck(false)
    setConfirm(null)
  }
  function pick(next: RadioVoices, speaker: string) {
    const chosen = next.speakers.find(row => row.speaker === speaker) ?? next.speakers[0]
    const switched = chosen?.speaker !== selected
    if (switched) stopPreview()
    if (switched || !chosen?.profile.models?.length) setSection('models')
    select(chosen?.speaker ?? '')
    change(chosen?.profile ?? {})
  }
  async function request(save: boolean) {
    if (lock.current || !session.current()) return
    if (save && (!person || !catalog || !dirty || invalid || (hasCost && !ack))) return
    lock.current = true
    setBusy(save ? 'saving' : 'loading')
    setIssue('')
    setNotice('')
    try {
      const fresh = save && catalog
        ? await session.save(catalog.revision, selected, profileOf(draft)) : await session.read()
      if (!session.current()) return
      setCatalog(fresh)
      pick(fresh, selected)
      if (save) setNotice('저장했습니다. 다음 합성부터 적용됩니다.')
    } catch (error) {
      if (session.current()) setIssue(message(error))
    } finally {
      lock.current = false
      if (session.current()) setBusy(null)
    }
  }
  useLayoutEffect(() => {
    void request(false)
    return () => { ++generation.current }
  }, [session])

  async function listen(sample: Audition, previous?: string) {
    if (!catalog || working.current || lock.current || !session.current()) return
    working.current = true
    const turn = ++generation.current
    const current = () => turn === generation.current && session.current()
    let id = previous
    setConfirm(null)
    setListening(true)
    setClip({ sample })
    try {
      id ??= await session.start(catalog.revision, selected, sample.route, sample.text, sample.back, sample.paid)
      if (!current()) return
      const audio = await session.listen(id, current)
      if (audio && current()) setClip({ sample, id, audio })
    } catch (error) {
      if (current()) setClip({ sample, id: error instanceof RadioVoiceRetryable ? id : undefined, error: message(error) })
    } finally {
      if (current()) { working.current = false; setListening(false) }
    }
  }
  function preview(route: RadioVoiceRoute, model: RadioVoiceModel) {
    const voice = model.voices.find(item => item.id === route.voice)?.label || '화자 기본값'
    const sample = { route, label: model.label + ' · ' + voice, text: line.trim(),
      back: section === 'backchannel_models', paid: model.may_charge }
    if (sample.paid) setConfirm(sample)
    else void listen(sample)
  }

  return html`
    <div className="rv-desk">
      <div className="rv-head">
        ${catalog && html`<label>방송 화자
          <select aria-label="방송 화자" value=${selected} disabled=${!!busy || dirty || !person}
            onChange=${(e: ChangeEvent<HTMLSelectElement>) => pick(catalog, e.currentTarget.value)}>
            ${catalog.speakers.map(item => html`
              <option key=${item.speaker} value=${item.speaker}>
                ${item.speaker === item.label ? item.speaker : item.label + ' · ' + item.speaker}
              </option>
            `)}
          </select>
        </label>`}
        <button className="rv-reload" type="button" disabled=${!!busy} onClick=${() => void request(false)}>
          <${RotateCw} size=${14} />${busy === 'loading' ? '불러오는 중' : dirty ? '변경 취소 후 다시 불러오기' : '다시 불러오기'}
        </button>
      </div>
      ${issue && html`<p role="alert">${issue}</p>`}
      ${catalog && !person && html`<p>station.toml에 진행자나 패널을 먼저 등록하세요.</p>`}
      ${catalog && person && html`
        <fieldset className="rv-form" disabled=${!!busy}>
          <p className="rv-roster">${[...person.roles.map(speakerRole), catalog.language.toUpperCase(),
            '미리듣기는 방송에 나가지 않습니다.'].join(' · ')}</p>
          <div className="rv-fields">
            <label>말투 · 사투리
              <input type="text" maxLength=${80} placeholder="예시 · 부산, 표준어, 천천히" value=${draft.dialect ?? ''}
                onChange=${(e: ChangeEvent<HTMLInputElement>) => change({ ...draft, dialect: e.currentTarget.value })} />
            </label>
            <label>Keeper에게 줄 진행 지시
              <textarea rows=${2} maxLength=${480} placeholder="예시 · 상대가 한 말에서 한 가지를 짚어 가볍게 받아칩니다."
                value=${draft.direction ?? ''}
                onChange=${(e: ChangeEvent<HTMLTextAreaElement>) => change({ ...draft, direction: e.currentTarget.value })} />
            </label>
          </div>
          <p className="rv-hint">대사에도 나올 수 있는 표현은 ‘말투 · 사투리’에 적으세요.</p>
          <div className="rv-switch" role="group" aria-label="발화 종류">
            ${(['models', 'backchannel_models'] as const).map(key => html`
              <button key=${key} type="button" aria-pressed=${key === section}
                onClick=${() => { setConfirm(null); setSection(key) }}>
                ${key === 'models' ? '본 대사' : '맞장구'}
                <span>${draft[key]?.length ?? (key === 'models' ? '기본' : '본 대사와 동일')}</span>
              </button>
            `)}
          </div>
          <p className="rv-hint">위에서부터 시도하고 성공하면 멈춥니다. 미리듣기는 선택한 목소리만 사용합니다.</p>
          <${RadioVoicePlan} models=${catalog.models} section=${section} speaker=${selected} draft=${draft}
            change=${change} preview=${preview} busy=${listening || !line.trim()} />
          <div className="rv-sample">
            <label>미리듣기 대사
              <input type="text" maxLength=${80} value=${line} placeholder="들어 볼 대사를 직접 입력하세요."
                onChange=${(e: ChangeEvent<HTMLInputElement>) => { setLine(e.currentTarget.value); setConfirm(null) }} />
            </label>
            ${confirm && html`
              <div className="rv-confirm">
                <p>${confirm.label}에 대사를 보내면 요금이 발생할 수 있습니다.</p>
                <button type="button" onClick=${() => void listen(confirm)}>확인하고 미리 듣기</button>
                <button type="button" onClick=${() => setConfirm(null)}>취소</button>
              </div>
            `}
            ${clip && html`
              <div className="rv-clip">
                <div className="rv-meta">
                  <strong>${clip.sample.label} · ${clip.sample.back ? '맞장구' : '본 대사'}</strong>
                  <button aria-label="미리듣기 닫기" title="미리듣기 닫기" type="button" onClick=${stopPreview}><${X} size=${15} /></button>
                </div>
                <p>${clip.sample.text}</p>
                ${listening && html`<p role="status">합성 중입니다. 창을 닫아도 이미 보낸 요청은 계속됩니다.</p>`}
                ${clip.error && html`<p role="alert">${clip.error}</p>`}
                ${clip.error && clip.id && html`<button type="button" onClick=${() => void listen(clip.sample, clip.id)}>결과만 다시 받기</button>`}
                ${shown && !suspended && clip.audio && html`<${Player} audio=${clip.audio} />`}
              </div>
            `}
          </div>
          ${invalid && html`<p role="alert">${invalid === 'models' ? '본 대사' : '맞장구'}에서 등록된 목소리를 선택해 주세요.</p>`}
          ${dirty && hasCost && html`
            <label className="rv-ack">
              <input type="checkbox" checked=${ack}
                onChange=${(e: ChangeEvent<HTMLInputElement>) => setAck(e.currentTarget.checked)} />
              ${draft.models?.length ? '선택한 모델이나 대체 모델을 사용할 때 비용이 발생할 수 있습니다.'
                : '방송국 기본 설정을 사용하면 유료 음성 서비스가 호출될 수 있습니다.'}
            </label>
          `}
          <div className="rv-actions">
            <button type="button" disabled=${!Object.values(profileOf(draft)).some(Boolean)}
              onClick=${() => { change({}); setSection('models') }}>기본값으로</button>
            ${dirty && html`<button type="button" onClick=${() => pick(catalog, selected)}>변경 취소</button>`}
            <button className="rv-save" type="button" disabled=${!dirty || invalid || (hasCost && !ack)}
              onClick=${() => void request(true)}><${Save} size=${15} />${busy === 'saving' ? '저장 중' : '화자 설정 저장'}</button>
          </div>
          ${dirty && html`<p className="rv-hint">화자를 바꾸기 전에 저장하거나 변경을 취소하세요.</p>`}
          ${notice && html`<p role="status" className="rv-ok"><${Check} size=${15} /> ${notice}</p>`}
        </fieldset>
      `}
    </div>
  `
}

function RadioConnection({ instance, epoch, unavailable, room, opened }:
  Props & { room: Room | null; opened: ReadonlySet<Room> }) {
  const usable = useRef(!unavailable)
  useLayoutEffect(() => { usable.current = !unavailable }, [unavailable])
  const [connection, setConnection] = useState<RadioVoiceSession | null>(null)
  const [denied, setDenied] = useState(false)
  useLayoutEffect(() => {
    const lifetime = new AbortController()
    setConnection(bindRadioVoices(instance, epoch, lifetime.signal, () => {
      lifetime.abort()
      setConnection(null)
      setDenied(true)
    }, () => usable.current))
    return () => lifetime.abort()
  }, [epoch, instance.instance_id, instance.incarnation])
  if (denied) return html`<p role="alert">운영자 권한을 확인해 주세요.</p>`
  if (!connection) return html`<p role="status">같은 작업 공간의 관리자 화면에서 열어 주세요.</p>`
  // Each desk mounts when its room first opens and then stays, hidden, so a draft survives a switch.
  return html`
    ${room === 'health' && !unavailable && html`<${VoiceHealthDesk} session=${connection} />`}
    ${opened.has('voices') && html`<div hidden=${room !== 'voices'}>
      <${Desk} session=${connection} shown=${room === 'voices'} suspended=${!!unavailable} />
    </div>`}
    ${opened.has('programmes') && html`<div hidden=${room !== 'programmes'}>
      <${ProgrammeDesk} session=${connection} />
    </div>`}
    ${opened.has('settings') && html`<div hidden=${room !== 'settings'}>
      <${StationSettingsDesk} session=${connection} />
    </div>`}
  `
}

export function AddonRadioVoices({ instance, epoch, unavailable }: Props) {
  const [expanded, setExpanded] = useState<Room | false | null>(null)
  const [opened, setOpened] = useState<ReadonlySet<Room>>(() => new Set())
  const room = expanded || null
  const visible = room && !unavailable
  function toggle(next: Room) {
    setExpanded(room === next ? false : next)
    if (!opened.has(next)) setOpened(new Set([...opened, next]))
  }
  if (!radioVoiceCandidate(instance) || !canManageWorkspaceContent(authSession.value) || sessionEpoch.value !== epoch) return null
  return html`
    <section className="radio-voices" aria-label="Radio 목소리">
      <button type="button" className="rv-toggle" aria-expanded=${visible && room === 'programmes'} disabled=${unavailable}
        onClick=${() => toggle('programmes')}>
        <${CalendarClock} size=${19} /><strong>편성</strong><span>프로그램 제목 · 소개 · 진행자 · 패널</span>
        <${ChevronDown} size=${17} />
      </button>
      <button type="button" className="rv-toggle" aria-expanded=${visible && room === 'voices'} disabled=${unavailable}
        onClick=${() => toggle('voices')}>
        <${AudioLines} size=${19} /><strong>목소리 설정</strong><span>화자별 모델 · 맞장구 · 미리듣기</span>
        <${ChevronDown} size=${17} />
      </button>
      <button type="button" className="rv-toggle" aria-expanded=${visible && room === 'settings'} disabled=${unavailable}
        onClick=${() => toggle('settings')}>
        <${Settings2} size=${19} /><strong>방송국 설정</strong><span>station.toml · 켜고 끄기 · 숫자 · 글자</span>
        <${ChevronDown} size=${17} />
      </button>
      <button type="button" className="rv-toggle" aria-expanded=${visible && room === 'health'} disabled=${unavailable}
        onClick=${() => toggle('health')}>
        <${Activity} size=${19} /><strong>음성 합성 상태</strong><span>인증 · 마지막 성공과 실패 · 대체 음성</span>
        <${ChevronDown} size=${17} />
      </button>
      ${expanded !== null && html`
        <div hidden=${!visible}>
          <${RadioConnection} key=${JSON.stringify([epoch, instance.instance_id, instance.incarnation])}
            instance=${instance} epoch=${epoch} unavailable=${unavailable} room=${room} opened=${opened} />
        </div>
      `}
    </section>
  `
}
