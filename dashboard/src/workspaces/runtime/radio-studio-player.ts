import { useLayoutEffect, useRef, useState, type ChangeEvent } from 'react'
import { Download, Headphones } from 'lucide-react'
import { html } from '../../lib/html'
import type { RadioVoices, RadioVoiceSession } from './radio-voices'
import type { StudioTurn } from './radio-studio'
import { mixdown, planMix, renderMix, type Tape } from './radio-studio-mix'

interface Props {
  session: RadioVoiceSession
  catalog: RadioVoices
  turns: readonly StudioTurn[]
  revision: string
  suspended: boolean
  disabled: boolean
  onBusy: (active: boolean) => void
}

function Recording({ audio }: { audio: Blob }) {
  const player = useRef<HTMLAudioElement>(null)
  const [url, setUrl] = useState('')
  useLayoutEffect(() => {
    const node = player.current
    const src = URL.createObjectURL(audio)
    setUrl(src)
    return () => {
      node?.pause()
      node?.removeAttribute('src')
      URL.revokeObjectURL(src)
    }
  }, [audio])
  return html`
    <div className="rv-clip">
      <audio ref=${player} aria-label="청음실 녹음 재생" controls preload="metadata" src=${url || undefined} />
      <a href=${url || undefined} download="rehearsal.wav"><${Download} size=${14} /> WAV 저장</a>
    </div>
  `
}

interface Mix {
  id: number
  cast: ReadonlyMap<string, string>
  includeCues: boolean
  tape: Tape
  audio: Blob
}

function Mixer({ mix, suspended }: { mix: Mix; suspended: boolean }) {
  const [levels, setLevels] = useState(new Map<string, number>())
  const [muted, setMuted] = useState(new Set<number>())
  const [audio, setAudio] = useState(mix.audio)
  const [pauseMs, setPauseMs] = useState(mix.tape.longestPauseMs)
  const [dirty, setDirty] = useState(false)
  const [error, setError] = useState(false)
  const actors = [...new Set(mix.tape.tracks.map(t => t.stem.actor))]

  function apply() {
    try {
      setAudio(mixdown(mix.tape, levels, muted, pauseMs))
      setDirty(false)
      setError(false)
    } catch { setError(true) }
  }
  return html`
    <details className="rs-levels">
      <summary>청음 믹서 · 추가 합성 없이 조절</summary>
      ${actors.map(name => {
        const value = Math.round(100 * (levels.get(name) ?? 1))
        return html`
          <label key=${name}>${name} · ${value}%
            <input type="range" min="0" max="100" aria-label=${name + ' 음량'} value=${value}
              onChange=${(e: ChangeEvent<HTMLInputElement>) => {
                setLevels(new Map(levels).set(name, e.currentTarget.valueAsNumber / 100))
                setDirty(true)
              }} />
          </label>
        `
      })}
      ${mix.tape.longestPauseMs > 0 && html`
        <label>발언 사이 무음 · ${pauseMs === mix.tape.longestPauseMs ? '원본 유지' : '최대 ' + pauseMs + 'ms'}
          <input type="range" min="0" max=${mix.tape.longestPauseMs} value=${pauseMs}
            aria-label="발언 사이 최대 무음" aria-valuetext=${pauseMs === mix.tape.longestPauseMs ? '원본 유지' : pauseMs + '밀리초'}
            onChange=${(e: ChangeEvent<HTMLInputElement>) => {
              setPauseMs(e.currentTarget.valueAsNumber)
              setDirty(true)
            }} />
          <span className="rv-hint">왼쪽으로 줄이고 끝까지 오른쪽으로 밀면 원래 간격으로 돌아옵니다. 말하는 도중의 쉼은 유지합니다.</span>
        </label>
      `}
      ${mix.tape.tracks.map(({ stem }) => stem.at !== null && html`
        <label key=${stem.turn} className="rv-ack">
          <input type="checkbox" checked=${!muted.has(stem.turn)}
            onChange=${(e: ChangeEvent<HTMLInputElement>) => {
              const next = new Set(muted)
              if (e.currentTarget.checked) next.delete(stem.turn)
              else next.add(stem.turn)
              setMuted(next)
              setDirty(true)
            }} />
          ${stem.actor} · 맞장구 · ${stem.text}
        </label>
      `)}
      <button type="button" disabled=${!dirty} onClick=${apply}>녹음에 적용</button>
      ${error && html`<p role="alert">조절한 녹음을 만들지 못했습니다. 이전 녹음을 유지합니다.</p>`}
    </details>
    ${!suspended && html`<${Recording} audio=${audio} />`}
  `
}

export function StudioPlayer({ session, catalog, revision, turns, suspended, disabled, onBusy }: Props) {
  const [cast, setCast] = useState(new Map<string, string>())
  const [paid, setPaid] = useState(false)
  const [progress, setProgress] = useState('')
  const [issue, setIssue] = useState('')
  const [mix, setMix] = useState<Mix | null>(null)
  const [includeCues, setIncludeCues] = useState(true)
  const [paused, setPaused] = useState('')
  const resume = useRef<((again: boolean) => void) | null>(null)
  const job = useRef<symbol | null>(null)
  const actors = [...new Set(turns.filter(t => t.decision === 'speak').map(t => t.actor))]
  const plan = planMix(turns, catalog, cast, includeCues)
  const charges = plan.stems.filter(s => s.paid).length
  const changed = mix && (mix.includeCues !== includeCues ||
    actors.some(name => (mix.cast.get(name) ?? name) !== (cast.get(name) ?? name)))

  useLayoutEffect(() => () => {
    job.current = null
    resume.current?.(false)
    onBusy(false)
  }, [onBusy])

  function retry(message: string) {
    return new Promise<boolean>(resolve => {
      resume.current = resolve
      setPaused(message)
    })
  }

  function answer(again: boolean) {
    resume.current?.(again)
    resume.current = null
    setPaused('')
  }

  function stop() {
    job.current = null
    answer(false)
    setProgress('')
    onBusy(false)
  }

  async function listen() {
    if (job.current || suspended || disabled || !session.current() || plan.missing.length || (charges && !paid)) return
    const ticket = job.current = Symbol()
    const current = () => job.current === ticket && session.current()
    onBusy(true)
    setIssue('')
    setPaid(false)
    try {
      const tape = await renderMix({ session, voiceRevision: catalog.revision, revision, stems: plan.stems,
        allowPaid: paid, current, update: setProgress, retry })
      if (tape && current()) {
        const audio = mixdown(tape, new Map(), new Set())
        setMix(previous => ({ id: (previous?.id ?? 0) + 1, cast, includeCues, tape, audio }))
      }
    } catch (error) {
      if (current()) setIssue(error instanceof Error ? error.message : '녹음을 만들지 못했습니다.')
    } finally {
      if (current()) stop()
    }
  }

  return html`
    <section className="rv-sample" aria-label="대화 미리듣기">
      <strong>발언만 듣기</strong>
      <p className="rv-hint">이번 청음에 쓸 화자를 골라 주세요. 메모와 패스는 소리로 만들지 않습니다.</p>
      <div className="rs-cast">
        ${actors.map(actor => {
          const registered = catalog.speakers.some(row => row.speaker === actor)
          const choices = [...new Set(plan.stems.filter(s => s.actor === actor).map(s => s.label))]
          return html`
            <label key=${actor}>${actor}
              <select aria-label=${actor + ' 청음 화자'} value=${cast.get(actor) ?? (registered ? actor : '')}
                disabled=${disabled || !!progress} onChange=${(e: ChangeEvent<HTMLSelectElement>) => {
                  setCast(new Map(cast).set(actor, e.currentTarget.value))
                  setIssue('')
                  setPaid(false)
                }}>
                ${!registered && html`<option value="">목소리 배정</option>`}
                ${catalog.speakers.map(row => html`
                  <option key=${row.speaker} value=${row.speaker}>
                    ${row.label === row.speaker ? row.speaker : row.label + ' · ' + row.speaker}
                  </option>
                `)}
              </select>
              <span>${plan.missing.includes(actor) ? '사용할 수 있는 음성을 선택해 주세요.' : choices.join(' / ')}</span>
            </label>
          `
        })}
      </div>
      ${turns.some(t => t.backchannel) && html`
        <label className="rv-ack">
          <input type="checkbox" checked=${includeCues} disabled=${disabled || !!progress}
            onChange=${(e: ChangeEvent<HTMLInputElement>) => {
              setIncludeCues(e.currentTarget.checked)
              setPaid(false)
              setIssue('')
            }} />
          맞장구도 합성 · 앞 발언보다 길면 녹음에서 빠져도 합성 비용이 들 수 있습니다.
        </label>
      `}
      ${!!charges && !progress && html`
        <label className="rv-ack"><input type="checkbox" checked=${paid} disabled=${disabled}
          onChange=${(e: ChangeEvent<HTMLInputElement>) => setPaid(e.currentTarget.checked)} />
          대사를 유료 음성 서비스에 보내는 데 동의합니다. 최대 ${charges}회 청구될 수 있습니다.
        </label>
      `}
      ${progress ? html`
        <div className="rv-actions">
          <span role="status">${progress}</span>
          ${paused && html`
            <span role="alert">${paused}</span>
            <button type="button" onClick=${() => answer(true)}>결과만 다시 받기</button>
          `}
          <button type="button" onClick=${stop}>남은 합성 취소</button>
        </div>
        <p className="rv-hint">창을 닫아도 이미 보낸 요청은 처리됩니다.</p>
      ` : html`
        <div className="rv-actions">
          <button type="button" className="rv-save" onClick=${() => void listen()}
            disabled=${disabled || !!plan.missing.length || !plan.stems.length || (!!charges && !paid)}>
            <${Headphones} size=${15} /> ${mix ? '다시 합성' : '대화 합성'}
          </button>
        </div>
      `}
      ${issue && html`<p role="alert">${issue} 다시 합성하면 처음부터 요청합니다.</p>`}
      ${mix?.tape.omitted.length ? html`<p role="status">앞 발언 안에 들어가지 않아 제외한 맞장구 · ${mix.tape.omitted.join(', ')}</p>` : null}
      ${mix && html`
        ${progress ? html`<p className="rv-hint">새 합성이 끝날 때까지 이전 녹음을 재생하고 저장할 수 있습니다.</p>`
          : changed && html`<p className="rv-hint">아래는 이전 녹음입니다. 바꾼 배역과 맞장구는 다시 합성하면 적용됩니다.</p>`}
        <${Mixer} key=${mix.id} mix=${mix} suspended=${suspended} />
      `}
    </section>
  `
}
