// @vitest-environment jsdom

import { act, cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { html } from '../../lib/html'
import { chooseChatPicture, openChatPictures } from '../../test-support/chat-pictures'
import { PICTURE_IDS } from '../../lib/picture-names'
import { resetUserPrefs, updateUserPrefs, userPrefs } from '../../lib/user-prefs'
import { chatPictureOf, resolveRoute } from '../../routes/router'
import { makeSignedInSession } from '../../test-support/auth-session'
import { keeperRosterRows } from '../../test-support/keeper-rows'
import { KEEPER_CHAT_INPUT_LABEL } from './keeper-chat-composer'
import { chatPictureChoice } from './keeper-chat-picture'
import { useFollowTail, useTranscriptScroll } from './keeper-chat-scroll'
import { useChatLandmark } from './use-chat-landmark'
import { KeeperChatTab } from './keeper-chat-tab'

const [keeper] = keeperRosterRows([{ name: 'scout', ownership: { kind: 'operator' } }])
if (!keeper) throw new Error('Expected scout in the operator roster')

const usePointer = (kind: 'fine' | 'coarse') =>
  vi.stubGlobal('matchMedia', (query: string) => ({ matches: query === `(pointer: ${kind})` }))

/** Something of the page that holds the focus. The browser tells how the focus came there. */
function holdFocus(tag: 'button' | 'input', isByKeyboard: boolean): HTMLElement {
  const element = document.body.appendChild(document.createElement(tag))
  const { matches } = element
  vi.spyOn(element, 'matches')
    .mockImplementation((selector) => selector === ':focus-visible' ? isByKeyboard : matches.call(element, selector))
  element.focus()
  return element
}

const open = () => render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
const box = () => screen.getByLabelText(KEEPER_CHAT_INPUT_LABEL)

beforeEach(() => {
  bumpSessionEpoch()
  authSession.value = makeSignedInSession({ role: 'admin' })
  usePointer('fine')
  vi.stubGlobal('fetch', vi.fn(async () => Response.json({ messages: [], rows: [], has_more: false, next_cursor: null })))
})

afterEach(() => {
  cleanup()
  resetUserPrefs()
  document.body.replaceChildren()
  resetAuthStateForTests()
  vi.unstubAllGlobals()
})

it('changes only this conversation and respects contrast, the current draft and the dashboard choice', async () => {
  updateUserPrefs({ theme: 'cult', lanesLook: 'dusk' })
  let route = resolveRoute('#/keepers/scout/chat?scope=personal&chatPicture=unknown')
  const navigate = (address: string) => {
    route = resolveRoute(address)
    view.rerender(chat())
  }
  const chat = () => html`<${KeeperChatTab} keeper=${keeper} picture=${chatPictureChoice(keeper.name, route.query, navigate)}
    onInspect=${vi.fn()} onMutated=${vi.fn()} />`
  const view = await act(async () => render(chat()))
  const draft = box() as HTMLTextAreaElement
  const theme = () => draft.closest<HTMLElement>('.kp-chat-main')?.dataset.illustration
  expect(theme()).toBe('cult')
  fireEvent.input(draft, { target: { value: '전송 전 입력' } })
  const { tile, opener } = openChatPictures()
  expect(document.activeElement).toBe(tile(null))
  fireEvent.keyDown(tile(null), { key: 'End' })
  expect(document.activeElement).toBe(tile(PICTURE_IDS.at(-1)!))
  fireEvent.keyDown(document.activeElement!, { key: 'Escape' })
  expect(document.activeElement).toBe(opener)
  expect(route.query.chatPicture).toBe('unknown')
  expect(theme()).toBe('cult')
  for (const picture of PICTURE_IDS) {
    chooseChatPicture(picture)
    expect(document.activeElement).toBe(opener)
    expect(theme()).toBe(picture)
    expect(route.query.scope).toBe('personal')
    expect(route.path).toBe('/keepers/scout/chat')
    expect(box()).toBe(draft)
    expect(draft.value).toBe('전송 전 입력')
  }
  expect(userPrefs.value).toMatchObject({ theme: 'cult', lanesLook: 'dusk' })
  act(() => { updateUserPrefs({ contrast: 'high' }) })
  expect(theme()).toBeUndefined()
  act(() => { updateUserPrefs({ contrast: 'normal', theme: 'lodge' }) })
  expect(theme()).toBe(chatPictureOf(route.query))
  chooseChatPicture(null)
  expect(route.query).toEqual({ scope: 'personal' })
  expect(theme()).toBe('lodge')
  act(() => { updateUserPrefs({ theme: 'dark' }) })
  expect(theme()).toBeUndefined()
})

it('updates open picture choices when records arrive or access changes, without moving or fetching for the reader', async () => {
  let answer!: (response: Response) => void
  const page = new Promise<Response>(resolve => { answer = resolve })
  const requests = vi.fn(async (input: RequestInfo | URL) => {
    const { pathname } = new URL(String(input), window.location.origin)
    return pathname === '/api/v1/keepers/scout/chat/history/page'
      ? page : Response.json({ messages: [], rows: [], operations: [] })
  })
  vi.stubGlobal('fetch', requests)
  const onSelect = vi.fn()
  render(html`<${KeeperChatTab} keeper=${keeper} picture=${{ requested: 'samguk', onSelect }}
    onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
  const { opener, tile, dialog } = openChatPictures()
  const evidence = tile('samguk')
  const available = (el: HTMLElement) => el.querySelector('[data-available=true]') !== null
  expect(document.activeElement).toBe(evidence)
  expect(available(evidence)).toBe(false)
  const message = '내용에만 있는 전송 실패와 도구 실행'
  answer(Response.json({ has_more: false, next_cursor: null,
    messages: [{ id: 'row', ts: 1, role: 'assistant', content: message }] }))
  await waitFor(() => expect(available(evidence)).toBe(true))
  expect(available(tile('ink'))).toBe(true)
  expect(available(tile('lodge'))).toBe(false)
  expect(available(tile('btop'))).toBe(false)
  expect(dialog.textContent).not.toContain(message)
  expect(screen.getByTestId('chat-reply-evidence').closest('article')).toBe(document.querySelector('[data-chat-landmark]'))
  expect(document.activeElement).toBe(evidence)
  act(() => { authSession.value = makeSignedInSession({ role: 'worker' }) })
  await waitFor(() => expect(available(evidence)).toBe(false))
  expect(document.activeElement).toBe(evidence)
  expect(available(tile('ink'))).toBe(true)
  expect(document.querySelector('[data-chat-landmark]')).toBeNull()
  fireEvent.keyDown(evidence, { key: 'Escape' })
  expect(document.activeElement).toBe(opener)
  expect(document.querySelector('.kp-chat-jump')).toBeNull()
  expect(onSelect).not.toHaveBeenCalled()
  requests.mockClear()
  chooseChatPicture('ink')
  expect(onSelect).toHaveBeenCalledWith('ink')
  expect(requests).not.toHaveBeenCalled()
})

it('keeps keyboard focus and scroll when a new destination arrives before the scroll event', () => {
  const hint = vi.fn()
  function Feed({ newest }: { newest: number }) {
    const scroll = useTranscriptScroll()
    hint(scroll.latest?.hasUnseen)
    const { mark, shortcuts: { jump } } = useChatLandmark('lodge',
      () => ({ label: { ko: '오류', en: 'Error' }, target: newest }), scroll.onScroll)
    useFollowTail(scroll, { signature: String(newest), rowCount: newest + 1, isLoading: false })
    return html`
      <button onClick=${jump!.go}>${jump!.label}</button>
      <div role="log" ref=${scroll.listRef}>
        ${Array.from({ length: newest + 1 }, (_, id) => html`<article key=${id} ...${mark(id)}>${id}</article>`)}
      </div>
    `
  }
  const view = render(html`<${Feed} newest=${0} />`)
  const list = screen.getByRole('log')
  Object.defineProperties(list, { scrollHeight: { value: 1800 }, clientHeight: { value: 500 } })
  const end = list.scrollHeight - list.clientHeight
  list.scrollTop = end
  const first = screen.getByRole('article')
  // Even the final whole pixel can contain content the reader has not reached.
  first.scrollIntoView = () => { list.scrollTop = end - 1 }
  const jump = screen.getByRole('button')
  fireEvent.click(jump)
  expect(document.activeElement).toBe(first)
  expect(hint).toHaveBeenLastCalledWith(false)
  view.rerender(html`<${Feed} newest=${1} />`)
  expect(document.activeElement).toBe(first)
  expect(list.scrollTop).toBe(end - 1)
  expect(hint).toHaveBeenLastCalledWith(true)
  const second = screen.getAllByRole('article')[1]!
  // scrollTop keeps subpixels that the two integer heights cannot express.
  second.scrollIntoView = () => { list.scrollTop = end - 0.5 }
  fireEvent.click(jump)
  expect(document.activeElement).toBe(second)
  expect(hint).toHaveBeenLastCalledWith(undefined)
  view.rerender(html`<${Feed} newest=${2} />`)
  expect(list.scrollTop).toBe(list.scrollHeight)
})

it.each(['before', 'after', 'replacement'])('keeps the end on a draft edit (%s) but respects one pixel of reading', timing => {
  let resized: () => void
  vi.stubGlobal('ResizeObserver', class {
    constructor(callback: () => void) { resized = callback }
    observe() {}
    disconnect() {}
  })
  function Feed({ turn }: { turn: number }) {
    const scroll = useTranscriptScroll()
    useFollowTail(scroll, { signature: String(turn), rowCount: turn, isLoading: false })
    return html`
      <div role="log" tabIndex=${0} ref=${scroll.listRef} onScroll=${scroll.onScroll}>
        <div ref=${scroll.feedRef}>${turn}</div>
      </div>
      <textarea ref=${scroll.composerRef} />
      ${scroll.latest && html`<button onClick=${scroll.latest.go}>Latest</button>`}
    `
  }
  const view = render(html`<${Feed} turn=${1} />`)
  const list = screen.getByRole('log')
  let height = 290
  let top = 0
  // The browser clamps writes immediately but delivers the scroll later.
  Object.defineProperties(list, {
    scrollHeight: { value: 477 },
    clientHeight: { get: () => height },
    scrollTop: { get: () => top, set: (value: number) => { top = Math.min(value, list.scrollHeight - height) } },
  })
  fireEvent.scroll(list)
  fireEvent.click(screen.getByRole('button'))
  expect(list.scrollTop).toBe(187)
  const field = screen.getByRole('textbox')
  if (timing !== 'before') fireEvent.scroll(list)
  if (timing === 'replacement') {
    fireEvent(field, new InputEvent('beforeinput', { bubbles: true }))
    // Removing the selection frees a line. The browser now clamps the
    // old position before inserting the replacement and reporting scroll.
    height += 32
    list.scrollTop = top
    expect(list.scrollTop).toBe(155)
  }
  height = 193
  if (timing === 'replacement') fireEvent.input(field, { target: { value: 'one\ntwo\nthree' } })
  // The delayed notification sees the smaller list.
  fireEvent.scroll(list)
  act(() => resized())
  expect(list.scrollTop).toBe(284)
  expect(document.activeElement).toBe(list)
  expect(screen.queryByRole('button')).toBeNull()

  // A different position before the next notification belongs to the reader.
  list.scrollTop -= 1
  if (timing === 'replacement') fireEvent(field, new InputEvent('beforeinput', { bubbles: true }))
  height -= 10
  if (timing === 'replacement') fireEvent.input(field, { target: { value: 'one\ntwo\nthree\nfour' } })
  fireEvent.scroll(list)
  act(() => resized())
  view.rerender(html`<${Feed} turn=${2} />`)
  expect(list.scrollTop).toBe(283)
  fireEvent.click(screen.getByRole('button'))
  expect(list.scrollTop).toBe(294)
})

it('takes what is typed once it opens, and Escape gives the keys back to the page', () => {
  open()
  expect(document.activeElement).toBe(box())
  fireEvent.keyDown(box(), { key: 'Escape' })
  expect(document.activeElement).toBe(document.body)
})

it('takes the focus from a control that was pressed with a pointer', () => {
  holdFocus('button', false)
  open()
  expect(document.activeElement).toBe(box())
})

it.each(['button', 'input'] as const)('leaves the focus on a %s that the keyboard is using', (tag) => {
  const used = holdFocus(tag, true)
  open()
  expect(document.activeElement).toBe(used)
})

it('does not raise the keyboard of a touch screen', () => {
  usePointer('coarse')
  open()
  expect(document.activeElement).toBe(document.body)
})

it('takes a side question at once when its box is opened, and leaves the focus where one is asked from the message box', () => {
  open()
  const toggle = screen.getByRole('button', { name: '/btw 사이드 질의' })
  const sideQuestion = () => screen.getByPlaceholderText('옆 창에서 물어볼 내용을 입력하세요…')
  fireEvent.click(toggle)
  expect(document.activeElement).toBe(sideQuestion())

  fireEvent.click(toggle)
  box().focus()
  fireEvent.input(box(), { target: { value: '/btw 지금 몇 시야' } })
  fireEvent.keyDown(box(), { key: 'Enter' })
  expect(sideQuestion()).toBeTruthy()
  expect(document.activeElement).toBe(box())
})
