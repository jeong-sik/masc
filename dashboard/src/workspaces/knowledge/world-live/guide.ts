import { useEffect, useEffectEvent, useLayoutEffect, useRef, useState, type ChangeEvent, type Ref, type SubmitEvent } from 'react'
import { authSession, canManageWorkspaceContent, currentSessionEpoch, isEpochCurrent } from '../../../core/auth'
import { formatTimeHmMs } from '../../../lib/format-time'
import { html } from '../../../lib/html'
import { useLatestRead } from '../../../lib/use-request'
import { description, evidence, narrate, newsKey, type Mode, type Selection, type Story } from './narration'
import { PLACES, PLACES_IN_ORDER, type RecordView, type Scene } from './scene'

const MINUTE = 60_000

interface Edition {
  readonly story: Story
  readonly mode: Mode
  readonly question: string | null
  readonly started: number
  readonly rows: readonly RecordView[]
}

// Re-read on every render. An older answer may quote any input, including
// one outside its citations. A withdrawn post must take that answer with it.
function stillShared(scene: Scene, edition: Edition) {
  return edition.rows.every(row => {
    if (row.place !== 'memory' && row.place !== 'board') return true
    const visible = scene[row.place].records.find(current => current.key === row.key)
    return visible && description(visible) === description(row)
  })
}

export interface Citation {
  readonly source: RecordView
  readonly number: number
}

interface Pointer {
  readonly point: (citation: Citation | null, reveal?: boolean) => void
}

function Report({ edition, point, scene }: Pointer & { edition: Edition; scene: Scene }) {
  const { story, mode, question, started } = edition
  useLayoutEffect(() => {
    const first = edition.story.sources[0]
    if (first) point({ source: first, number: 1 })
    return () => point(null)
  }, [edition, point])
  return html`<article className="wl-report" data-imagined=${mode === 'imagine'}>
    <small>${mode === 'imagine' ? '가상 장면 · 기록에는 반영되지 않음' : 'AI 해설'} · ${formatTimeHmMs(started)} 장면 · ${story.model}</small>
    ${question && html`<b>${question}</b>`}
    <p>${story.text}</p>
    <ol aria-label="해설의 근거">
      ${story.sources.map((row, i) => html`<li key=${row.key}>
        <a href=${row.href}>${PLACES[row.place]} · ${row.title}</a> <small>${row.line}</small>
        ${scene[row.place].records.some(current => current.key === row.key) &&
          html`<button type="button" className="btn-ghost btn-sm" aria-label=${`근거 ${i + 1} 지도에서 보기`}
            onClick=${() => point({ source: row, number: i + 1 }, true)}>지도에서 보기</button>`}
      </li>`)}
    </ol>
  </article>`
}

interface Props extends Pointer {
  readonly anchor?: Ref<HTMLElement>
  readonly scene: Scene
  readonly pick: Selection | null
  readonly theme: string
  readonly speaker: string
  readonly connected: boolean
  readonly lost: boolean
}

export function Guide({ scene, pick, theme, speaker, connected, lost, point, anchor }: Props) {
  const [reader] = useState(currentSessionEpoch)
  const [mode, setMode] = useState<Mode>('observe')
  const [words, setWords] = useState('')
  const [automatic, setAutomatic] = useState(false)
  const [edition, setEdition] = useState<Edition | null>(null)
  const [problem, setProblem] = useState<string | null>(null)
  const [visible, setVisible] = useState(!document.hidden)
  const { run, loading, drop } = useLatestRead()
  const last = useRef<{ reported: string | null; at: number } | null>(null)
  const rows = evidence(scene, pick)
  const ready = !lost && rows.length > 0
  const key = newsKey(scene)
  const settling = PLACES_IN_ORDER.some(place => ['loading', 'stale'].includes(scene[place].state))
  const canFollow = connected && ready && !settling && visible
  const blank = words.trim() === ''

  useEffect(() => {
    const change = () => setVisible(!document.hidden)
    document.addEventListener('visibilitychange', change)
    return () => document.removeEventListener('visibilitychange', change)
  }, [])

  function ask(question: string | null) {
    // A delayed dispatch belongs to the reader who collected these records.
    // A new administrator's callable session cannot take that reader's place.
    if (!ready || loading || !isEpochCurrent(reader) || !canManageWorkspaceContent(authSession.peek())) return
    const started = Date.now()
    // A cancellation or bad citation spent a request, but did not describe
    // this scene. An explicit restart may ask for it again after the interval.
    last.current = { reported: null, at: started }
    setProblem(null)
    void run(async (signal, wanted) => {
      const result = await narrate(rows, pick, `${theme} · ${speaker}`, mode, question, signal)
      if (!wanted()) return
      if (result.ok) {
        last.current = { reported: question === null ? key : null, at: started }
        setEdition({ story: result.value, rows, mode, started, question })
      } else {
        setAutomatic(false)
        if (result.error.status === 413) setProblem(rows.length === 1
          ? '이 기록과 질문이 전송 한도를 넘습니다. 질문을 줄이거나 더 짧은 기록을 골라 주세요.'
          : '자료가 너무 큽니다. 기록을 하나 고르거나 더 짧은 질문을 보내 주세요.')
        else if (result.error.kind === 'decode') setProblem(result.error.message)
        else setProblem('해설을 받지 못했습니다. 기록과 원문은 계속 볼 수 있습니다.')
      }
    })
  }

  // At most one in flight and one pending edition. The timer reads the
  // latest scene even when many changes arrived during the previous call.
  const follow = useEffectEvent(() => {
    if (canFollow && automatic && !document.hidden && last.current?.reported !== key) ask(null)
  })
  // Suspense can hide this view before unmounting it. Retire its timer as
  // soon as the drawing leaves the screen.
  useLayoutEffect(() => {
    if (!automatic || !canFollow || loading || last.current?.reported === key) return
    const delay = last.current ? Math.max(0, last.current.at + MINUTE - Date.now()) : 0
    const timer = window.setTimeout(follow, delay)
    return () => window.clearTimeout(timer)
  }, [automatic, canFollow, loading, key])

  function stop() {
    setAutomatic(false)
    drop()
  }

  return html`<section ref=${anchor} tabIndex=${-1} className="wl-guide" aria-label="세계 해설">
    <div className="wl-flex">
      <h2>${speaker}</h2>
      ${!pick && mode === 'observe' && html`<button type="button" className="btn-ghost btn-sm"
        aria-pressed=${automatic} disabled=${!automatic && (!canFollow || loading)}
        onClick=${() => automatic ? stop() : setAutomatic(true)}>
        ${automatic ? '실시간 해설 끄기' : '실시간 해설 켜기'}
      </button>`}
    </div>
    ${automatic && !canFollow && html`<p role="status">새 기록을 확인할 때까지 자동 해설을 쉽니다.</p>`}
    <div aria-live="polite">
      ${edition && (stillShared(scene, edition)
        ? html`<${Report} edition=${edition} scene=${scene} point=${point} />`
        : html`<p>발췌한 기록이 달라졌거나 확인되지 않아 이전 해설을 숨겼습니다.</p>`)}
      ${problem && html`<p className="wl-warning">${problem}</p>`}
      ${loading && html`<p>근거를 읽고 있습니다… <button type="button" className="btn-ghost btn-sm" onClick=${stop}>중단</button>
        <small>중단해도 서버에서 후속 모델을 호출할 수 있습니다.</small></p>`}
    </div>
    <form onSubmit=${(event: SubmitEvent<HTMLFormElement>) => {
      event.preventDefault()
      if (loading || !ready || (blank && mode === 'imagine')) return
      setAutomatic(false)
      setEdition(null)
      ask(words.trim() || null)
    }}>
      <div className="wl-flex">
        <label htmlFor="wl-question">${pick ? PLACES[pick.place] : '세계 전체'}에 관해</label>
        <label><input type="checkbox" checked=${mode === 'imagine'} disabled=${loading}
          onChange=${(event: ChangeEvent<HTMLInputElement>) => {
            setAutomatic(false)
            setMode(event.currentTarget.checked ? 'imagine' : 'observe')
            setEdition(null)
            setProblem(null)
          }} /> 가정해 보기</label>
      </div>
      ${pick && rows[0] && html`<small className="wl-subject" id="wl-subject">
        ${rows[0].title} · ${rows[0].line}${pick.compareTo && rows[1] && ` → ${rows[1].title} · ${rows[1].line}`}
      </small>`}
      <textarea id="wl-question" aria-describedby=${pick && rows[0] ? 'wl-subject' : undefined}
        rows="2" maxLength=${2048} value=${words}
        placeholder=${mode === 'imagine' ? '이 규칙이 바뀐다면 어떤 일이 생길까?'
          : pick?.compareTo ? '그 뒤로 어떻게 달라졌어?' : '여기서 지금 무슨 일이 일어나고 있어?'}
        onChange=${(event: ChangeEvent<HTMLTextAreaElement>) => setWords(event.currentTarget.value)} />
      <div className="wl-flex">
        <details>
          <summary>해설 서버에 보낼 기록 ${rows.length}건</summary>
          <ol>${rows.map((row, i) => html`<li key=${row.key}>${PLACES[row.place]} · ${description(row, pick?.compareTo ? i : undefined)}</li>`)}</ol>
        </details>
        <button type="submit" className="btn-primary" disabled=${!ready || loading || (blank && mode === 'imagine')}>
          ${mode === 'imagine' ? '가상 장면 보기' : !blank ? '물어보기' : pick?.compareTo ? '변화 해설' : '지금 해설'}
        </button>
      </div>
    </form>
    <small>기본 모델에 기록별 최대 720자와 질문을 보냅니다. ${!pick && '실시간 해설은 켜 둔 동안 변화가 생기면 분당 최대 한 번 요청합니다. ' }모델 사용료가 들 수 있습니다.</small>
  </section>`
}
