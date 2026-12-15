import { useLayoutEffect, useRef, useState, type ChangeEvent } from 'react'
import { Download, Headphones } from 'lucide-react'
import { html } from '../../lib/html'
import type { RadioVoices, RadioVoiceSession } from './radio-voices'
import type { StudioTurn } from './radio-studio'
import { planMix, renderMix } from './radio-studio-mix'

interface Props {
  session: RadioVoiceSession
  catalog: RadioVoices
  turns: readonly StudioTurn[]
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

export function StudioPlayer({ session, catalog, turns, disabled, onBusy }: Props) {
  const [cast, setCast] = useState(new Map<string, string>())
  const [paid, setPaid] = useState(false)
  const [progress, setProgress] = useState('')
  const [issue, setIssue] = useState('')
  const [mix, setMix] = useState<Awaited<ReturnType<typeof renderMix>>>(null)
  const job = useRef<symbol | null>(null)
  const actors = [...new Set(turns.filter(t => t.decision === 'speak').map(t => t.actor))]
  const plan = planMix(turns, catalog, cast)
  const charges = plan.stems.filter(s => s.paid).length

  useLayoutEffect(() => () => { job.current = null; onBusy(false) }, [onBusy])

  function stop() {
    job.current = null
    setProgress('')
    onBusy(false)
  }

  async function listen() {
    if (job.current || disabled || !session.current() || plan.missing.length || (charges && !paid)) return
    const ticket = job.current = Symbol()
    const current = () => job.current === ticket && session.current()
    onBusy(true)
    setMix(null)
    setIssue('')
    setPaid(false)
    try {
      const result = await renderMix(session, catalog.revision, plan.stems, paid, current, setProgress)
      if (current()) setMix(result)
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
                  setMix(null)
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
      ${!!charges && !progress && html`
        <label className="rv-ack"><input type="checkbox" checked=${paid} disabled=${disabled}
          onChange=${(e: ChangeEvent<HTMLInputElement>) => setPaid(e.currentTarget.checked)} />
          대사를 유료 음성 서비스에 보내는 데 동의합니다. 최대 ${charges}회 청구될 수 있습니다.
        </label>
      `}
      ${progress ? html`
        <div className="rv-actions">
          <span role="status">${progress}</span>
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
      ${mix?.omitted.length ? html`<p role="status">앞 발언 안에 들어가지 않아 제외한 맞장구 · ${mix.omitted.join(', ')}</p>` : null}
      ${mix && html`<${Recording} audio=${mix.audio} />`}
    </section>
  `
}
