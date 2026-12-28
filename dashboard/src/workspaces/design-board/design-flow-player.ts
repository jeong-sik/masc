import { useCallback, useEffect, useState } from 'react'
import { positionAt, type FlowMotion, type FlowStep, sameTarget } from './design-flow'
import { type FlowControl, press } from './design-flow-controls'
import type { FlowDisplay } from './design-flow-preview'

export type Mode = 'recording' | 'playing' | 'paused'

const STEP_DWELL_MS = 1500

interface NextPage {
  readonly step: Extract<FlowStep, { kind: 'go' }>
  readonly recording: boolean
}

/** One key per fresh document, including a return to the same page. The
 * cursor advances through a page change only when the destination opens. */
export function useFlowPlayer(start: number, steps: readonly FlowStep[], append: (step: FlowStep) => void) {
  const [mode, setMode] = useState<Mode>(steps.length ? 'paused' : 'recording')
  const [cursor, setCursor] = useState(0)
  const [visit, setVisit] = useState(0)
  const [display, setDisplay] = useState<FlowDisplay>()
  const [pending, setPending] = useState<NextPage>()
  const [link, setLink] = useState<FlowControl>()
  const [error, setError] = useState('')
  const [speed, setSpeed] = useState(1)
  const [stopAt, setStopAt] = useState<number>()
  const position = positionAt(start, steps, cursor)
  const next = steps[cursor]
  const page = pending ? pending.step.to : position.draft
  const motion = pending ? pending.step.motion : position.motion
  const ended = cursor === steps.length

  function reset(at: number, after: Mode) {
    setStopAt(undefined)
    setMode(after)
    setCursor(at)
    setError('')
    setPending(undefined)
    setLink(undefined)
    setDisplay(undefined)
    setVisit(n => n + 1)
  }

  const fail = useCallback((reason: string) => {
    setMode('paused')
    setError(reason)
  }, [])

  function complete(step: FlowStep, recording: boolean) {
    if (recording) append(step)
    else if (cursor + 1 === steps.length || cursor + 1 === stopAt) setMode('paused')
    setCursor(cursor + 1)
    setError('')
    setLink(undefined)
  }

  function ready(shown: FlowDisplay) {
    setError('')
    setDisplay(shown)
    if (pending) {
      complete(pending.step, pending.recording)
      setPending(undefined)
    }
  }

  function advance(step: FlowStep, recording: boolean) {
    if (!display || pending) return
    const result = press(display.doc, display.page, step)
    if (!result.ok) {
      fail(`${cursor + 1}단계 · ${result.error}`)
      return
    }
    if (step.kind === 'go') {
      setPending({ step, recording })
      setDisplay(undefined)
      setLink(undefined)
      setVisit(n => n + 1)
    } else complete(step, recording)
  }

  function select(control: FlowControl) {
    if (mode === 'recording') {
      if (control.action.kind === 'go') setLink(control)
      else advance({ kind: control.action.kind, label: control.label, target: control.target }, true)
      return
    }
    setMode('paused')
    if (next && sameTarget(control.target, next.target)) advance(next, false)
    else fail(ended ? '다른 순서를 만들려면 새 기록을 시작하세요.' : `다음 동작은 ‘${next?.label}’입니다.`)
  }

  function play() {
    setStopAt(undefined)
    setLink(undefined)
    if (mode === 'playing') setMode('paused')
    else if (ended || error) reset(0, 'playing')
    else setMode('playing')
  }

  // A jump forward has to exercise every intervening control. Otherwise a
  // missing button on one page could look like a successful navigation.
  function seek(at: number) {
    if (at === cursor && display && !error) {
      setMode('paused')
      setLink(undefined)
      setStopAt(undefined)
    } else if (at <= cursor) reset(at, 'paused')
    else {
      setLink(undefined)
      setError('')
      setStopAt(at)
      setMode('playing')
    }
  }

  function forward() {
    setMode('paused')
    if (next) advance(next, false)
  }

  function connect(to: number, motion: FlowMotion) {
    if (link) advance({ kind: 'go', to, motion, label: link.label, target: link.target }, true)
  }

  useEffect(() => {
    if (mode !== 'playing' || !display || !next || pending) return
    const pause = () => { if (document.hidden) setMode('paused') }
    // Leave reading time between playback steps. Start immediately and
    // let a requested jump run one verified step per turn without a dwell.
    const dwellMs = cursor === 0 || stopAt !== undefined ? 0 : STEP_DWELL_MS / speed
    const timer = window.setTimeout(() => advance(next, false), dwellMs)
    document.addEventListener('visibilitychange', pause)
    return () => {
      window.clearTimeout(timer)
      document.removeEventListener('visibilitychange', pause)
    }
  }, [mode, display, next, cursor, speed, pending, stopAt])

  return {
    mode, cursor, visit, page, motion, next, link, error, speed, ended, pending,
    restoring: pending ? [] : steps.slice(position.since, cursor),
    loaded: display !== undefined,
    select, play, forward, connect, ready, fail, setSpeed, seek,
    cancelLink: () => setLink(undefined),
    // An unopened destination did not consume a step. Undo only the trip.
    previous: () => reset(pending ? cursor : Math.max(0, cursor - 1), 'paused'),
    back: (at: number) => reset(at, 'paused'),
    record: () => { setError(''); setMode('recording') },
    pause: () => { setLink(undefined); setMode('paused') },
  }
}
