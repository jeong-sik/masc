// @vitest-environment jsdom

import { cleanup, fireEvent, render, screen } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { html } from '../../lib/html'
import { makeSignedInSession } from '../../test-support/auth-session'
import { keeperRosterRows } from '../../test-support/keeper-rows'
import { KEEPER_CHAT_INPUT_LABEL } from './keeper-chat-composer'
import { KeeperChatTab } from './keeper-chat-tab'

const [keeper] = keeperRosterRows([{ name: 'scout', ownership: { kind: 'operator' } }])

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
  document.body.replaceChildren()
  resetAuthStateForTests()
  vi.unstubAllGlobals()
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
  const sideQuestion = () => screen.getByPlaceholderText('임시 사이드 질문을 입력하세요…')
  fireEvent.click(toggle)
  expect(document.activeElement).toBe(sideQuestion())

  fireEvent.click(toggle)
  box().focus()
  fireEvent.input(box(), { target: { value: '/btw 지금 몇 시야' } })
  fireEvent.keyDown(box(), { key: 'Enter' })
  expect(sideQuestion()).toBeTruthy()
  expect(document.activeElement).toBe(box())
})
