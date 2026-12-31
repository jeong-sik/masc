// A word left at a place of a picture reaches the studio once, at that place, and as the word of the person who left it.

import { signal } from '@preact/signals-react'
import { act, cleanup, createEvent, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import answers from '../../api/fixtures/design-studio-answers.json'
import { authSession, resetAuthStateForTests, resourceCache } from '../../core'
import { bumpSessionEpoch } from '../../core/auth'
import { rereadMountedViews } from '../../core/observer'
import { html } from '../../lib/html'
import { designDraftLink, designQuestionLink } from '../../routes/paths'
import { resetRouterForTests } from '../../routes/router'
import { makeSignedInSession } from '../../test-support/auth-session'
import { aDraft, aRound, designStudio, type Between, type KeptDesign } from '../../test-support/design-worker'
import { isLaneAddonsRelayUrl } from '../../test-support/lane-addons-graphql'
import { RoutedScreen } from '../../test-support/routed-screen'
import type { Draft, Shot } from './design-answers'
import { DesignBoard } from './design-board'
import * as pictures from './design-pictures'

const originalFetch = globalThis.fetch
const shot = (n: number): readonly Shot[] =>
  [{ frame: '390', width: 390, height: 900, picture: String(n).repeat(64), glance: String(n).repeat(64) }]

let board: string
let count = 0
let between: Between
let studio: ReturnType<typeof designStudio>
let drafts: Draft[]
let bread: KeptDesign
/** The pages have a size on the screen. */
let drawn: boolean

beforeEach(() => {
  // The board stays open while the page is. Each test has a studio of its own.
  board = `pins-${count += 1}`
  between = () => undefined
  drawn = true
  // A page is drawn at half its size, and its first 100 pixels are scrolled away.
  vi.spyOn(HTMLElement.prototype, 'getBoundingClientRect').mockImplementation(function (this: HTMLElement) {
    if (!drawn) return new DOMRect()
    return this.classList.contains('db-page') ? new DOMRect(100, -100, 195, 450) : new DOMRect(0, 0, 800, 600)
  })
  drafts = [aDraft(4, shot(4)), aDraft(2, shot(2))]
  bread = {
    design: 'slow-bread', brief: '동네 빵집', owner: 'bakery', frames: ['390'],
    drafts, rounds: [aRound('slow-bread', 3, { 2: shot(2), 4: shot(4) }, [4, 2])],
  }
  studio = designStudio({
    designs: [bread],
    installation: board,
    pinTarget: () => ({ on: '느린빵' }),
    between: (path, body) => between(path, body),
  })
  globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = String(input)
    if (isLaneAddonsRelayUrl(url)) return new Response(JSON.stringify(studio.addons()), { headers: { 'Content-Type': 'application/json' } })
    return await studio.fetch(url, init) ?? new Response('{}', { headers: { 'Content-Type': 'application/json' } })
  }) as typeof fetch
  authSession.value = makeSignedInSession()
})

afterEach(() => {
  cleanup()
  localStorage.clear()
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
  resourceCache.clearAll()
  resetRouterForTests()
  resetAuthStateForTests()
  globalThis.fetch = originalFetch
})

const openQuestion = () => {
  resetRouterForTests(designQuestionLink(board, { design: 'slow-bread', round: 3 }))
  return render(html`<${RoutedScreen} screen=${DesignBoard} installationId=${board} />`)
}
const press = async (name: string) => { fireEvent.click(await screen.findByRole('button', { name })) }
const signIn = (accountId: string) => act(async () => { authSession.value = makeSignedInSession({ accountId }); bumpSessionEpoch() })

const sentPins = () => studio.calls.filter(({ kind }) => kind === 'pin')
const kindOf = (body: Record<string, unknown>) => (body.arguments as { action?: { kind: string } } | undefined)?.action?.kind

// The sample heading is at y=28. Our scrolled page puts a pin at y=550.
const elements = answers.elements.elements.map(box => ({ ...box, y: box.y + 510 }))
const [root, title] = elements
const measured = (boxes: readonly unknown[] = elements) => Response.json({ status: 'confirmed', result: { ...answers.elements, elements: boxes } })
const box = () => document.querySelector<HTMLElement>('.db-selection-box:not([data-over])')

function animationFrames() {
  const frames = new Map<number, FrameRequestCallback>()
  let id = 0
  const request = vi.spyOn(globalThis, 'requestAnimationFrame').mockImplementation(fn => { frames.set(++id, fn); return id })
  const cancel = vi.spyOn(globalThis, 'cancelAnimationFrame').mockImplementation(key => { frames.delete(key) })
  return {
    frames,
    step(time: number) {
      const pending = [...frames.values()]
      frames.clear()
      for (const callback of pending) callback(time)
    },
    restore() {
      request.mockRestore()
      cancel.mockRestore()
    },
  }
}

/** What the board asks about the elements of the pictures. */
const readElements = () => {
  const readings: unknown[] = []
  between = async (_, body) => {
    if (kindOf(body) !== 'elements') return undefined
    readings.push(body.arguments)
    return measured()
  }
  return readings
}
const openDraft = () => {
  const readings = readElements()
  resetRouterForTests(designDraftLink(board, bread.design, 4))
  render(html`<${RoutedScreen} screen=${DesignBoard} installationId=${board} />`)
  return readings
}
/** Draft 4 by itself, or as the first choice of a question. Nobody changes a choice by hand: what is drawn away there is proposed. */
const PAGES = {
  draft: { name: '시안 4 시안', open: openDraft },
  question: { name: '1번 시안', open: () => { const readings = readElements(); openQuestion(); return readings } },
}

/** A draft whose picture has arrived before any element measurements. */
const unloadedElements = async (on: keyof typeof PAGES = 'draft') => {
  const open = pictures.openShelf
  const here = signal<pictures.Picture>({ kind: 'here', url: 'blob:bread', points: 780 })
  vi.spyOn(pictures, 'openShelf').mockImplementation((line, decode) => ({ ...open(line, decode), picture: () => here }))
  const { name, open: openPage } = PAGES[on]
  const readings = openPage()
  const page = await screen.findByAltText(name)
  const capture = vi.spyOn(page, 'setPointerCapture').mockImplementation(() => undefined)
  return { page, readings, capture }
}
const openPicture = async (on?: keyof typeof PAGES) => {
  const { page, readings, capture } = await unloadedElements(on)
  fireEvent.pointerEnter(page)
  fireEvent.pointerMove(page, mouse(195, 550))
  await waitFor(() => expect(over()).toBeTruthy())
  return { page, readings, capture }
}
/** The mouse over this place of the page, whose button is down or not. */
const mouse = (x: number, y: number, buttons = 0) =>
  ({ pointerId: 1, pointerType: 'mouse', isPrimary: true, button: 0, buttons, clientX: 100 + x / 2, clientY: y / 2 - 100 })
const over = () => document.querySelector<HTMLElement>('.db-selection-box[data-over]')
const lifted = () => document.querySelector<HTMLElement>('[data-lifted]')
const release = (page: HTMLElement, at: ReturnType<typeof mouse>) => {
  fireEvent.pointerUp(page, at)
  fireEvent(page, new PointerEvent('lostpointercapture', { bubbles: true, pointerId: at.pointerId }))
  fireEvent.click(page, at)
}
const proposal = () => screen.findByRole('group', { name: '배치와 부품 제안' })
const position = () => Array.from(screen.getByLabelText('요소 위치와 크기').querySelectorAll('data'), node => Number(node.value))

it('can select a small element by name and keeps its drawing coordinates distinct from the pin and the screen', async () => {
  const { readings } = await unloadedElements()
  expect(readings).toHaveLength(0)
  await press('요소 속성')
  const select = await screen.findByRole('combobox', { name: '시안 4 요소 선택' })
  fireEvent.change(select, { target: { value: title!.mark } })
  await screen.findByRole('button', { name: '느린빵', pressed: true })
  expect(position()).toEqual([title!.x, title!.y])
  expect(sentPins()).toHaveLength(0)
  await press('화면')
  expect(position()).toEqual([root!.x, root!.y])
  await press('느린빵')
  screen.getByRole('button', { name: '배치·부품 제안' }).focus()
  await press('배치·부품 제안')
  const handle = screen.getByRole('button', { name: '선택한 요소 이동' })
  expect(document.activeElement).toBe(handle)
  const cover = () => document.querySelector('.db-move-hole')
  expect(cover()).toBeNull()
  fireEvent.change(screen.getByRole('combobox', { name: '그룹과 겹치는 순서' }), { target: { value: 'front' } })
  expect(screen.getByRole<HTMLButtonElement>('button', { name: '제안 남기기' }).disabled).toBe(false)
  expect(cover()).toBeNull()
  fireEvent.keyDown(handle, { key: 'ArrowRight' })
  expect(position()).toEqual([title!.x + 1, title!.y])
  expect(cover()).toBeTruthy()
  fireEvent.keyDown(handle, { key: 'ArrowLeft' })
  expect(position()).toEqual([title!.x, title!.y])
  expect(cover()).toBeNull()
  fireEvent.keyDown(document.activeElement!, { key: 'ArrowDown', shiftKey: true })
  fireEvent.keyDown(document.activeElement!, { key: 'ArrowLeft' })
  expect(position()).toEqual([title!.x - 1, title!.y + 10])
  expect(cover()).toBeTruthy()
  await press('제안 취소')
  expect(cover()).toBeNull()
  expect(position()).toEqual([title!.x, title!.y])
  expect(readings).toHaveLength(1)
  expect(sentPins()).toHaveLength(0)
  await press('더 크게')
  await waitFor(() => expect(sentPins()).toMatchObject([{ draft: 4, picked: title!.mark, x: 158, y: 559 }]))
})

it('browses multiple element choices before confirming one by keyboard or pointer', async () => {
  const { readings } = await unloadedElements()
  await press('요소 속성')
  const list = () => screen.findByRole<HTMLSelectElement>('combobox', { name: '시안 4 요소 선택' })
  const browse = (select: HTMLSelectElement, mark: string) => {
    fireEvent.keyDown(select, { key: 'ArrowDown' })
    fireEvent.change(select, { target: { value: mark } })
    expect(document.activeElement).toBe(select)
    expect(select.value).toBe(mark)
    expect(box()).toBeNull()
  }
  const select = await list()
  select.focus()
  browse(select, root!.mark)
  browse(select, title!.mark)
  fireEvent.keyDown(select, { key: 'Enter', isComposing: true, keyCode: 229 })
  fireEvent.keyDown(select, { key: 'Enter', repeat: true })
  expect(document.activeElement).toBe(select)
  fireEvent.keyDown(select, { key: 'Enter' })
  await screen.findByRole('button', { name: '느린빵', pressed: true })
  const pin = screen.getByRole('button', { name: /^핀\. / })
  expect(document.activeElement).toBe(pin)
  fireEvent.keyDown(pin, { key: 'Enter', repeat: true })
  expect(document.activeElement).toBe(pin)
  // A new Enter on the pin focuses a preset. Holding it must not send the preset.
  fireEvent.keyDown(pin, { key: 'Enter' })
  const ready = screen.getByRole('button', { name: '더 크게' })
  expect(document.activeElement).toBe(ready)
  expect(fireEvent.keyDown(ready, { key: 'Enter', repeat: true })).toBe(false)
  expect(sentPins()).toHaveLength(0)
  expect(position()).toEqual([title!.x, title!.y])
  await press('그만두기')
  const next = await list()
  next.focus()
  browse(next, root!.mark)
  await press('시안 4 속성 보기')
  expect(position()).toEqual([root!.x, root!.y])
  await press('그만두기')
  const again = await list()
  again.focus()
  browse(again, root!.mark)
  fireEvent.pointerDown(again)
  fireEvent.change(again, { target: { value: title!.mark } })
  expect(position()).toEqual([title!.x, title!.y])
  expect(readings).toHaveLength(1)
  expect(sentPins()).toHaveLength(0)
})

it('lets the reader type a capital letter to find an element and still cancel', async () => {
  await unloadedElements()
  between = async (_, body) => kindOf(body) === 'elements' ? measured([root, { ...title, label: 'Bread' }]) : undefined
  await press('요소 속성')
  const select = await screen.findByRole<HTMLSelectElement>('combobox', { name: '시안 4 요소 선택' })
  select.focus()
  fireEvent.keyDown(select, { key: 'B', shiftKey: true })
  fireEvent.change(select, { target: { value: title!.mark } })
  fireEvent.keyDown(select, { key: 'Enter', shiftKey: true })
  expect(document.activeElement).toBe(select)
  expect(select.value).toBe(title!.mark)
  fireEvent.keyDown(select, { key: 'Escape' })
  expect(document.activeElement).toBe(screen.getByRole('button', { name: '요소 속성' }))
  expect(box()).toBeNull()
  expect(sentPins()).toHaveLength(0)
})

it.each(['hover', 'left', 'escaped'])('uses the last pointer state when the outlines arrive (%s)', async phase => {
  const { page, readings } = await unloadedElements()
  let finish!: (reply: Response) => void
  const answer = new Promise<Response>(resolve => { finish = resolve })
  between = (_, body) => {
    if (kindOf(body) !== 'elements') return undefined
    readings.push(body.arguments)
    return answer
  }
  fireEvent.pointerEnter(page)
  fireEvent.pointerMove(page, mouse(195, 700))
  fireEvent.pointerMove(page, mouse(195, 550))
  if (phase === 'left') fireEvent.pointerLeave(page)
  if (phase === 'escaped') {
    fireEvent.pointerDown(page, mouse(195, 550, 1))
    fireEvent.pointerMove(page, mouse(215, 600, 1))
    fireEvent.keyDown(document.body, { key: 'Escape' })
  }
  await waitFor(() => expect(readings).toHaveLength(1))
  expect(over()).toBeNull()
  await act(async () => finish(measured()))
  if (phase === 'hover') {
    const heading = over()!.style.width
    fireEvent.pointerMove(page, mouse(195, 700))
    expect(over()!.style.width).not.toBe(heading)
  } else {
    expect(over()).toBeNull()
    expect(lifted()).toBeNull()
    expect(box()).toBeNull()
  }
  expect(readings).toHaveLength(1)
  expect(sentPins()).toHaveLength(0)
})

it.each(['held', 'released', 'cancelled', 'dismissed', 'replaced'])('preserves the first press across a slow read (%s)', async phase => {
  const { page } = await unloadedElements('question')
  let finish!: (reply: Response) => void
  const answer = new Promise<Response>(resolve => { finish = resolve })
  let reads = 0
  between = (_, body) => {
    if (kindOf(body) !== 'elements') return undefined
    reads++
    return answer
  }
  fireEvent.pointerEnter(page)
  fireEvent.pointerDown(page, mouse(195, 550, 1))
  fireEvent.pointerMove(page, mouse(215, 600, 1))
  await waitFor(() => expect(reads).toBe(1))
  if (phase !== 'held') release(page, mouse(215, 610))
  if (phase === 'dismissed') fireEvent.keyDown(document.body, { key: 'Escape' })
  if (phase === 'replaced') fireEvent.click(page, mouse(210, 700))
  const note = phase === 'released' || phase === 'cancelled'
    ? screen.getByRole<HTMLTextAreaElement>('textbox', { name: '직접 쓰기' })
    : null
  if (note) {
    note.focus()
    fireEvent.input(note, { target: { value: '작성 중인 메모' } })
    note.setSelectionRange(2, 2)
    fireEvent.keyDown(note, { key: 'Enter' })
    expect(screen.getByRole<HTMLButtonElement>('button', { name: '남기기' }).disabled).toBe(true)
    expect(sentPins()).toHaveLength(0)
    if (phase === 'cancelled') {
      screen.getByRole('button', { name: '이동 취소' }).focus()
      await press('이동 취소')
      expect(document.activeElement).toBe(note)
      expect(note.selectionStart).toBe(2)
      fireEvent.keyDown(note, { key: 'Enter', repeat: true })
      expect(sentPins()).toHaveLength(0)
    } else fireEvent.compositionStart(note)
  }
  await act(async () => finish(measured()))
  if (phase === 'cancelled') {
    await press('요소 속성')
    await screen.findByRole('button', { name: '느린빵', pressed: true })
    expect(document.activeElement).toBe(note)
    expect(screen.queryByRole('button', { name: '선택한 요소 이동' })).toBeNull()
    fireEvent.keyDown(note!, { key: 'Enter', repeat: true })
    expect(sentPins()).toHaveLength(0)
    fireEvent.keyDown(note!, { key: 'Enter' })
    await waitFor(() => expect(sentPins()).toMatchObject([{ draft: 4, x: 195, y: 550, say: '작성 중인 메모' }]))
    expect(reads).toBe(1)
    return
  }
  if (phase === 'held') {
    expect(lifted()).toBeTruthy()
    expect(screen.queryByRole('group', { name: '배치와 부품 제안' })).toBeNull()
    release(page, mouse(215, 610))
  }
  if (phase === 'held' || phase === 'released') {
    await proposal()
    if (note) {
      expect(document.activeElement).toBe(note)
      expect(note.value).toBe('작성 중인 메모')
      expect(note.selectionStart).toBe(2)
      fireEvent.keyDown(note, { key: 'Enter', isComposing: true, keyCode: 229 })
      fireEvent.compositionEnd(note)
    }
    expect(position()).toEqual([title!.x + 20, title!.y + 60])
    expect(sentPins()).toHaveLength(0)
    await press('제안 남기기')
    await waitFor(() => expect(sentPins()).toMatchObject([{ draft: 4, x: 195, y: 550, picked: title!.mark }]))
  } else {
    if (phase === 'replaced') {
      await press('요소 속성')
      expect(position()).toEqual([root!.x, root!.y])
    } else expect(box()).toBeNull()
    expect(screen.queryByRole('button', { name: '선택한 요소 이동' })).toBeNull()
    expect(sentPins()).toHaveLength(0)
  }
  expect(reads).toBe(1)
})

it('takes hold of the element under the pointer as soon as it is pressed, without asking the studio', async () => {
  const { page, readings } = await openPicture()
  const heading = over()!.style.width
  fireEvent.pointerMove(page, mouse(195, 700))
  expect(over()!.style.width).not.toBe(heading)
  fireEvent.pointerDown(page, mouse(195, 550, 1))
  const held = box()
  expect(held?.style.width).toBe(heading)
  expect(over()).toBeNull()
  expect(screen.queryByRole('region', { name: '요소 속성' })).toBeNull()
  release(page, mouse(195, 550))
  expect(screen.getByRole('button', { name: '느린빵', pressed: true })).toBeTruthy()
  // The box that closed at the press stays, and does not close once more.
  expect(box()).toBe(held)
  expect(readings).toHaveLength(1)
})

it('keeps a second tap on the picture from activating the button that appeared there', async () => {
  const { page } = await openPicture()
  const tap = (node: HTMLElement, at: number, dx = 0) => {
    const point = mouse(195, 550)
    const click = createEvent.click(node, { ...point, clientX: point.clientX + dx, detail: 1 })
    Object.defineProperty(click, 'timeStamp', { value: at })
    fireEvent(node, click)
  }
  tap(page, 100)
  const move = await screen.findByRole('button', { name: '배치·부품 제안' })
  const code = screen.getByRole('button', { name: '코드 연결' })
  tap(code, 125)
  expect(screen.queryByRole('dialog')).toBeNull()
  expect(studio.calls.some(call => call.kind === 'element_sources')).toBe(false)
  tap(move, 132, 1)
  expect(screen.queryByRole('group', { name: '배치와 부품 제안' })).toBeNull()
  // The rest of the inspector is already interactive.
  tap(move, 146, 40)
  await proposal()
  await press('제안 취소')
  tap(screen.getByRole('button', { name: '코드 연결' }), 350)
  await screen.findByLabelText('화면 코드')
  expect(studio.calls.filter(call => call.kind === 'element_sources')).toHaveLength(1)
  expect(sentPins()).toHaveLength(0)
})

it('carries an element from where it is pressed, and proposes the move only when it is let go', async () => {
  const { page, readings } = await openPicture('question')
  await press('확대 50%')
  fireEvent.pointerDown(page, mouse(195, 550, 1))
  fireEvent.pointerMove(page, mouse(201, 550, 1))
  expect(lifted()).toBeNull()
  fireEvent.pointerMove(page, mouse(215, 562, 1))
  const piece = lifted()!
  const shift = () => piece.style.translate.split(' ').map(value => parseFloat(value))
  expect(shift()).toEqual([10, 6])
  fireEvent.pointerMove(page, mouse(205, 574, 1))
  expect(lifted()).toBe(piece)
  expect(shift()).toEqual([5, 12])
  expect(screen.queryByRole('group', { name: '이 자리에 남길 말' })).toBeNull()
  // The final position can differ from the last pointer sample.
  release(page, mouse(215, 562))
  expect(piece.isConnected).toBe(false)
  expect(position()).toEqual([title!.x + 20, title!.y + 12])
  expect((await proposal()).textContent).toContain('오른쪽 20px · 아래 12px')
  // Once cancelled, it does not come back with the element.
  await press('제안 취소')
  await press('요소 속성')
  await press('화면')
  await press('느린빵')
  expect(screen.queryByRole('button', { name: '선택한 요소 이동' })).toBeNull()

  // The box around it was chosen by its name, and is taken from anywhere in it. It has twelve pixels to its left.
  await press('화면')
  fireEvent.pointerDown(page, mouse(195, 550, 1))
  fireEvent.pointerMove(page, mouse(155, 550, 1))
  release(page, mouse(155, 550))
  expect((await proposal()).textContent).toContain('「화면」 왼쪽 12px')
  expect(sentPins()).toHaveLength(0)
  await press('제안 남기기')
  await waitFor(() => expect(sentPins()).toMatchObject([{ draft: 4, x: 195, y: 550, picked: root!.mark, say: '「화면」 왼쪽 12px' }]))
  expect(readings).toHaveLength(1)
})

it('tracks a direct drag in the selected element’s coordinates and restores them on cancellation', async () => {
  const { page, readings } = await openPicture()
  fireEvent.pointerDown(page, mouse(195, 550, 1))
  release(page, mouse(195, 550))
  const original = [title!.x, title!.y]
  expect(position()).toEqual(original)
  const note = screen.getByRole<HTMLTextAreaElement>('textbox', { name: '직접 쓰기' })
  fireEvent.input(note, { target: { value: '작성 중인 메모' } })

  fireEvent.pointerDown(page, mouse(195, 550, 1))
  fireEvent.pointerMove(page, mouse(215, 562, 1))
  expect(position()).toEqual([title!.x + 20, title!.y + 12])
  fireEvent.pointerMove(page, mouse(195, 574, 1))
  expect(position()).toEqual([title!.x, title!.y + 24])
  expect(screen.queryByRole('group', { name: '배치와 부품 제안' })).toBeNull()
  fireEvent.keyDown(document.body, { key: 'Escape' })
  expect(position()).toEqual(original)
  release(page, mouse(195, 574))

  // Taking another element does not move this selection until the drop.
  fireEvent.pointerDown(page, mouse(195, 700, 1))
  fireEvent.pointerMove(page, mouse(155, 700, 1))
  expect(lifted()).toBeTruthy()
  expect(position()).toEqual(original)
  fireEvent.pointerCancel(page, mouse(155, 700))
  expect(position()).toEqual(original)

  fireEvent.pointerDown(page, mouse(195, 550, 1))
  fireEvent.pointerMove(page, mouse(215, 562, 1))
  expect(position()).toEqual([title!.x + 20, title!.y + 12])
  fireEvent.pointerCancel(page, mouse(215, 562))
  expect(position()).toEqual(original)
  expect(note.isConnected).toBe(true)
  expect(note.value).toBe('작성 중인 메모')
  expect(readings).toHaveLength(1)
  expect(sentPins()).toHaveLength(0)
})

it('puts an element back on Escape, and leaves nothing where the button goes up', async () => {
  const { page } = await openPicture('question')
  fireEvent.pointerDown(page, mouse(195, 550, 1))
  fireEvent.pointerMove(page, mouse(215, 562, 1))
  fireEvent.keyDown(document.body, { key: 'Escape' })
  expect(lifted()).toBeNull()
  fireEvent.pointerMove(page, mouse(235, 562, 1))
  expect(lifted()).toBeNull()
  release(page, mouse(235, 562))
  // Nor does a press that ends beside the page point at its edge.
  fireEvent.pointerDown(page, mouse(195, 550, 1))
  expect(box()).toBeTruthy()
  fireEvent.pointerUp(page, mouse(-60, 550))
  expect(box()).toBeNull()
  fireEvent.click(page, mouse(-60, 550))
  expect(screen.queryByRole('group', { name: '이 자리에 남길 말' })).toBeNull()
  // The next press is an ordinary one.
  fireEvent.pointerDown(page, mouse(195, 550, 1))
  release(page, mouse(195, 550))
  await press('요소 속성')
  expect(screen.getByRole('button', { name: '느린빵', pressed: true })).toBeTruthy()

  // Let go and taken again, it goes back to where it was let go, and is still proposed.
  fireEvent.pointerDown(page, mouse(195, 550, 1))
  fireEvent.pointerMove(page, mouse(215, 562, 1))
  release(page, mouse(215, 562))
  await proposal()
  // A second direct drag starts on the original drawing. Escape keeps
  // the first proposal, including the coordinates that are already set.
  fireEvent.pointerDown(page, mouse(195, 544, 1))
  fireEvent.pointerMove(page, mouse(175, 544, 1))
  expect(position()).toEqual([title!.x - 20, title!.y])
  fireEvent.keyDown(document.body, { key: 'Escape' })
  release(page, mouse(175, 544))
  expect(position()).toEqual([title!.x + 20, title!.y + 12])
  const piece = screen.getByRole('button', { name: '선택한 요소 이동' })
  piece.setPointerCapture = vi.fn()
  fireEvent.pointerDown(piece, mouse(215, 562, 1))
  fireEvent.pointerMove(piece, mouse(275, 562, 1))
  expect(lifted()).toBe(piece)
  fireEvent.keyDown(piece, { key: 'Escape' })
  expect(lifted()).toBeNull()
  fireEvent.pointerUp(piece, mouse(275, 562))
  expect((await proposal()).textContent).toContain('오른쪽 20px · 아래 12px')
})

it('scrolls on under an element that is held at the edge of the stage, until it is let go or given up', async () => {
  const { page } = await openPicture('question')
  let offset = 0
  const sheet = () => new DOMRect(100, -100 - offset, 195, 450)
  page.getBoundingClientRect = sheet
  const stage = page.closest<HTMLElement>('.db-stage')!
  stage.getBoundingClientRect = () => new DOMRect(0, 0, 415, 225)
  Object.defineProperties(stage, {
    clientWidth: { value: 400 }, clientHeight: { value: 210 }, scrollHeight: { value: 300 },
    scrollTop: { get: () => offset, set: (to: number) => { offset = to } },
    scrollBy: { value: ({ top }: ScrollToOptions) => { offset = Math.min(90, offset + (top ?? 0)) } },
  })
  const first = animationFrames()
  // It is pressed 35px from the edge. Nothing scrolls until the pointer goes on from there.
  fireEvent.pointerDown(page, mouse(195, 550, 1))
  fireEvent.pointerMove(page, mouse(215, 550, 1))
  expect(first.frames.size).toBe(0)
  fireEvent.pointerMove(page, mouse(195, 574, 1))
  for (let i = 0; i <= 6; i++) act(() => first.step(i * 1000 / 60))
  // The pointer is 12px beyond, so 100ms of motion at 360px/s.
  expect(Math.abs(offset - 36)).toBeLessThanOrEqual(1)
  release(page, mouse(195, 574))
  expect(first.frames.size).toBe(0)
  first.restore()
  // It stayed under the pointer. A pixel of the screen is two of the page.
  const place = () => `아래 ${24 + 2 * offset}px`
  const moved = place()
  expect((await proposal()).textContent).toContain(moved)

  // The handle does the same, and Escape ends the scrolling with the move.
  const piece = screen.getByRole('button', { name: '선택한 요소 이동' })
  piece.setPointerCapture = vi.fn()
  piece.parentElement!.getBoundingClientRect = sheet
  const before = offset
  const second = animationFrames()
  fireEvent.pointerDown(piece, mouse(195, 500, 1))
  // A wheel can scroll the page away from under it, too. It comes along, there and back.
  for (const top of [before + 5, before]) {
    offset = top
    fireEvent.scroll(stage)
    expect((await proposal()).textContent).toContain(place())
  }
  fireEvent.pointerMove(piece, mouse(195, 564, 1))
  for (let i = 0; i <= 6; i++) act(() => second.step(i * 1000 / 60))
  expect(Math.abs(offset - before - 36)).toBeLessThanOrEqual(1)
  expect((await proposal()).textContent).not.toContain(moved)
  fireEvent.keyDown(piece, { key: 'Escape' })
  expect(second.frames.size).toBe(0)
  second.restore()
  expect((await proposal()).textContent).toContain(moved)
})

it('leaves the page to a finger that scrolls, and points where it taps', async () => {
  const { page, capture } = await openPicture()
  const finger = (x: number, y: number) => ({ ...mouse(x, y, 1), pointerType: 'touch' })
  fireEvent.pointerDown(page, finger(195, 550))
  fireEvent.pointerMove(page, finger(195, 620))
  expect(lifted()).toBeNull()
  expect(capture).not.toHaveBeenCalled()
  // A mouse gave up what it carried, and its button went up elsewhere.
  fireEvent.pointerDown(page, mouse(195, 550, 1))
  fireEvent.pointerMove(page, mouse(215, 562, 1))
  fireEvent.keyDown(document.body, { key: 'Escape' })
  fireEvent.pointerDown(page, finger(195, 550))
  fireEvent.click(page, finger(195, 550))
  expect(screen.getByRole('button', { name: '느린빵', pressed: true })).toBeTruthy()
})

it('keeps private code addresses on the selected measured element, separate from notes and parents', async () => {
  openDraft()
  await press('그림에 말 남기기')
  const note = await screen.findByLabelText<HTMLTextAreaElement>('직접 쓰기')
  fireEvent.input(note, { target: { value: '제목을 줄여 주세요' } })
  await screen.findByRole('button', { name: '코드 연결' })
  expect(studio.calls.some(c => c.kind === 'element_sources')).toBe(false)
  const open = async () => {
    await press('코드 연결')
    return screen.findByLabelText<HTMLInputElement>('화면 코드')
  }
  const field = await open()
  const view = 'https://example.org/bread.tsx#L17'
  const behavior = 'https://example.org/menu.ts#L8'
  const writes = () => studio.calls.filter(c => c.kind === 'set_element_sources')
  for (const value of ['javascript:alert(1)', 'https://private@example.org/a']) {
    fireEvent.input(field, { target: { value } })
    expect(screen.getByRole<HTMLButtonElement>('button', { name: '연결 저장' }).disabled).toBe(true)
  }
  fireEvent.input(field, { target: { value: view } })
  fireEvent.input(screen.getByLabelText('동작 코드'), { target: { value: behavior } })
  expect(writes()).toEqual([])
  await press('연결 저장')
  const saved = await screen.findByRole('link', { name: /화면 코드 열기/ })
  expect(saved.getAttribute('href')).toBe(view)
  expect(saved.getAttribute('rel')).toBe('noopener noreferrer')
  expect(writes()).toMatchObject([{
    design: bread.design, draft: 4, mark: 'e2', picture: shot(4)[0]!.picture, frame: '390',
    revision: 0, next: { view, behavior },
  }])
  fireEvent.keyDown(field, { key: 'Escape' })
  expect(screen.queryByRole('dialog')).toBeNull()
  expect(note.value).toBe('제목을 줄여 주세요')
  await press('화면')
  expect((await open()).value).toBe('')
  await press('닫기')
  await press('느린빵')
  expect((await open()).value).toBe(view)
  expect(screen.getByLabelText<HTMLInputElement>('동작 코드').value).toBe(behavior)
  await press('모두 비우기')
  expect(writes()).toHaveLength(1)
  await press('연결 해제')
  await screen.findByText('연결을 해제했습니다.')
  expect(writes()[1]).toMatchObject({ mark: 'e2', revision: 1, next: {} })
  fireEvent.input(screen.getByLabelText('동작 코드'), { target: { value: behavior } })
  await press('연결 저장')
  await screen.findByRole('link', { name: /동작 코드 열기/ })
  expect(writes()[2]).toMatchObject({ mark: 'e2', revision: 2, next: { behavior } })
  expect(sentPins()).toEqual([])
  expect(drafts[0]!.implementation).toBeUndefined()
  expect(vi.mocked(globalThis.fetch).mock.calls.some(([url]) => String(url).startsWith('https://example.org/'))).toBe(false)
})

it('does not treat a rejected or unconfirmed source write as a saved address', async () => {
  openDraft()
  await press('그림에 말 남기기')
  await press('코드 연결')
  const attempted = 'https://example.org/attempted'
  const latest = 'https://example.org/newer'
  const entry = await screen.findByLabelText<HTMLInputElement>('화면 코드')
  fireEvent.input(entry, { target: { value: attempted } })
  let writes = 0
  between = async (_, body) => {
    if (kindOf(body) === 'set_element_sources') {
      writes++
      return writes === 1 ? Response.json({ status: 'failed_before_effect', result: { message: '다른 창에서 수정' } })
        : Response.json({ status: 'no_answer' })
    }
    if (kindOf(body) === 'element_sources') return Response.json({ status: 'confirmed', result: { revision: 7, view: latest } })
    return undefined
  }
  await press('연결 저장')
  await screen.findByText(/다른 창에서 수정/)
  expect(entry.value).toBe(attempted)
  await press('연결 저장')
  await screen.findByText(/답을 읽지 못했습니다/)
  expect(screen.queryByRole('link', { name: /화면 코드 열기/ })).toBeNull()
  await press('저장된 주소 다시 읽기')
  expect((await screen.findByLabelText<HTMLInputElement>('화면 코드')).value).toBe(latest)
  expect(writes).toBe(2)
})

it('keeps the unsent text but requires a new position after the same draft is redrawn', async () => {
  const readings = openDraft()
  await press('그림에 말 남기기')
  await screen.findByRole('region', { name: '요소 속성' })
  const entry = screen.getByLabelText('직접 쓰기')
  fireEvent.input(entry, { target: { value: '제목을 줄여 주세요' } })
  await press('배치·부품 제안')
  fireEvent.keyDown(screen.getByRole('button', { name: '선택한 요소 이동' }), { key: 'ArrowDown' })
  expect(screen.getByRole<HTMLButtonElement>('button', { name: '제안 남기기' }).disabled).toBe(false)
  drafts[0] = aDraft(4, shot(5))
  act(rereadMountedViews)
  await screen.findByText(/위치를 다시 골라/)
  expect(screen.queryByRole('region', { name: '요소 속성' })).toBeNull()
  expect(screen.queryByRole('button', { name: '선택한 요소 이동' })).toBeNull()
  expect(box()).toBeNull()
  expect(readings).toHaveLength(1)
  expect(screen.getByRole<HTMLButtonElement>('button', { name: '남기기' }).disabled).toBe(true)
  fireEvent.keyDown(entry, { key: 'Enter' })
  expect(sentPins()).toHaveLength(0)
  await press('그림에 말 남기기')
  await screen.findByRole('region', { name: '요소 속성' })
  await press('남기기')
  await waitFor(() => expect(sentPins()).toMatchObject([{ say: '제목을 줄여 주세요', picture: shot(5)[0]!.picture }]))
  expect(readings).toMatchObject([{ action: { picture: shot(4)[0]!.picture } }, { action: { picture: shot(5)[0]!.picture } }])
})

it('previews a burst of placement moves once, rolls back cancellation and uses the release before the next frame', async () => {
  const readings = openDraft()
  await press('그림에 말 남기기')
  await press('배치·부품 제안')
  const grip = screen.getByRole('button', { name: '선택한 요소 이동' })
  grip.setPointerCapture = vi.fn()
  const bounds = vi.fn(() => new DOMRect(100, -100, 195, 450))
  grip.parentElement!.getBoundingClientRect = bounds
  const start = { pointerId: 1, button: 0, isPrimary: true, clientX: 200, clientY: 160 }
  const { frames, step, restore } = animationFrames()
  fireEvent.pointerDown(grip, start)
  for (let y = 161; y <= 166; y++) fireEvent.pointerMove(grip, { ...start, clientY: y })
  expect(frames.size).toBe(1)
  expect(bounds).toHaveBeenCalledTimes(1)
  act(() => step(16))
  expect(bounds).toHaveBeenCalledTimes(2)
  expect(screen.getByRole('group', { name: '배치와 부품 제안' }).textContent).toContain('아래 12px')
  fireEvent.pointerMove(grip, { ...start, clientY: 167 })
  fireEvent.pointerCancel(grip, start)
  expect(frames.size).toBe(0)
  expect(screen.getByRole<HTMLButtonElement>('button', { name: '제안 남기기' }).disabled).toBe(true)
  fireEvent.pointerDown(grip, start)
  fireEvent.pointerMove(grip, { ...start, clientY: 170 })
  fireEvent.pointerUp(grip, { ...start, clientY: 164 })
  expect(frames.size).toBe(0)
  restore()
  await press('제안 남기기')
  await waitFor(() => expect(sentPins()).toMatchObject([{ x: 195, y: 550, say: expect.stringContaining('아래 8px') }]))
  expect(readings).toHaveLength(1)
})

it('keeps a group move separate from the original pin and discards a cancelled child proposal', async () => {
  const readings = openDraft()
  await press('그림에 말 남기기')
  await press('배치·부품 제안')
  const grip = () => screen.getByRole('button', { name: '선택한 요소 이동' })
  const submit = () => screen.getByRole<HTMLButtonElement>('button', { name: '제안 남기기' })
  expect(submit().disabled).toBe(true)
  fireEvent.keyDown(grip(), { key: 'ArrowDown' })
  expect(submit().disabled).toBe(false)
  fireEvent.keyDown(grip(), { key: 'ArrowUp' })
  expect(submit().disabled).toBe(true)
  fireEvent.click(screen.getByRole('checkbox', { name: '이 부품 재사용' }))
  fireEvent.input(screen.getByLabelText('직접 쓰기'), { target: { value: '여백을 두세요' } })
  await press('제안 취소')
  expect(sentPins()).toHaveLength(0)
  await press('화면')
  await press('배치·부품 제안')
  expect(screen.queryByRole('combobox', { name: '그룹과 겹치는 순서' })).toBeNull()
  expect(submit().disabled).toBe(true)
  // Only twelve drawing pixels of space remain on the right. The bottom is already clipped.
  for (const key of ['ArrowRight', 'ArrowRight', 'ArrowDown']) fireEvent.keyDown(grip(), { key, shiftKey: true })
  fireEvent.click(screen.getByRole('checkbox', { name: '부품으로 만들기' }))
  expect(sentPins()).toHaveLength(0)
  await press('제안 남기기')
  await waitFor(() => expect(sentPins()).toMatchObject([{
    draft: 4, frame: '390', picture: shot(4)[0]!.picture, picked: root!.mark, x: 195, y: 550,
    say: '「화면」 오른쪽 12px · 다시 쓸 수 있는 부품으로 만들기\n여백을 두세요',
  }]))
  expect(readings).toHaveLength(1)
  expect(studio.answers).toHaveLength(0)
})

it('distinguishes an existing part from its containers and requests a change without editing the drawing', async () => {
  const source = drafts[0]
  const group = { mark: 'e3', tag: 'section', label: '메뉴', around: 0, x: 20, y: 530, width: 350, height: 80 }
  between = async (_, body) => (kindOf(body) === 'elements' ? measured([root, group, { ...title, around: 1 }]) : undefined)
  openQuestion()
  await press('그림에 말 남기기')
  await press('배치·부품 제안')
  fireEvent.click(screen.getByRole('checkbox', { name: '이 부품 재사용' }))
  const placement = screen.getByRole('combobox', { name: '그룹과 겹치는 순서' })
  fireEvent.change(placement, { target: { value: 'front' } })
  fireEvent.change(placement, { target: { value: 'lift' } })
  fireEvent.keyDown(screen.getByRole('button', { name: '선택한 요소 이동' }), { key: 'ArrowUp' })
  expect(sentPins()).toHaveLength(0)
  await press('제안 남기기')
  await waitFor(() => expect(sentPins()).toMatchObject([{
    draft: 4, picture: shot(4)[0]!.picture, x: 195, y: 550,
    say: '「화면 › 메뉴 › 느린빵」 위 1px · 그룹 밖으로 꺼내 그 그룹 바로 다음에 배치 · 「shop-title」 부품 재사용',
  }]))
  expect(bread.drafts[0]).toBe(source)
  expect(studio.answers).toHaveLength(0)
})

it.each(['stays', 'scrolls on'])('brings an open word into sight again when its element is known, unless the person %s', async person => {
  bread.pins = [{ draft: 4, frame: '390', x: 195, y: 550, at: 1, on: '느린빵', say: '더 크게', id: 1, picture: shot(4)[0]!.picture }]
  const waiting = new Set<() => void>()
  vi.stubGlobal('ResizeObserver', class {
    readonly tell: () => void
    constructor(tell: () => void) { this.tell = tell }
    observe(target: Element) { if (target.matches('.db-pin')) waiting.add(this.tell) }
    disconnect() { waiting.delete(this.tell) }
  })
  const laidOut = () => act(async () => { for (const tell of [...waiting]) tell() })
  openDraft()
  const pin = await screen.findByRole('button', { name: '남긴 말: 더 크게' }), stage = pin.closest<HTMLElement>('.db-stage')!
  const brought = pin.scrollIntoView = vi.fn()
  let finish!: (reply: Response) => void
  const answer = new Promise<Response>(resolve => { finish = resolve })
  between = (_, body) => (kindOf(body) === 'elements' ? answer : undefined)
  fireEvent.click(pin)
  await screen.findByRole('group', { name: '남긴 말' })
  await laidOut()
  expect(brought).toHaveBeenCalledTimes(1)

  if (person === 'scrolls on') stage.scrollTop = 40
  await act(async () => finish(measured()))
  await screen.findByRole('button', { name: '요소 속성' })
  await laidOut()
  expect(brought).toHaveBeenCalledTimes(person === 'scrolls on' ? 1 : 2)
})

it('never uses a replacement picture to explain a saved or unverified note', async () => {
  const at = { draft: 4, frame: '390', x: 195, y: 550, at: 1, on: '처음 본 제목' }
  bread.pins = [
    { ...at, say: '첫 메모', id: 1, picture: shot(4)[0]!.picture },
    { ...at, say: '위치만', id: 2, x: 100 },
  ]
  const readings = openDraft()
  await press('남긴 말: 첫 메모')
  await screen.findByRole('region', { name: '요소 속성' })
  drafts[0] = aDraft(4, shot(5))
  act(rereadMountedViews)
  await screen.findByText('다른 그림에 남긴 메모입니다.')
  expect(box()).toBeNull()
  await press('그만두기')
  for (const say of ['첫 메모', '위치만']) {
    await press('남긴 말: ' + say)
    expect(screen.getByRole('group', { name: '남긴 말' }).textContent).toContain(say)
    expect(screen.queryByText(/처음 본 제목/)).toBeNull()
    expect(screen.queryByRole('region', { name: '요소 속성' })).toBeNull()
    expect(box()).toBeNull()
    await press('그만두기')
  }
  expect(readings).toHaveLength(1)
  expect(sentPins()).toHaveLength(0)
})

it('reads the picture behind a shuffled choice, highlights its parents and keeps the memo at the original point', async () => {
  const open = pictures.openShelf
  const lookups = vi.fn()
  vi.spyOn(pictures, 'openShelf').mockImplementation((line, decode): pictures.Shelf => {
    const shelf = open(line, decode)
    return {
      ...shelf,
      picture(sha) {
        lookups(sha)
        return shelf.picture(sha)
      },
    }
  })
  const readings: unknown[] = []
  between = async (_, body) => {
    if (kindOf(body) !== 'elements') return undefined
    readings.push(body.arguments)
    return measured()
  }
  openQuestion()
  await press('그림에 말 남기기')
  await press('요소 속성')
  const area = await screen.findByRole('region', { name: '요소 속성' })
  expect(readings).toEqual([{ action: {
    kind: 'elements', design: 'slow-bread', draft: 4, frame: '390', picture: shot(4)[0]!.picture,
  } }])
  expect(sentPins()).toHaveLength(0)
  expect(studio.answers).toHaveLength(0)
  expect(box()?.closest('figure')?.dataset.draft).toBe('4')
  for (const measured of ['system-ui', '28px', '700', '기울임', '#26384D', 'shop-title']) expect(area.textContent).toContain(measured)
  expect(area.textContent).toContain('#FAFAFA')
  expect(area.textContent).toContain('11.46∶1')
  const width = box()?.style.width
  expect(lookups).toHaveBeenCalledWith(shot(4)[0]!.picture)
  lookups.mockClear()
  await press('화면')
  expect(area.textContent).toContain('#FAFAFA')
  expect(area.textContent).not.toContain('system-ui')
  expect(area.textContent).not.toContain('11.46∶1')
  expect(box()?.style.width).not.toBe(width)
  expect(readings).toHaveLength(1)
  expect(sentPins()).toHaveLength(0)
  await press('느린빵')
  expect(lookups).not.toHaveBeenCalled()
  await press('더 크게')
  await press('남긴 말: 더 크게')
  await screen.findByRole('region', { name: '요소 속성' })
  expect(sentPins()).toMatchObject([{ draft: 4, frame: '390', x: 195, y: 550, say: '더 크게' }])
  expect(studio.answers).toHaveLength(0)
})

it('previews a pin locally, abandons a cancelled drag and shows what lies under the final drop', async () => {
  const readings = openDraft()
  await press('그림에 말 남기기')
  await screen.findByRole('region', { name: '요소 속성' })
  const pin = screen.getByRole('button', { name: /핀. 화살표/ })
  const sheet = pin.parentElement!
  let offset = 0
  sheet.getBoundingClientRect = () => new DOMRect(100, -100 - offset, 195, 450)
  const stage = pin.closest<HTMLElement>('.db-stage')!
  let width = 400
  stage.getBoundingClientRect = () => new DOMRect(0, 0, width + 15, 225)
  Object.defineProperties(stage, {
    clientWidth: { get: () => width }, clientHeight: { value: 210 },
    scrollLeft: { value: 99.5 }, scrollWidth: { get: () => width + 100 },
    scrollTop: { get: () => offset }, scrollHeight: { value: 250 },
    scrollBy: { value: ({ top }: ScrollToOptions) => { offset = Math.min(40, offset + (top ?? 0)) } },
  })
  pin.getBoundingClientRect = () => new DOMRect(178, 138, 44, 44)
  const { frames, step, restore } = animationFrames()
  pin.setPointerCapture = vi.fn()
  const start = { pointerId: 7, button: 0, clientX: 200, clientY: 160 }
  fireEvent.pointerDown(pin, start)
  fireEvent.pointerMove(pin, { ...start, clientX: 240 })
  expect(frames.size).toBe(0)
  fireEvent.pointerMove(pin, { ...start, clientY: 200 })
  for (let i = 0; i <= 6; i++) step(i * 1000 / 60)
  const at60Hz = offset
  // The grip is 12px beyond the edge, so 100ms of motion at 360px/s.
  expect(Math.abs(at60Hz - 36)).toBeLessThanOrEqual(1)
  fireEvent.pointerCancel(pin, start)
  expect(frames.size).toBe(0)
  fireEvent.pointerUp(pin, { ...start, clientX: 240 })
  // A pointer far outside the window and a stalled frame must not
  // propel the view all the way to the end.
  offset = 0
  fireEvent.pointerDown(pin, start)
  fireEvent.pointerMove(pin, { ...start, clientY: 500 })
  step(0)
  step(1000)
  expect(Math.abs(offset - 36)).toBeLessThanOrEqual(1)
  fireEvent(pin, new PointerEvent('lostpointercapture', { bubbles: true, pointerId: start.pointerId }))
  expect(frames.size).toBe(0)
  // A fractional horizontal limit mustn't prevent a slow vertical pan
  // that takes more than one frame to accumulate a whole pixel.
  width = 220
  stage.dataset.zoomed = 'true'
  offset = 0
  fireEvent.pointerDown(pin, start)
  fireEvent.pointerMove(pin, { ...start, clientX: 500, clientY: 189 })
  step(0)
  step(20)
  step(40)
  expect(offset).toBe(1)
  fireEvent.pointerMove(pin, { ...start, clientX: 180 })
  step(60)
  expect(frames.size).toBe(0)
  fireEvent.pointerCancel(pin, start)
  width = 400
  delete stage.dataset.zoomed
  offset = 0
  fireEvent.pointerDown(pin, start)
  fireEvent.pointerMove(pin, { ...start, clientY: 180 })
  fireEvent.pointerUp(pin, { ...start, pointerId: 8, clientY: 190 })
  expect(frames.size).toBe(0)
  fireEvent.pointerMove(pin, { ...start, clientY: 200 })
  for (let i = 0; i <= 12; i++) step(i * 1000 / 120)
  expect(Math.abs(offset - at60Hz)).toBeLessThanOrEqual(1)
  step(120)
  step(140)
  expect(offset).toBe(40)
  expect(frames.size).toBe(0)
  restore()
  expect(screen.getByRole('button', { name: '느린빵', pressed: true })).toBeTruthy()
  fireEvent.pointerUp(pin, { ...start, clientX: 205, clientY: 170 })
  await screen.findByRole('button', { name: '화면', pressed: true })
  expect(readings).toHaveLength(1)
  await press('더 크게')
  await waitFor(() => expect(sentPins()).toMatchObject([{ draft: 4, frame: '390', x: 205, y: 650 }]))
})

it('shows what lies at the last spot when the answer comes late, and asks no second time', async () => {
  let finish!: (response: Response) => void
  const readings: unknown[] = []
  between = (_, body) => {
    if (kindOf(body) !== 'elements') return undefined
    readings.push(body.arguments)
    return new Promise<Response>(resolve => { finish = resolve })
  }
  openQuestion()
  await press('그림에 말 남기기')
  await waitFor(() => expect(readings).toHaveLength(1))
  const pin = screen.getByRole('button', { name: /핀. 화살표/ })
  // Down from the heading, and beside all of the page's boxes.
  fireEvent.keyDown(pin, { key: 'ArrowDown', shiftKey: true })
  for (let i = 0; i < 5; i++) fireEvent.keyDown(pin, { key: 'ArrowRight', shiftKey: true })
  await act(async () => finish(measured()))
  await screen.findByText(/측정한 요소가 없습니다/)
  expect(box()).toBeNull()
  fireEvent.keyDown(pin, { key: 'ArrowLeft', shiftKey: true })
  await press('요소 속성')
  await screen.findByRole('button', { name: '화면', pressed: true })
  expect(readings).toHaveLength(1)
  expect(sentPins()).toHaveLength(0)
})

it.each(['gradient', 'picture', '#33445580', undefined])('does not guess contrast on %s', async fill => {
  between = async (_, body) => kindOf(body) !== 'elements' ? undefined
    : measured(fill ? [{ ...root, fill: '#ffffff' }, { ...title, fill }] : [{ ...title, around: undefined }])
  openQuestion()
  await press('그림에 말 남기기')
  await press('요소 속성')
  const area = await screen.findByRole('region', { name: '요소 속성' })
  expect(area.textContent).toContain('확인 불가')
  expect(area.textContent).not.toContain('∶1')
  await press('더 크게')
  await waitFor(() => expect(sentPins()).toHaveLength(1))
})

it('keeps the numbers of an element away from a question until somebody asks, and then also at the next place', async () => {
  const { page } = await openPicture('question')
  fireEvent.click(page, mouse(195, 550))
  await screen.findByRole('button', { name: '더 크게' })
  expect(box()).toBeTruthy()
  expect(screen.queryByRole('region', { name: '요소 속성' })).toBeNull()
  await press('요소 속성')
  expect(position()).toEqual([title!.x, title!.y])
  fireEvent.click(page, mouse(195, 700))
  expect(position()).toEqual([root!.x, root!.y])
  await press('요소 속성')
  expect(screen.queryByRole('region', { name: '요소 속성' })).toBeNull()
  await press('더 크게')
  await waitFor(() => expect(sentPins()).toMatchObject([{ draft: 4, x: 195, y: 700, say: '더 크게' }]))
})

it('keeps comments usable if the exact drawing is no longer measurable', async () => {
  between = async (_, body) => kindOf(body) === 'elements'
    ? Response.json({ status: 'failed_before_effect', result: { code: 'missing', message: '그림이 바뀌었습니다.' } })
    : undefined
  openQuestion()
  await press('그림에 말 남기기')
  await screen.findByText(/그림이 바뀌었습니다/)
  expect(box()).toBeNull()
  expect(screen.queryByRole('button', { name: '배치·부품 제안' })).toBeNull()
  await press('더 작게')
  await waitFor(() => expect(sentPins()).toMatchObject([{ say: '더 작게', draft: 4 }]))
})

it('leaves a word at its place of the page, in the pixels of the page and not of the screen', async () => {
  openQuestion()
  await press('그림에 말 남기기')
  await press('더 크게')

  await screen.findByRole('button', { name: '남긴 말: 더 크게' })
  await waitFor(() => expect(sentPins()).toEqual([
    { kind: 'pin', design: 'slow-bread', draft: 4, frame: '390', picture: shot(4)[0]!.picture, x: 195, y: 550, say: '더 크게' },
  ]))
})

it('puts no pin on a page without a size, and one on it when it has one', async () => {
  drawn = false
  openQuestion()
  await press('그림에 말 남기기')
  expect(screen.queryByRole('button', { name: '더 크게' })).toBeNull()

  drawn = true
  await press('그림에 말 남기기')
  await press('더 크게')
  await waitFor(() => expect(sentPins()).toMatchObject([{ draft: 4, x: 195, y: 550 }]))
})

it('looks whether a word is there before it is sent once more', async () => {
  let lost = false
  between = async (path, body) => {
    if (lost || kindOf(body) !== 'pin') return undefined
    lost = true
    // The studio writes it down, and its answer never arrives.
    await studio.fetch(path, { body: JSON.stringify(body) })
    throw new TypeError('Failed to fetch')
  }
  openQuestion()
  await press('그림에 말 남기기')
  await press('빼 주세요')
  await press('남긴 말: 빼 주세요')
  await screen.findByText(/아직 남기지 못했습니다/)
  await press('다시 보내기')

  await screen.findByText('「느린빵」')
  expect(sentPins()).toHaveLength(1)
})

it('keeps the word that did not get there for the person who left it, and sends it when they are back', async () => {
  const kept = () => Object.keys(localStorage).filter(key => key.startsWith('dashboard:design-pins:'))
  between = (_, body) => (kindOf(body) === 'pin' ? Promise.reject(new TypeError('Failed to fetch')) : undefined)
  await signIn('mina')
  openQuestion()
  await press('그림에 말 남기기')
  await press('답답합니다')
  await press('남긴 말: 답답합니다')
  await screen.findByText(/아직 남기지 못했습니다/)
  expect(kept()).toHaveLength(1)

  between = () => undefined
  await signIn('jun')
  await screen.findByRole('button', { name: '그림에 말 남기기' })
  expect(screen.queryByRole('button', { name: '남긴 말: 답답합니다' })).toBeNull()
  expect(sentPins()).toEqual([])

  await signIn('mina')
  await waitFor(() => expect(sentPins()).toMatchObject([{ draft: 4, x: 195, y: 550, say: '답답합니다' }]))
  await waitFor(() => expect(kept()).toEqual([]))
})

it('retains focus on a surviving pin or stage when removing pins and leaves Cmd+ArrowLeft unhandled on PinInHand', async () => {
  openQuestion()
  await press('그림에 말 남기기')
  await press('더 크게')
  await screen.findByRole('button', { name: '남긴 말: 더 크게' })
  await waitFor(() => expect(sentPins()).toHaveLength(1))

  await press('그림에 말 남기기')
  await press('더 작게')
  await screen.findByRole('button', { name: '남긴 말: 더 작게' })
  await waitFor(() => expect(sentPins()).toHaveLength(2))

  // Remove the first pin: focus lands on the surviving pin instead of dropping to document.body.
  await press('남긴 말: 더 크게')
  const firstRemove = await screen.findByRole('button', { name: '빼기' }) as HTMLButtonElement
  await waitFor(() => expect(firstRemove.disabled).toBe(false))
  firstRemove.focus()
  fireEvent.click(firstRemove)
  await waitFor(() => expect(screen.queryByRole('button', { name: '남긴 말: 더 크게' })).toBeNull())
  const survivingPin = screen.getByRole('button', { name: '남긴 말: 더 작게' })
  expect(document.activeElement).toBe(survivingPin)

  // Remove the last pin: focus lands on .db-stage instead of document.body.
  fireEvent.click(survivingPin)
  const lastRemove = await screen.findByRole('button', { name: '빼기' }) as HTMLButtonElement
  await waitFor(() => expect(lastRemove.disabled).toBe(false))
  lastRemove.focus()
  fireEvent.click(lastRemove)
  await waitFor(() => expect(screen.queryByRole('button', { name: '남긴 말: 더 작게' })).toBeNull())
  expect(document.activeElement).toBe(document.querySelector('.db-stage'))

  // PinInHand ignores Cmd+ArrowLeft (browser navigation) while unmodified ArrowLeft moves the pin by -8px (195 -> 187).
  await press('그림에 말 남기기')
  const pinInHand = await screen.findByRole('button', { name: /핀\. 화살표/ }) as HTMLButtonElement
  const cmdLeft = createEvent.keyDown(pinInHand, { key: 'ArrowLeft', metaKey: true })
  fireEvent(pinInHand, cmdLeft)
  expect(cmdLeft.defaultPrevented).toBe(false)

  const plainLeft = createEvent.keyDown(pinInHand, { key: 'ArrowLeft' })
  fireEvent(pinInHand, plainLeft)
  expect(plainLeft.defaultPrevented).toBe(true)

  await press('이대로 두세요')
  await waitFor(() => expect(sentPins()).toHaveLength(3))
  expect(sentPins()[2]).toMatchObject({ draft: 4, x: 187, y: 550, say: '이대로 두세요' })
})
