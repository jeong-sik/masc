import { useEffect, useLayoutEffect, useMemo, useRef, useState, type RefObject } from 'react'
import { ChevronLeft, ChevronRight, Pause, Play, X } from 'lucide-react'
import { html } from '../../lib/html'
import { newestFirst, rowKeeper, type TimelineRow } from './connector-timeline-model'
import { eventStatus } from './connector-timeline-event'

// Playback only follows dated rows already shown in this view. Keep identities,
// never results or decisions, and stop if a refresh replaces a step.
interface Playback {
  scope: object
  steps: readonly { id: string; time: number }[]
  index: number
  running: boolean
}

const intervalMs = 2450
const clock = new Intl.DateTimeFormat('ko-KR', { hour: '2-digit', minute: '2-digit', second: '2-digit', hourCycle: 'h23' })
const fullTime = new Intl.DateTimeFormat('ko-KR', { dateStyle: 'medium', timeStyle: 'long' })

export function useTimelinePlayback(rows: readonly TimelineRow[], scope: object | null,
  scroll: RefObject<HTMLDivElement | null>, names?: ReadonlyMap<string, string>) {
  const [play, setPlay] = useState<Playback | null>(null)
  const button = useRef<HTMLButtonElement>(null)
  const dated = useMemo(() => scope ? rows.filter(row => row.instant).sort((a, b) => newestFirst(b, a)) : [], [rows, scope])
  const byId = useMemo(() => new Map(dated.map(row => [row.id, row])), [dated])
  const active = play && play.scope === scope
    && play.steps.every(step => byId.get(step.id)?.instant?.getTime() === step.time) ? play : null
  if (play && !active) setPlay(null)
  const current = active ? byId.get(active.steps[active.index]!.id) : undefined
  const end = () => {
    setPlay(null)
    button.current?.focus({ preventScroll: true })
  }
  const toggle = () => {
    if (active) setPlay({ ...active, running: !active.running })
    else if (scope) setPlay({
      scope, steps: dated.map(row => ({ id: row.id, time: row.instant!.getTime() })), index: 0, running: true,
    })
  }
  useEffect(() => {
    if (!active?.running) return
    const timer = window.setTimeout(() => {
      setPlay(prev => !prev || prev !== active ? prev : prev.index === prev.steps.length - 1
        ? null : { ...prev, index: prev.index + 1 })
    }, intervalMs)
    return () => window.clearTimeout(timer)
  }, [active])

  useLayoutEffect(() => {
    const pane = scroll.current
    const target = pane?.querySelector<HTMLElement>('.ct-row[aria-current="step"]')
    const header = pane?.querySelector('.ct-grid-head')
    const axis = header?.querySelector('.ct-axis')
    if (!target || !header || !axis || !pane) return
    const bounds = target.getBoundingClientRect()
    const lane = target.closest('.ct-cell')?.getBoundingClientRect() ?? bounds
    const left = axis.getBoundingClientRect().right
    if (lane.left < left || lane.right > pane.getBoundingClientRect().right) {
      pane.scrollLeft += lane.left - left
    }
    pane.scrollTop += bounds.top - header.getBoundingClientRect().bottom
  }, [current?.id, scroll])

  if (dated.length < 2) return { current, controls: null }
  const keeper = current && rowKeeper(current)
  const when = current?.instant
  const label = current && [keeper && (names?.get(keeper) ?? keeper), current.connection.providerLabel,
    current.flow === 'decision' ? current.operationLabel ?? current.operation : current.operation, eventStatus(current)]
    .filter(Boolean).join(' · ')
  const action = !active ? '기록 재생' : active.running ? '일시정지' : '계속 재생'
  return { current, controls: html`
    <div className="ct-playback" role="group" aria-label="작업 기록 재생"
      onKeyDown=${(e: KeyboardEvent) => { if (active && e.key === 'Escape') { e.stopPropagation(); end() } }}>
      <button type="button" ref=${button} aria-label=${action} onClick=${toggle}
        title=${active ? action : '표시한 기록을 시간순으로 따라갑니다. 도구는 실행하지 않습니다.'}>
        <${active?.running ? Pause : Play} size=${13} aria-hidden="true" fill="currentColor" />
        ${!active && '기록 재생'}
      </button>
      ${active && when && html`
        <button type="button" aria-label="이전 기록" disabled=${active.index === 0}
          onClick=${() => setPlay({ ...active, running: false, index: active.index - 1 })}><${ChevronLeft} size=${15} /></button>
        <span role="status" aria-atomic="true">
          <strong>${active.running ? '재생 중' : '일시정지'} · ${active.index + 1} / ${active.steps.length}</strong>
          <time className="sr-only" dateTime=${when.toISOString()}>${fullTime.format(when)}</time>
          <time aria-hidden="true" title=${fullTime.format(when)}>${clock.format(when)}</time>
          <bdi title=${label}>${label}</bdi>
        </span>
        <button type="button" aria-label="다음 기록" disabled=${active.index === active.steps.length - 1}
          onClick=${() => setPlay({ ...active, running: false, index: active.index + 1 })}><${ChevronRight} size=${15} /></button>
        <button type="button" aria-label="재생 종료" title="재생 종료" onClick=${end}><${X} size=${15} /></button>
      `}
    </div>` }
}
