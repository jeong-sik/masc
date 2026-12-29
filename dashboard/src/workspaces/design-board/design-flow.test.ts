import { act, cleanup, renderHook, waitFor } from '@testing-library/react'
import { afterEach, expect, it, vi } from 'vitest'
import { ok } from '../../lib/result'
import { aDraft } from '../../test-support/design-worker'
import { FLOW_FORMAT, readFlowFile, type FlowFile, type FlowStep } from './design-flow'
import { onPage, press } from './design-flow-controls'
import { useFlowLibrary } from './design-flow-library'
import { useFlowPlayer } from './design-flow-player'
import { openLine, type Post } from './design-line'
import type { Design } from './design-store'

const page = 'a'.repeat(64)
const target = { kind: 'id', id: 'score' } as const
const open: FlowStep = { kind: 'open', target, label: '쿼터별 점수', comment: '4쿼터를 더 선명하게' }
const go: FlowStep = { kind: 'go', target: { kind: 'control', index: 1, page }, label: '경기 정보 복사', to: 2, motion: 'slide' }
const flow = { format: FLOW_FORMAT, name: '경기 결과 공유', design: 'wkbl', draft: 1, frame: '390', steps: [open, go] } as const
const shared: FlowFile = { flow, revision: 2 }

afterEach(() => {
  cleanup()
  vi.useRealTimers()
  vi.restoreAllMocks()
})

/** Happy DOM has no layout. Give each element a distinct clickable box.
 * The browser scenario uses the actual layout, iframe sandbox and input. */
function fixture() {
  const doc = document.implementation.createHTMLDocument()
  doc.body.innerHTML = `<details><summary id="score" aria-label="쿼터별 점수">분기</summary>18 · 12 · 21 · 19</details>
    <a href="https://example.org/" aria-label="경기 정보 복사">복사</a>
    <input aria-label="홈 경기" type="checkbox"><input type="radio" name="view" checked>
    <input type="radio" name="view" aria-label="원정"><button disabled>준비 중</button>`
  Object.defineProperty(doc, 'defaultView', { value: window })
  const nodes = [...doc.querySelectorAll<HTMLElement>('summary,a,input,button')]
  nodes.forEach((node, i) => {
    node.style.visibility = 'visible'
    node.style.pointerEvents = 'auto'
    node.getBoundingClientRect = () => new DOMRect(0, 40 * i, 120, 40)
  })
  Object.defineProperty(doc, 'elementFromPoint', { value: (_x: number, y: number) => nodes[Math.floor(y / 40)] })
  return { doc, page }
}

it('records the effect of each press and never follows the link or clicks a form', () => {
  const shown = fixture()
  const { doc } = shown
  const clicked = vi.fn()
  doc.addEventListener('click', clicked)
  const events: FlowStep[] = []
  const { result } = renderHook(() => useFlowPlayer(1, events, event => events.push(event)))
  act(() => result.current.ready(shown))
  function select(label: string) {
    const row = onPage(doc, page).find(control => control.label === label)
    if (!row) throw new Error(`No ${label}`)
    act(() => result.current.select(row))
  }
  expect(onPage(doc, page).map(c => c.label)).toEqual(['쿼터별 점수', '경기 정보 복사', '홈 경기', '원정'])
  select('쿼터별 점수')
  expect(doc.querySelector('details')?.open).toBe(true)
  select('쿼터별 점수')
  select('홈 경기')
  expect(doc.querySelector<HTMLInputElement>('input')?.checked).toBe(true)
  select('홈 경기')
  select('원정')
  expect(doc.querySelector<HTMLInputElement>('[aria-label="원정"]')?.checked).toBe(true)
  select('경기 정보 복사')
  act(() => result.current.connect(2, 'slide'))
  expect(result.current.page).toBe(2)
  expect(events.map(s => s.kind)).toEqual(['open', 'close', 'check', 'uncheck', 'check'])
  act(() => result.current.fail('시안 2를 받지 못했습니다.'))
  expect(result.current.cursor).toBe(5)
  expect(result.current.mode).toBe('paused')
  act(() => result.current.ready({ ...fixture(), page: 'b'.repeat(64) }))
  expect(events.at(-1)).toEqual(go)
  expect(result.current.cursor).toBe(6)
  expect(clicked).not.toHaveBeenCalled()
})

it('records and replays a blank id only on the original page after a JSON round trip', () => {
  function unnamed() {
    const shown = fixture()
    const summary = shown.doc.querySelector('summary')
    if (!summary) throw new Error('Expected the summary')
    summary.removeAttribute('aria-label')
    summary.replaceChildren()
    summary.id = '   '
    return shown
  }
  const shown = unnamed()
  const events: FlowStep[] = []
  const { result } = renderHook(() => useFlowPlayer(1, events, event => events.push(event)))
  act(() => result.current.ready(shown))
  const disclosure = onPage(shown.doc, page).find(one => one.action.kind === 'open')
  if (!disclosure) throw new Error('Expected the disclosure')
  act(() => result.current.select(disclosure))
  const file = readFlowFile(JSON.parse(JSON.stringify({ flow: { ...flow, steps: events }, revision: 1 })))
  const { doc } = unnamed()
  const step = file.flow.steps[0]
  expect(step.label.trim()).not.toBe('')
  expect(step.target).toEqual({ kind: 'control', index: 0, page })
  expect(press(doc, 'b'.repeat(64), step).ok).toBe(false)
  expect(doc.querySelector('details')?.open).toBe(false)
  expect(press(doc, page, step).ok).toBe(true)
  expect(doc.querySelector('details')?.open).toBe(true)
})

it('measures only the replayed control, rejecting ambiguous ids and keeping original indexes', () => {
  const { doc } = fixture()
  const summary = doc.querySelector('summary')!
  const link = doc.querySelector('a')!
  const first = vi.spyOn(summary, 'getBoundingClientRect')
  const second = vi.spyOn(link, 'getBoundingClientRect')
  expect(press(doc, page, go).ok).toBe(true)
  expect(first).not.toHaveBeenCalled()
  expect(second).toHaveBeenCalledOnce()
  const duplicate = doc.createElement('span')
  duplicate.id = summary.id
  doc.body.append(duplicate)
  expect(press(doc, page, open).ok).toBe(false)
  expect(doc.querySelector('details')?.open).toBe(false)
  summary.setAttribute('inert', '')
  expect(press(doc, page, go).ok).toBe(true)
  link.setAttribute('inert', '')
  expect(press(doc, page, go).ok).toBe(false)
})

it('starts on the first turn and gives the viewer time between playback steps at the chosen speed', () => {
  vi.useFakeTimers()
  const shown = fixture()
  const { result } = renderHook(() => useFlowPlayer(1, [open, go], vi.fn()))
  act(() => result.current.ready(shown))
  act(() => result.current.setSpeed(2))
  act(() => result.current.play())
  act(() => { vi.advanceTimersByTime(0) })
  expect(result.current.cursor).toBe(1)
  expect(shown.doc.querySelector('details')?.open).toBe(true)
  act(() => { vi.advanceTimersByTime(749) })
  expect(result.current.page).toBe(1)
  act(() => { vi.advanceTimersByTime(1) })
  expect(result.current.page).toBe(2)
  expect(result.current.cursor).toBe(1)
  act(() => result.current.ready(fixture()))
  expect(result.current.ended).toBe(true)
})

it('seeks without a playback delay but cannot skip a broken intermediate step', () => {
  vi.useFakeTimers()
  const shown = fixture()
  const { result } = renderHook(() => useFlowPlayer(1, [open, go, open], vi.fn()))
  act(() => result.current.ready(shown))
  act(() => result.current.seek(3))
  act(() => { vi.advanceTimersByTime(0) })
  expect(result.current.cursor).toBe(1)
  shown.doc.querySelector('a')?.remove()
  act(() => { vi.advanceTimersByTime(0) })
  expect(result.current.page).toBe(1)
  expect(result.current.cursor).toBe(1)
  expect(result.current.mode).toBe('paused')
  expect(result.current.error).toContain('2단계')
})

it('reaches a requested step in order and resumes only after its destination is ready', () => {
  vi.useFakeTimers()
  const shown = fixture()
  const { result } = renderHook(() => useFlowPlayer(1, [open, go, open], vi.fn()))
  act(() => result.current.ready(shown))
  act(() => result.current.setSpeed(2))
  act(() => result.current.play())
  act(() => result.current.seek(1))
  act(() => { vi.advanceTimersByTime(0) })
  expect(shown.doc.querySelector('details')?.open).toBe(true)
  expect(result.current.mode).toBe('paused')
  act(() => result.current.seek(1))
  expect(result.current.loaded).toBe(true)
  act(() => result.current.play())
  act(() => result.current.play())
  act(() => { vi.advanceTimersByTime(3000) })
  expect(result.current.cursor).toBe(1)
  act(() => result.current.seek(2))
  act(() => { vi.advanceTimersByTime(0) })
  expect(result.current.loaded).toBe(false)
  expect(result.current.cursor).toBe(1)
  const second = fixture()
  act(() => result.current.ready(second))
  expect(result.current.cursor).toBe(2)
  expect(result.current.mode).toBe('paused')
  expect(result.current.restoring).toEqual([])
  act(() => result.current.forward())
  expect(second.doc.querySelector('details')?.open).toBe(true)
  act(() => result.current.back(1))
  expect(result.current.page).toBe(1)
  expect(result.current.loaded).toBe(false)
  expect(result.current.restoring).toEqual([open])
})

it('stops at the last successful step on a mismatched state, invisible control or changed page', () => {
  const shown = fixture()
  const { result } = renderHook(() => useFlowPlayer(1, [open, open, go], vi.fn()))
  act(() => result.current.ready(shown))
  act(() => result.current.forward())
  act(() => result.current.forward())
  expect(result.current.error).toContain('2단계')
  expect(result.current.cursor).toBe(1)
  expect(shown.doc.querySelector('details')?.open).toBe(true)
  expect(press(shown.doc, 'b'.repeat(64), go).ok).toBe(false)
  shown.doc.body.style.opacity = '0'
  expect(press(shown.doc, page, go).ok).toBe(false)
  shown.doc.body.style.opacity = '1'
  shown.doc.querySelector('a')?.setAttribute('inert', '')
  expect(press(shown.doc, page, go).ok).toBe(false)
})

it('returns from a failed trip without undoing the last successful interaction', () => {
  const shown = fixture()
  const { result } = renderHook(() => useFlowPlayer(1, [open, go], vi.fn()))
  act(() => result.current.ready(shown))
  act(() => result.current.forward())
  act(() => result.current.forward())
  act(() => result.current.fail('시안 2를 열 수 없습니다.'))
  act(() => result.current.previous())
  expect(result.current.page).toBe(1)
  expect(result.current.cursor).toBe(1)
  expect(result.current.restoring).toEqual([open])
  expect(result.current.pending).toBeUndefined()
})

it('rejects an unknown format, executable instructions, malformed targets and incomplete transitions', () => {
  expect(readFlowFile(JSON.parse(JSON.stringify(shared)))).toEqual(shared)
  for (const bad of [
    { format: 'other' }, { draft: -1 }, { steps: [] }, { steps: [{ ...open, script: 'location.reload()' }] },
    { steps: [{ ...go, target: { kind: 'control', index: -1, page } }] },
    { steps: [{ ...go, target: { kind: 'control', index: 1, page: 'different' } }] },
    { steps: [{ ...go, motion: 'redirect' }] }, { steps: [{ ...go, to: 0 }] },
    { steps: [{ ...open, target: { kind: 'id', id: ' ' } }] },
  ]) expect(() => readFlowFile({ revision: 0, flow: { ...flow, ...bad } })).toThrow()
})

it('imports only flows for this draft, keeps work after a refusal and sends the revision it actually opened', async () => {
  const shots = [{ frame: '390', width: 390, height: 844, picture: page, glance: page }]
  const design: Design = {
    design: 'wkbl', brief: '경기 결과', owner: 'sports', readers: ['design'], rounds: [], releases: [], pins: [],
    drafts: [aDraft(2, shots, { page }), aDraft(1, shots, { page })],
  }
  const posts: object[] = []
  const entry = { name: flow.name, revision: 2 }
  const earlier = { name: flow.name, revision: 1 }
  const latest = { name: flow.name, revision: 3 }
  let updated = false
  let interrupt = false
  const line = openLine(async action => {
    posts.push(action)
    if (action.kind === 'save_flow') return ok({ status: 'failed_before_effect', result: { message: '3판이 있습니다.' } })
    if (action.kind === 'flow') return ok({ status: 'confirmed', result: shared })
    if (action.before === 7 && interrupt) return null
    const result = action.before === 7 ? { entries: [earlier] } : { entries: updated ? [latest, entry] : [entry], next_before: 7 }
    return ok({ status: 'confirmed', result })
  })
  const { result } = renderHook(() => useFlowLibrary(line, design, 1))
  await waitFor(() => expect(result.current.entries).toEqual([entry, earlier]))
  await act(() => result.current.open(entry))
  expect(result.current.selection.loaded).toEqual(shared)
  updated = true
  interrupt = true
  act(() => result.current.reload())
  await waitFor(() => expect(result.current.indexError).not.toBe(''))
  expect(result.current.entries).toEqual([entry, earlier])
  expect(result.current.selection.loaded).toEqual(shared)
  interrupt = false
  act(() => result.current.reload())
  await waitFor(() => expect(result.current.entries).toEqual([latest, entry, earlier]))
  expect(result.current.indexError).toBe('')
  expect(result.current.selection.loaded).toEqual(shared)
  const file = (value: unknown) => new File([JSON.stringify(value)], 'flow.json', { type: 'application/json' })
  for (const bad of [{ design: 'elsewhere' }, { draft: 2 }, { frame: '960' }, { steps: [{ ...go, to: 7 }] }, { steps: [] }]) {
    await act(() => result.current.open(file({ revision: 1, flow: { ...flow, ...bad } })))
    expect(result.current.problem).not.toBe('')
    expect(result.current.selection.loaded).toEqual(shared)
  }
  await act(() => result.current.open(file(shared)))
  expect(result.current.selection.imported).toBe(true)
  expect(posts.filter(p => 'flow' in p)).toHaveLength(0)
  const saved = vi.fn()
  await act(() => result.current.save(shared, saved))
  expect(posts).toContainEqual({ kind: 'save_flow', previous: 2, flow })
  expect(saved).not.toHaveBeenCalled()
  expect(result.current.problem).toContain('3판')
  expect(result.current.selection.loaded).toEqual(shared)
})

it('drops a pending flow open when the draft changes so the new draft is not overwritten', async () => {
  const shots = [{ frame: '390', width: 390, height: 844, picture: page, glance: page }]
  const design: Design = {
    design: 'wkbl', brief: '경기 결과', owner: 'sports', readers: ['design'], rounds: [], releases: [], pins: [],
    drafts: [aDraft(2, shots, { page }), aDraft(1, shots, { page })],
  }
  const entry = { name: flow.name, revision: 2 }
  let resolveFlow!: (value: Awaited<ReturnType<Post>>) => void
  const line = openLine(async action => {
    if (action.kind === 'flow') {
      return new Promise(resolve => { resolveFlow = resolve })
    }
    return ok({ status: 'confirmed', result: { entries: action.draft === 1 ? [entry] : [] } })
  })

  const { result, rerender } = renderHook(
    ({ draft }) => useFlowLibrary(line, design, draft),
    { initialProps: { draft: 1 } },
  )
  await waitFor(() => expect(result.current.entries).toEqual([entry]))

  let pendingOpen!: Promise<void>
  act(() => { pendingOpen = result.current.open(entry) })
  expect(result.current.busy).toBe(true)

  rerender({ draft: 2 })
  await waitFor(() => expect(result.current.busy).toBe(false))

  await act(async () => {
    resolveFlow(ok({ status: 'confirmed', result: shared }))
    await pendingOpen
  })
  expect(result.current.selection.loaded).toBeUndefined()
  expect(result.current.problem).toBe('')
  expect(result.current.busy).toBe(false)
})
