import { useEffect, useEffectEvent, useLayoutEffect, useRef, useState, type ChangeEvent, type Dispatch, type Ref, type SetStateAction, type SubmitEvent, type SyntheticEvent } from 'react'
import { authSession, canManageWorkspaceContent, currentSessionEpoch, isEpochCurrent } from '../../../core/auth'
import { PERIOD_WORDS } from '../../../components/common/period-switch'
import { formatTimeHmMs, formatTimestampKo } from '../../../lib/format-time'
import { html } from '../../../lib/html'
import { SOURCE_GROUPS } from '../../../lib/world-memory-sources'
import { useLatestRead } from '../../../lib/use-request'
import { description, materials, narrate, recordCaption, reportTurns, sameScene, type Mode, type ReportTurns, type Selection, type Story } from './narration'
import type { ObservationProgress } from './observation'
import { bind, checkTarget, memoryRange, type Draft } from './question-target'
import { observedChanges, PLACES, PLACES_IN_ORDER, type Place, type RecordView, type Scene } from './scene'
import type { LiveWorldProps } from './use-scene'

const MINUTE = 60_000

const stageWords: Record<ObservationProgress['stage'], string> = {
  select: '질문에 맞는 자료 선별',
  narrate: '해설 작성',
  review: '해설과 근거 대조',
}
const activityWords: Record<ObservationProgress['activity'], string> = {
  choosing: '사용할 모델을 고르고 있습니다.',
  waiting: '모델에 자리가 나기를 기다리고 있습니다.',
  measuring: '입력 크기를 확인하고 있습니다.',
  requesting: '모델의 응답을 기다리고 있습니다.',
}

// HTML maxlength counts UTF-16 code units. Match String_util.utf8_length
// without creating an array the size of a pasted document.
function exceedsQuestionLimit(text: string, maximum: number) {
  if (text.length <= maximum) return false
  let count = 0
  for (const _point of text) if (++count > maximum) return true
  return false
}

interface Edition {
  readonly story: Story
  readonly mode: Mode
  readonly question: string | null
  readonly started: number
  readonly count: number
  readonly matches: number | undefined
  readonly gaps: ReturnType<typeof materials>['gaps']
  readonly memoryPeriod: Scene['memory']['memoryPeriod']
}

function Scope({ gaps }: Pick<Edition, 'gaps'>) {
  const limited = gaps.filter(gap => gap.outsideView).map(gap => PLACES[gap.kind])
  const unread = gaps.filter(gap => gap.readGap).map(gap => PLACES[gap.kind])
  return html`
    ${limited.length > 0 && html`<small>현재 목록 밖의 기록은 해설에 포함하지 않습니다 · ${limited.join(', ')}</small>`}
    ${unread.length > 0 && html`<small className="wl-warning">일부 기록을 확인하지 못했습니다 · ${unread.join(', ')}</small>`}
  `
}

// The catalog can contain every Task in the workspace. Build its preview
// only on request and show one place at a time.
function Preview({ rows, pick, matches, excerpt, currentMemory }: {
  rows: readonly RecordView[]
  pick: Selection | null
  matches?: number
  excerpt: string
  currentMemory: boolean
}) {
  const [open, setOpen] = useState(false)
  const [place, setPlace] = useState<Place | null>(null)
  const places = open && !pick ? PLACES_IN_ORDER.filter(place => rows.some(row => row.place === place)) : []
  const current = place && places.includes(place) ? place : places[0]
  const shown = current ? rows.filter(row => row.place === current) : rows
  return html`<details onToggle=${(e: SyntheticEvent<HTMLDetailsElement>) => setOpen(e.currentTarget.open)}>
    <summary>해설 서버에 보낼 기록 ${rows.length}건 · 사용 범위</summary>
    ${open && html`<div>
      <small>
        ${(!pick || pick.place === 'memory') && (currentMemory
          ? '서버가 현재 기억의 판과 제안자, 연결을 확인합니다. Keeper의 개인 기억 원문과 분류 설명은 보내지 않습니다. '
          : '서버가 변경 번호로 당시 기록을 원장에서 확인합니다. ')}
        ${matches !== undefined ? '기본 모델이 선택한 검색 결과에서 자료를 고릅니다. '
          : (!pick || pick.collection) && '기본 모델이 조회한 전체 목록의 제목, 상태, 작성자·담당자, 시각과 연결을 보고 자료를 고릅니다. '}
        ${(!pick || pick.place === 'memory') && '기억 문장은 비밀값을 가린 뒤 끝까지 읽습니다. 저장된 변경 요약과 관계 사유는 ' + excerpt}
        ${(!pick || pick.place !== 'memory') && '다른 장소의 제목과 세부 내용은 ' + excerpt}
        ${pick && !pick.collection ? '선택한 기록과 연결 자료' : '선별한 기록'}로 해설과 근거 검토를 따로 요청합니다.${' '}
        ${(!pick || pick.place === 'memory') && '인용에서 빠진 기억도 함께 검토합니다.'}
      </small>
      ${current && html`<div className="wl-actions">
        ${places.map(kind => html`<button type="button" className="btn-ghost btn-sm" key=${kind}
          aria-pressed=${current === kind} onClick=${() => setPlace(kind)}>
          ${PLACES[kind]} ${rows.filter(row => row.place === kind).length}
        </button>`)}
      </div>`}
      <ol tabIndex=${0} aria-label="해설 서버에 보낼 기록 목록">${shown.map((row, i) => html`<li key=${row.key}>
        ${matches === undefined ? PLACES[row.place] : i < matches ? '검색 결과' : '연결된 기억'} · ${description(row)}</li>`)}</ol>
    </div>`}
  </details>`
}

export interface Citation {
  readonly source: RecordView
  readonly number: number
}

interface Pointer {
  readonly point?: (citation: Citation | null, reveal?: boolean) => void
}

function turnCaption(row: RecordView, current?: RecordView) {
  return html`<dl className="wl-turn-update" aria-label=${`${row.title} 턴 활동`}>
    <div><dt>해설 당시</dt><dd>${recordCaption(row)}</dd></div>
    ${current && html`<div><dt>최근 관측</dt><dd>${recordCaption(current)}</dd></div>`}
  </dl>`
}

function sourceCaption(story: Story, row: RecordView) {
  const group = story.classifications.get(row)
  if (group === undefined) return null
  return html`<small className=${group === 'in_conflict' ? 'wl-warning' : undefined}>
    해설 당시 출처 · ${SOURCE_GROUPS[group]}
  </small>`
}

function Report({ edition, point, turns, scene, lost }: Pointer & {
  edition: Edition; turns: ReportTurns; scene: Scene; lost: boolean
}) {
  const { story, mode, question, started, memoryPeriod } = edition
  const { ended, changed } = turns
  const pin = useRef<Citation | null>(null)
  // Keep the reader's choice until that particular turn ends or a new
  // report replaces this one. Other citations may end independently.
  useLayoutEffect(() => () => {
    pin.current = null
    point?.(null)
  }, [edition, point])
  useLayoutEffect(() => {
    if (pin.current && !ended.has(pin.current.source.key)) return
    const firstLive = edition.story.sources.findIndex(row => !ended.has(row.key))
    const first = edition.story.sources[firstLive]
    if (!first && !pin.current) return
    pin.current = first ? { source: first, number: firstLive + 1 } : null
    point?.(pin.current)
  }, [edition, ended, point])

  function reveal(source: RecordView, number: number) {
    if (scene[source.place].state !== 'ready') return
    pin.current = { source, number }
    point?.(pin.current, true)
  }
  function sourceActions(row: RecordView, number: number) {
    const caption = sourceCaption(story, row)
    const locate = !point ? null : ended.has(row.key) ? html`<small> · 턴 종료</small>`
      : html`<button type="button" className="btn-ghost btn-sm" aria-label=${`근거 ${number} 지도에서 보기`}
        aria-disabled=${scene[row.place].state !== 'ready'}
        onClick=${() => reveal(row, number)}>지도에서 보기</button>`
    return caption ? html`<div className="wl-source-actions">${caption}${locate}</div>` : locate
  }
  return html`<article className="wl-report" data-imagined=${mode === 'imagine'}>
    <small>${mode === 'imagine' ? '가상 장면 · 기록에는 반영되지 않음' : 'AI 해설'} · ${formatTimeHmMs(started)} 장면</small>
    ${question && html`<b>${question}</b>`}
    <p>${story.text}</p>
    <small>${edition.matches === undefined ? `조회 ${edition.count}건`
      : resultScope(edition.matches, edition.count)} · 해설에 사용 ${story.selected.length}건 · 인용 ${story.sources.length}건</small>
    ${memoryPeriod && html`<small>기억 변경 조회 기간 · ${formatTimestampKo(memoryPeriod.bounds.from_unix)} ~ ${formatTimestampKo(memoryPeriod.bounds.to_unix)}
      <br />${observedChanges(memoryPeriod)}
      <br />보존 기록 중 읽을 수 있는 변경만 집계했습니다.${memoryPeriod.missing > 0 && ` 원문 근거 누락 ${memoryPeriod.missing}건.`}</small>`}
    <${Scope} gaps=${edition.gaps} />
    ${story.editionsUnconfirmed && html`<small>해설 서버가 대조한 판은 확인할 수 없습니다. 판 번호는 화면을 읽은 시점 기준입니다.</small>`}
    <ol aria-label="해설의 근거">
      ${story.sources.map((row, i) => html`<li key=${row.key}>
        <a href=${row.versionHref ?? row.href}>${PLACES[row.place]} · ${row.title}</a>${' '}
        ${row.place !== 'turn' && html`<small>${recordCaption(row)}</small>`}
        ${sourceActions(row, i + 1)}
        ${row.place === 'turn' && turnCaption(row, lost ? undefined : changed.get(row.key))}
      </li>`)}
    </ol>
    <details>
      <summary>AI 해설 및 근거 검토</summary>
      ${story.selectors.length > 0 && html`<small>자료 선택 ${story.selectors.length}회 · ${Array.from(new Set(story.selectors)).join(', ')}</small>`}
      <small>해설 · ${story.model}</small>
      <small>근거 대조 · ${story.reviewer}</small>
      ${story.reviewedMemory.length > 0 && html`<div>
        <b>인용 외에 검토한 기억 ${story.reviewedMemory.length}건</b>
        <small>빠진 조건이나 반대 관측이 있는지 함께 읽은 자료입니다. 답변의 인용 수에는 포함되지 않습니다.</small>
        <ul aria-label="인용 외에 검토한 기억">
          ${story.reviewedMemory.map(row => html`<li key=${row.key}>
            <a href=${row.versionHref ?? row.href}>${row.title}</a> <small>${recordCaption(row)}</small>
            ${sourceCaption(story, row)}
          </li>`)}
        </ul>
      </div>`}
      ${story.classifications.size > 0 && html`<small>
        출처 분류는 해설을 만들 때 확인한 원본들의 관계입니다. 같은 주장으로 묶여도 사실 여부나 독립적인 확인 횟수는 알 수 없습니다.
      </small>`}
      <small>모델의 판단에는 오류가 있을 수 있습니다. 위 링크에서 원본을 확인하세요.</small>
    </details>
  </article>`
}

interface Props extends Pointer {
  readonly limits: LiveWorldProps['limits']
  readonly lastRead: LiveWorldProps['lastRead']
  readonly anchor?: Ref<HTMLElement>
  readonly scene: Scene
  readonly pick: Selection | null
  readonly draft: Draft | null
  readonly compose: Dispatch<SetStateAction<Draft | null>>
  readonly returnTo?: (pick: Selection) => void
  readonly theme: string
  readonly speaker: string
  readonly connected: boolean
  readonly lost: boolean
}

function resultScope(matches: number, count: number) {
  return `검색 결과 ${matches}건` + (count > matches ? ` · 직접 연결된 기억 ${count - matches}건` : '')
}

export function Guide({ scene, pick: requested, draft, compose, returnTo, theme, speaker, connected, lost, point, anchor, limits, lastRead }: Props) {
  const [reader] = useState(currentSessionEpoch)
  const [mode, setMode] = useState<Mode>(draft?.mode ?? 'observe')
  const words = draft?.words ?? ''
  const target = draft?.target
  const pick = target?.pick ?? requested
  const [automatic, setAutomatic] = useState(false)
  const [edition, setEdition] = useState<Edition | null>(null)
  const [problem, setProblem] = useState<string | null>(null)
  const [progress, setProgress] = useState<ObservationProgress | null>(null)
  const [visible, setVisible] = useState(!document.hidden)
  const { run, loading, drop } = useLatestRead()
  const [last, setLast] = useState<{ reported: Scene | null; at: number } | null>(null)
  const material = materials(scene, pick)
  const { rows, gaps, memoryPeriod, matches } = material
  const range = memoryRange(scene)
  const collectionName = (choice: Extract<Selection, { collection: true }>) => choice.matches
    ? `검색 결과 ${choice.matches.length}건`
    : range === 'current' ? '현재 공유 기억 전체' : `최근 ${PERIOD_WORDS[range]} 변경 전체`
  const { moved, fresh, origin } = checkTarget(scene, target, requested, rows)
  const rebind = fresh[0] && (moved || fresh[0].key !== rows[0]?.key)
  const checkingMemory = lastRead && (!pick || pick.place === 'memory')
  const ready = !lost && !checkingMemory && !moved && rows.length > 0
  const settling = PLACES_IN_ORDER.some(place => ['loading', 'stale'].includes(scene[place].state))
  const canFollow = connected && ready && !settling && visible
  const pending = automatic && canFollow && !loading && (!last?.reported || !sameScene(last.reported, scene))
  const question = words.trim()
  const blank = !question
  const tooLong = !!limits && exceedsQuestionLimit(question, limits.questionChars)
  const currentMemory = (!pick || pick.place === 'memory') && scene.memory.memoryScope === 'current'
  const excerpt = limits ? `각각 최대 ${limits.excerptChars}자까지 발췌합니다. ` : '서버에서 발췌합니다. '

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
    setLast({ reported: null, at: started })
    setProblem(null)
    setProgress(null)
    void run(async (signal, wanted) => {
      const result = await narrate(material, `${theme} · ${speaker}`, mode, question, signal,
        next => { if (wanted()) setProgress(next) })
      if (!wanted()) return
      if (result.ok) {
        if (question && draft && target?.pick.place === 'memory') {
          // The response may arrive after the next question was started.
          compose(current => current === draft ? { ...current, answered: true } : current)
        }
        const catalog = pick ? null : scene
        setLast({ reported: question === null ? catalog : null, at: started })
        setEdition({ story: result.value, count: rows.length, matches, gaps, mode, started, question, memoryPeriod })
      } else {
        setAutomatic(false)
        if (result.error.status === 413) setProblem(rows.length === 1
          ? '이 기록과 질문이 전송 한도를 넘습니다. 질문을 줄이거나 더 짧은 기록을 골라 주세요.'
          : '자료가 너무 큽니다. 기록을 하나 고르거나 더 짧은 질문을 보내 주세요.')
        else if (result.error.status === 400) setProblem('질문이나 기록의 형식을 확인할 수 없습니다. 화면을 새로고침하고 다시 선택해 주세요.')
        else if (result.error.kind === 'conflict_cas' || result.error.kind === 'decode') setProblem(result.error.message)
        else setProblem('해설을 받지 못했습니다. 기록과 원문은 계속 볼 수 있습니다.')
      }
    })
  }

  // At most one in flight and one pending edition. The timer reads the
  // latest scene even when many changes arrived during the previous call.
  const follow = useEffectEvent(() => {
    if (pending && !document.hidden) ask(null)
  })
  // Suspense can hide this view before unmounting it. Retire its timer as
  // soon as the drawing leaves the screen.
  useLayoutEffect(() => {
    if (!pending) return
    const delay = last ? Math.max(0, last.at + MINUTE - Date.now()) : 0
    const timer = window.setTimeout(follow, delay)
    return () => window.clearTimeout(timer)
  }, [pending, last])

  function stop() {
    setAutomatic(false)
    drop()
  }
  const questionRef = useRef<HTMLTextAreaElement>(null)

  const turns = edition && reportTurns(scene, edition.story.selected)
  const checking = pick && (scene[pick.place].state === 'loading' || scene[pick.place].state === 'stale')

  return html`<section ref=${anchor} tabIndex=${-1} className="wl-guide" aria-label="세계 해설">
    <div className="wl-flex">
      <h2>AI 해설 · ${speaker}</h2>
      ${!pick && mode === 'observe' && html`<button type="button" className="btn-ghost btn-sm"
        aria-pressed=${automatic} disabled=${!automatic && (!canFollow || loading)}
        onClick=${() => automatic ? stop() : setAutomatic(true)}>
        ${automatic ? '실시간 해설 끄기' : '실시간 해설 켜기'}
      </button>`}
    </div>
    <form onSubmit=${(event: SubmitEvent<HTMLFormElement>) => {
      event.preventDefault()
      if (loading || !ready || tooLong || (blank && mode === 'imagine')) return
      setAutomatic(false)
      setEdition(null)
      ask(question || null)
    }}>
      <div className="wl-flex">
        <label htmlFor="wl-question">${pick?.collection ? collectionName(pick) : pick ? PLACES[pick.place] : '세계 전체'}에 관해</label>
        <label className="wl-imagine"><input type="checkbox" checked=${mode === 'imagine'} disabled=${loading}
          onChange=${(event: ChangeEvent<HTMLInputElement>) => {
            setAutomatic(false)
            const next = event.currentTarget.checked ? 'imagine' : 'observe'
            setMode(next)
            if (draft) compose({ ...draft, mode: next, answered: false })
            setEdition(null)
            setProblem(null)
          }} /> 가정해 보기</label>
      </div>
      ${checkingMemory ? html`<small className="wl-subject" id="wl-subject">${lastRead.failed
        ? '갱신하지 못했습니다. 다시 읽은 뒤 질문할 수 있습니다.'
        : '새 기억을 확인한 뒤 질문할 수 있습니다.'}</small>`
        : checking ? html`<small className="wl-subject" id="wl-subject">질문할 기록을 다시 확인하고 있습니다.</small>`
        : moved ? html`<small className="wl-subject wl-warning" id="wl-subject" role="status">
        ${origin ? `${origin.label}에 쓰던 질문입니다. 읽는 기록과 질문 대상이 다릅니다.`
          : pick?.collection ? '작성할 때와 기억 목록이나 조회 범위가 달라졌습니다. 대상을 확인해야 보낼 수 있습니다.'
            : '작성 중인 질문의 기록이 달라졌거나 지금 확인되지 않습니다. 대상을 확인해야 보낼 수 있습니다.'}
      </small>` : matches !== undefined && rows.length > 0 ? html`<small className="wl-subject" id="wl-subject">
        ${resultScope(matches, rows.length)}을 대상으로 합니다. 검색어와 내 표시 내용은 보내지 않습니다.
      </small>` : pick?.collection && rows.length > 0 ? html`<small className="wl-subject" id="wl-subject">
        기억 ${rows.length}건에서 질문에 맞는 근거를 찾습니다. 다른 장소의 기록은 보내지 않습니다.
      </small>` : pick && !rows[0] ? html`<small className="wl-subject" id="wl-subject">
        해설할 수 있는 기록이 없습니다. 목록에서 다른 기록을 선택하세요.
      </small>` : pick && rows[0] && html`<small className="wl-subject" id="wl-subject">
        ${target && '질문 대상 고정 · '}${rows[0].title} · ${rows[0].line}${pick.compareTo && rows[1] && ` → ${rows[1].title} · ${rows[1].line}`}
      </small>`}
      <textarea ref=${questionRef} id="wl-question" aria-describedby=${pick ? 'wl-subject' : undefined}
        rows="2" value=${words} readOnly=${pick && !rows[0] && !words}
        aria-invalid=${tooLong ? true : undefined} aria-errormessage=${tooLong ? 'wl-question-limit' : undefined}
        placeholder=${mode === 'imagine' ? '이 규칙이 바뀐다면 어떤 일이 생길까?'
          : pick?.compareTo ? '그 뒤로 어떻게 달라졌어?' : '여기서 지금 무슨 일이 일어나고 있어?'}
        onChange=${(event: ChangeEvent<HTMLTextAreaElement>) => {
          const value = event.currentTarget.value
          compose({ words: value, mode, target: value.trim() ? target ?? bind(scene, pick, rows) : null })
        }} />
      ${limits && tooLong && html`<small role="alert" className="wl-warning" id="wl-question-limit">
        질문을 ${limits.questionChars}자 이내로 줄여 주세요. 입력한 내용은 그대로 두었습니다.
      </small>`}
      <div className="wl-flex">
        ${!moved && html`<${Preview} rows=${rows} pick=${pick} matches=${matches}
          excerpt=${excerpt} currentMemory=${currentMemory} />`}
        <button type="submit" className="btn-primary" disabled=${!ready || loading || tooLong || (blank && mode === 'imagine')} aria-busy=${loading}>
          ${mode === 'imagine' ? '가상 장면 보기' : !blank ? '물어보기' : pick?.compareTo ? '변화 해설' : '지금 해설'}
        </button>
      </div>
      ${!checkingMemory && origin && returnTo && html`<button type="button" className="btn-ghost btn-sm"
        onClick=${() => returnTo(origin.pick)}>원래 기록으로</button>`}
      ${!checkingMemory && rebind && fresh[0] && html`<button type="button" className="btn-ghost btn-sm wl-retarget"
          disabled=${loading || lost} onClick=${() => {
            const next = bind(scene, requested, fresh)
            if (next?.pick.place === 'memory' && next.pick.key !== requested?.key) returnTo?.(next.pick)
            compose({ words, mode, target: next })
            setEdition(null)
            setProblem(null)
          }}>질문 대상 변경 · ${requested?.collection ? collectionName(requested) : `${fresh[0].title} · ${fresh[0].line}`}</button>`}
      <${Scope} gaps=${gaps} />
    </form>
    <small>${limits && `질문은 ${limits.questionChars}자까지 보낼 수 있습니다. `}
      ${currentMemory && '모델은 현재 기억과 출처 분류를 함께 읽습니다. '}
      ${!pick && '실시간 해설은 변경 시 분당 최대 한 번 요청합니다. '}
      질문과 자료가 외부 모델에 전송될 수 있고 여러 번의 호출로 비용이 발생할 수 있습니다.</small>
    ${automatic && !canFollow && html`<p role="status">새 기록을 확인할 때까지 자동 해설을 쉽니다.</p>`}
    <div aria-live="polite">
      ${edition && (turns === null
        ? html`<p>발췌한 기록이 달라졌거나 확인되지 않아 이전 해설을 숨겼습니다.</p>`
        : html`
          ${turns.ended.size > 0 && html`<p>해설에 사용한 턴 중 관측 이후 끝난 턴이 있습니다.</p>`}
          <${Report} edition=${edition} point=${point} turns=${turns} scene=${scene} lost=${lost} />
        `)}
      ${problem && html`<p className="wl-warning" role="alert">${problem}</p>`}
    </div>
    ${loading && html`<div className="wl-observing">
      <div role="status" aria-label="해설 진행 상황" aria-atomic="true"
        data-stage=${progress?.stage} data-activity=${progress?.activity}>
        ${progress ? html`
          <strong>${stageWords[progress.stage]}</strong>
          <span>${activityWords[progress.activity]}</span>
        ` : '해설을 요청했습니다.'}
      </div>
      <button type="button" className="btn-ghost btn-sm" onClick=${() => {
        stop()
        queueMicrotask(() => {
          if (questionRef.current?.isConnected) questionRef.current.focus()
        })
      }}>중단</button>
      <small>중단해도 이미 보낸 요청은 과금될 수 있습니다. 서버가 연결 종료를 확인할 때까지 후속 호출이 시작될 수 있습니다.</small>
    </div>`}
  </section>`
}
