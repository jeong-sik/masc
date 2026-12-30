// What a person changes in a draft by hand is seen at once and drawn by the studio, and becomes a new draft only when they
// make one of it.

import { signal, type ReadonlySignal } from '@preact/signals-react'
import { act, cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import answers from '../../api/fixtures/design-studio-answers.json'
import { authSession, resetAuthStateForTests, resourceCache } from '../../core'
import { html } from '../../lib/html'
import { designDraftLink, designStoryLink } from '../../routes/paths'
import { currentRoute, navigate, resetRouterForTests } from '../../routes/router'
import { makeSignedInSession } from '../../test-support/auth-session'
import { aDraft, designStudio, type Between } from '../../test-support/design-worker'
import { isLaneAddonsRelayUrl } from '../../test-support/lane-addons-graphql'
import { RoutedScreen } from '../../test-support/routed-screen'
import { readers, type MeasuredElement, type Shot } from './design-answers'
import { DesignBoard } from './design-board'
import type { Changes } from './design-by-hand-changes'
import * as pictures from './design-pictures'

const originalFetch = globalThis.fetch
const sample = readers.elements(answers.elements)
const [page, title] = sample.elements as readonly [MeasuredElement, MeasuredElement]
const shotOf = (frame: string, digit: string): Shot =>
  ({ frame, width: Number(frame), height: 900, picture: digit.repeat(64), glance: digit.repeat(64) })
/** The pictures of draft 4, and the first one of it with changes. */
const [NARROW, WIDE, FIRST_TRY] = ['4', '5', '6'] as const

let board: string
let count = 0
let between: Between
let studio: ReturnType<typeof designStudio>

beforeEach(() => {
  board = `by-hand-${count += 1}`
  between = () => undefined
  // A page is drawn at half its size.
  vi.spyOn(HTMLElement.prototype, 'getBoundingClientRect').mockImplementation(function (this: HTMLElement) {
    return this.matches('.db-page, .db-sheet') ? new DOMRect(100, 100, 195, 450) : new DOMRect(0, 0, 800, 600)
  })
  vi.spyOn(HTMLElement.prototype, 'setPointerCapture').mockImplementation(() => undefined)
  // Every picture is here as soon as somebody asks for it, under an address that begins with its own first digit.
  const open = pictures.openShelf
  const here = new Map<string, ReadonlySignal<pictures.Picture>>()
  vi.spyOn(pictures, 'openShelf').mockImplementation((line, decode) => ({
    ...open(line, decode),
    picture(sha) {
      const known = here.get(sha) ?? signal<pictures.Picture>({ kind: 'here', url: `blob:${sha[0]}`, points: 780 })
      here.set(sha, known)
      return known
    },
  }))
  studio = designStudio({
    designs: [{
      design: 'slow-bread', brief: '동네 빵집', owner: 'bakery', frames: ['390', '1440'], rounds: [],
      drafts: [aDraft(4, [shotOf('390', NARROW), shotOf('1440', WIDE)])],
    }],
    installation: board,
    between: (path, body) => between(path, body),
  })
  globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = String(input)
    if (isLaneAddonsRelayUrl(url)) return Response.json(studio.addons())
    return await studio.fetch(url, init) ?? Response.json({})
  }) as typeof fetch
  authSession.value = makeSignedInSession()
})

afterEach(() => {
  cleanup()
  localStorage.clear()
  vi.restoreAllMocks()
  resourceCache.clearAll()
  resetRouterForTests()
  resetAuthStateForTests()
  globalThis.fetch = originalFetch
})

const done = (result: unknown) => Response.json({ status: 'confirmed', result })
const calls = (kind: string) => studio.calls.filter(call => call.kind === kind)

/** As much of the engine as these tests need: what was moved lies there, and what was given a width has it. */
const changed = (boxes: readonly MeasuredElement[], changes: Changes) => boxes.map(box => changes.reduce((now, change) => {
  if (change.kind !== 'give' || change.mark !== box.mark) return now
  const { moved = { x: 0, y: 0 }, width } = change.given
  return { ...now, x: now.x + moved.x, y: now.y + moved.y, ...(typeof width === 'number' ? { width } : {}) }
}, box))

/** The studio measured these boxes in draft 4, and draws every change. The answer to each question for a page waits for `before`. */
function studioDraws(
  boxes: readonly MeasuredElement[] = sample.elements, before: (turn: number) => Promise<Response | undefined> = async () => undefined,
) {
  const asked: Changes[] = []
  between = async (_, body) => {
    const { action } = body.arguments as { readonly action: Readonly<Record<string, unknown>> }
    if (action.kind === 'elements') return done({ ...sample, elements: boxes })
    if (action.kind !== 'hand_preview') return undefined
    const changes = action.changes as Changes, turn = asked.push(changes)
    const instead = await before(turn)
    return instead ?? done({
      ...sample, elements: changed(boxes, changes), picture: String(Number(FIRST_TRY) + turn - 1).repeat(64), width: 390, height: 900,
    })
  }
  return asked
}
/** Answers one after the other, whenever the test says so. */
function gates() {
  const open: ((instead?: Response) => void)[] = []
  return {
    wait: () => new Promise<Response | undefined>(resolve => { open.push(resolve) }),
    next: (instead?: Response) => act(async () => open.shift()!(instead)),
  }
}

/** Draft 4 is on display, and the studio has told what is in it. */
async function openDraft(frame = '390') {
  resetRouterForTests(designDraftLink(board, 'slow-bread', 4, { frame }))
  render(html`<${RoutedScreen} screen=${DesignBoard} installationId=${board} />`)
  const drawing = await screen.findByAltText('시안 4 시안')
  fireEvent.pointerEnter(drawing)
  fireEvent.pointerMove(drawing, mouse(100, 50))
  await waitFor(() => expect(document.querySelector('.db-selection-box[data-over]')).toBeTruthy())
  return drawing
}
/** The mouse over this place of the page, with its button down or not. */
const mouse = (x: number, y: number, buttons = 0, altKey = false) => ({
  pointerId: 1, pointerType: 'mouse', isPrimary: true, button: 0, buttons, altKey, clientX: 100 + x / 2, clientY: 100 + y / 2,
})
const letGo = (node: Element, at: ReturnType<typeof mouse>) => {
  fireEvent.pointerUp(node, at)
  fireEvent.lostPointerCapture(node, at)
  fireEvent.click(node, at)
}
type At = readonly [number, number]
function drag(node: Element, from: At, to: At, altKey = false) {
  fireEvent.pointerDown(node, mouse(...from, 1))
  fireEvent.pointerMove(node, mouse(...to, 1, altKey))
  letGo(node, mouse(...to, 0, altKey))
}

const press = async (name: string | RegExp) => { fireEvent.click(await screen.findByRole('button', { name })) }
const field = (name: string) => screen.getByRole<HTMLInputElement>('textbox', { name })
const type = (name: string, value: string) => {
  fireEvent.change(field(name), { target: { value } })
  fireEvent.keyDown(field(name), { key: 'Enter' })
}
const undo = (more: { shiftKey?: boolean } = {}) => fireEvent.keyDown(document.body, { code: 'KeyZ', key: 'z', metaKey: true, ...more })
/** The first digit of the picture on display. */
const shown = () => screen.getByAltText<HTMLImageElement>('시안 4 시안').getAttribute('src')?.slice('blob:'.length)
const aside = () => document.querySelector<HTMLElement>('.db-aside')
const given = (mark: string, what: object) => ({ kind: 'give', mark, frame: '390', every: false, given: what })

it('moves an element where it is let go, and makes a new draft of that when the person says so', async () => {
  const gate = gates()
  const asked = studioDraws(undefined, gate.wait)
  const drawing = await openDraft()
  drag(drawing, [100, 50], [120, 62])
  // It lies there at once, before the studio has drawn it.
  expect(aside()).toBeTruthy()
  expect([field('X').value, field('Y').value]).toEqual([String(title.x + 20), String(title.y + 12)])
  expect(shown()).toBe(NARROW)
  await waitFor(() => expect(asked).toEqual([[given('e2', { moved: { x: 20, y: 12 } })]]))
  await gate.next()
  await waitFor(() => expect(shown()).toBe(FIRST_TRY))
  expect(aside()).toBeNull()
  expect([field('X').value, field('Y').value]).toEqual([String(title.x + 20), String(title.y + 12)])
  expect(calls('hand_apply')).toEqual([])

  await press('새 시안으로 만들기')
  await waitFor(() => expect(currentRoute.peek().query).toMatchObject({ draft: '5', compare: '4' }))
  expect(calls('hand_apply')).toMatchObject([{ design: 'slow-bread', draft: 4, changes: asked[0] }])
  expect(calls('pin')).toEqual([])
  // Draft 4 is as it was.
  expect(shown()).toBe(NARROW)
  expect(screen.queryByRole('button', { name: '새 시안으로 만들기' })).toBeNull()
})

it('gives an element what the panel says, and takes that back step by step without drawing a page twice', async () => {
  const asked = studioDraws()
  fireEvent.click(await openDraft(), mouse(100, 50))
  await press('직접 고치기')
  type('폭', '200')
  await waitFor(() => expect(shown()).toBe('6'))
  await press('오른쪽')
  await waitFor(() => expect(shown()).toBe('7'))
  expect(asked).toEqual([[given('e2', { width: 200 })], [given('e2', { width: 200, align: 'end' })]])
  undo()
  await waitFor(() => expect(shown()).toBe('6'))
  undo()
  await waitFor(() => expect(shown()).toBe(NARROW))
  expect(screen.getByRole<HTMLButtonElement>('button', { name: '새 시안으로 만들기' }).disabled).toBe(true)
  undo({ shiftKey: true })
  undo({ shiftKey: true })
  await waitFor(() => expect(shown()).toBe('7'))
  expect(asked).toHaveLength(2)
  // Escape in a field brings back its value, and nothing is given.
  fireEvent.change(field('폭'), { target: { value: '9' } })
  fireEvent.keyDown(field('폭'), { key: 'Escape' })
  expect(field('폭').value).toBe('200')
  expect(asked).toHaveLength(2)
})

it('leaves a person where they went while their draft was made', async () => {
  studioDraws()
  const draws = between, gate = gates()
  between = async (path, body) => {
    const { action } = body.arguments as { readonly action: { readonly kind?: string } }
    if (action.kind === 'hand_apply') await gate.wait()
    return draws(path, body)
  }
  drag(await openDraft(), [100, 50], [120, 62])
  await waitFor(() => expect(shown()).toBe(FIRST_TRY))
  await press('새 시안으로 만들기')
  await screen.findByRole('button', { name: '만드는 중' })
  act(() => { navigate(designStoryLink(board, 'slow-bread')) })
  await gate.next()
  await screen.findByRole('heading', { name: '시안 5' })
  expect(currentRoute.peek().query).not.toHaveProperty('draft')
})

it('asks for nothing larger than what the studio draws', async () => {
  const asked = studioDraws()
  fireEvent.click(await openDraft(), mouse(100, 50))
  await press('직접 고치기')
  type('폭', '900000')
  type('X', '-900000')
  await waitFor(() => expect(asked.at(-1)).toEqual([given('e2', { width: 100_000, moved: { x: -100_000, y: 0 } })]))
})

it('counts from the box around an element when the person chooses that', async () => {
  const asked = studioDraws()
  fireEvent.click(await openDraft(), mouse(100, 50))
  await press('직접 고치기')
  expect([field('X').value, field('Y').value]).toEqual([String(title.x), String(title.y)])
  await press('부모 기준')
  expect([field('X').value, field('Y').value]).toEqual([String(title.x - page.x), String(title.y - page.y)])
  type('X', '0')
  await waitFor(() => expect(asked).toEqual([[given('e2', { moved: { x: page.x - title.x, y: 0 } })]]))
  await waitFor(() => expect(shown()).toBe(FIRST_TRY))
  expect(field('X').value).toBe('0')
  await press('시안 기준')
  expect(field('X').value).toBe(String(page.x))
})

const row = (mark: string, label: string, y: number): MeasuredElement =>
  ({ ...title, mark, label, part: undefined, y, height: 50, room: { width: 'fill', height: 'hug', among: 'column' } })

it('puts an element in its turn among its neighbours, and with Alt only aside', async () => {
  const asked = studioDraws([page, row('e2', '첫째', 40), row('e3', '둘째', 110), row('e4', '셋째', 180)])
  const drawing = await openDraft()
  drag(drawing, [100, 60], [100, 140])
  await waitFor(() => expect(asked).toEqual([[{ kind: 'move', mark: 'e2', where: 'after', of: 'e3' }]]))
  await waitFor(() => expect(shown()).toBe(FIRST_TRY))

  fireEvent.pointerDown(drawing, mouse(100, 200, 1))
  fireEvent.pointerMove(drawing, mouse(100, 130, 1))
  const landing = () => document.querySelector('.db-landing')
  expect(landing()).toBeTruthy()
  // The key alone tells where it would go, under a pointer that rests.
  fireEvent.keyDown(document.body, { key: 'Alt', altKey: true })
  expect(landing()).toBeNull()
  letGo(drawing, mouse(100, 130, 0, true))
  await waitFor(() => expect(asked[1]).toEqual([...asked[0]!, given('e4', { moved: { x: 0, y: -70 } })]))
})

it('asks for one page at a time, with all that was changed until then', async () => {
  const gate = gates()
  const asked = studioDraws(undefined, gate.wait)
  fireEvent.click(await openDraft(), mouse(100, 50))
  await press('직접 고치기')
  const frame = screen.getByRole('button', { name: '선택한 요소 이동' })
  expect(document.activeElement).toBe(frame)
  fireEvent.keyDown(frame, { key: 'ArrowRight' })
  await waitFor(() => expect(asked).toHaveLength(1))
  fireEvent.keyDown(frame, { key: 'ArrowRight' })
  fireEvent.keyDown(frame, { key: 'ArrowDown', shiftKey: true })
  await gate.next()
  // The page with the first step is nearer to what the person has than the one without any.
  await waitFor(() => expect(shown()).toBe('6'))
  await waitFor(() => expect(asked).toEqual([[given('e2', { moved: { x: 1, y: 0 } })], [given('e2', { moved: { x: 2, y: 10 } })]]))
  await gate.next()
  await waitFor(() => expect(shown()).toBe('7'))
  expect(asked).toHaveLength(2)
  // Arrow keys that follow each other at once are one step.
  type('모서리', '4')
  for (let i = 0; i < 3; i++) fireEvent.keyDown(frame, { key: 'ArrowLeft' })
  expect(field('X').value).toBe(String(title.x - 1))
  undo()
  expect(field('X').value).toBe(String(title.x + 2))
  expect(field('모서리').value).toBe('4')
})

it('counts a drop from the page that was under the pointer, and takes hold of things where they are seen', async () => {
  const gate = gates()
  const alone = { width: 'fixed', height: 'fixed', free: true } as const
  const boxes = [page, { ...row('e2', '첫째', 40), room: alone }, { ...row('e3', '둘째', 110), room: alone }]
  const asked = studioDraws(boxes, gate.wait)
  const drawing = await openDraft()
  drag(drawing, [100, 60], [100, 210])
  await waitFor(() => expect(asked).toHaveLength(1))
  // The picture still has only the page there.
  fireEvent.click(drawing, mouse(100, 210))
  expect(screen.getByRole('button', { name: '첫째', pressed: true })).toBeTruthy()

  fireEvent.pointerDown(drawing, mouse(100, 210, 1))
  fireEvent.pointerMove(drawing, mouse(120, 210, 1))
  await gate.next()
  await waitFor(() => expect(screen.queryByText('그리는 중')).toBeNull())
  // The next page is here, and waits until the hand is empty.
  expect(shown()).toBe(NARROW)
  letGo(drawing, mouse(120, 210))
  await waitFor(() => expect(asked).toHaveLength(2))
  expect(asked[1]).toEqual([given('e2', { moved: { x: 20, y: 150 } })])
})

it('stretches an element by its edge, unless Escape takes that back', async () => {
  const asked = studioDraws()
  fireEvent.click(await openDraft(), mouse(100, 50))
  await press('직접 고치기')
  const edge = document.querySelector('.db-stretch[data-edge="right"]')!
  const [right, middle] = [title.x + title.width, title.y + title.height / 2]
  fireEvent.pointerDown(edge, mouse(right, middle, 1))
  fireEvent.pointerMove(edge, mouse(right + 30, middle, 1))
  fireEvent.keyDown(document.body, { key: 'Escape' })
  fireEvent.pointerUp(edge, mouse(right + 30, middle))
  expect(field('폭').value).toBe(String(title.width))
  drag(edge, [right, middle], [right + 20, middle + 40])
  await waitFor(() => expect(asked).toEqual([[given('e2', { width: title.width + 20 })]]))
})

it('says why a page was not drawn, keeps what was changed, and draws it when it is asked again', async () => {
  const say = '지금은 고친 모습을 그리지 못합니다.'
  const asked = studioDraws(undefined, async turn => turn === 1
    ? Response.json({ status: 'failed_before_effect', result: { code: 'unavailable', message: say } }) : undefined)
  drag(await openDraft(), [100, 50], [120, 62])
  await screen.findByText(text => text.includes(say))
  expect(aside()).toBeTruthy()
  await press('다시 그리기')
  await waitFor(() => expect(shown()).toBe('7'))
  expect(asked[1]).toEqual(asked[0])
  expect(screen.queryByText(text => text.includes(say))).toBeNull()
})

it('changes an element on screens like this one alone, when the person says so', async () => {
  const asked = studioDraws()
  fireEvent.click(await openDraft(), mouse(100, 50))
  await press('직접 고치기')
  type('폭', '200')
  await waitFor(() => expect(asked).toHaveLength(1))
  fireEvent.click(screen.getByRole('checkbox', { name: /이 폭에서만/ }))
  type('모서리', '8')
  await waitFor(() => expect(asked.at(-1)).toEqual([{ ...given('e2', { width: 200, radius: 8 }), only: { below: 1440 } }]))
})

it('shows the draft as it is while the person leaves a word about it', async () => {
  studioDraws()
  drag(await openDraft(), [100, 50], [180, 250])
  await waitFor(() => expect(shown()).toBe(FIRST_TRY))
  await press('말 남기기')
  expect(shown()).toBe(NARROW)
  expect(screen.getByRole('button', { name: '느린빵', pressed: true })).toBeTruthy()
  await press('더 크게')
  await waitFor(() => expect(calls('pin')).toMatchObject([{ draft: 4, picture: NARROW.repeat(64), picked: 'e2', say: '더 크게' }]))
  const [{ x, y }] = calls('pin') as [{ x: number; y: number }]
  expect([x >= title.x && x <= title.x + title.width, y >= title.y && y <= title.y + title.height]).toEqual([true, true])
  // The changes are still there.
  await press('직접 고치기')
  expect(shown()).toBe(FIRST_TRY)
})

it.each([['390', true], ['1440', false]] as const)('has the panel beside a page of %s only if that leaves room for it', async (frame, isBeside) => {
  vi.spyOn(HTMLElement.prototype, 'offsetWidth', 'get').mockReturnValue(1232)
  vi.spyOn(HTMLElement.prototype, 'clientWidth', 'get').mockReturnValue(1232)
  studioDraws()
  fireEvent.click(await openDraft(frame), mouse(100, 50))
  await press('직접 고치기')
  const panel = screen.getByRole('group', { name: '요소 고치기' })
  expect(panel.closest('[data-beside]') !== null).toBe(isBeside)
})

it('has a draft of an older studio measured again before it offers what an element can be given', async () => {
  const gate = gates()
  const asked = studioDraws(sample.elements, gate.wait)
  const measure = between
  between = async (path, body) => {
    const { action } = body.arguments as { readonly action: Readonly<Record<string, unknown>> }
    return action.kind === 'elements' ? done({ ...sample, elements: sample.elements.map(box => ({ ...box, room: undefined })) }) : measure(path, body)
  }
  fireEvent.click(await openDraft(), mouse(100, 50))
  await press('직접 고치기')
  expect(screen.queryByRole('textbox', { name: '폭' })).toBeNull()
  await waitFor(() => expect(asked).toEqual([[]]))
  const readings = calls('design').length
  await gate.next()
  await screen.findByRole('textbox', { name: '폭' })
  expect(screen.queryByRole('button', { name: '새 시안으로 만들기' })).toBeNull()
  // The studio has drawn draft 4 itself again for that, and the board reads which pictures it has now.
  await waitFor(() => expect(calls('design').length).toBeGreaterThan(readings))
})
