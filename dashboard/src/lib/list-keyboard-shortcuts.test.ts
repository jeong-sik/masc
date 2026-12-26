// @vitest-environment jsdom

import { expect, it } from 'vitest'
import { listNavDelta, listStepOrOpen } from './list-keyboard-shortcuts'

it('uses physical J/K and opens once without taking arrows, composition or form input', () => {
  const press = (init: KeyboardEventInit, target: HTMLElement = document.body) => {
    const event = new KeyboardEvent('keydown', { bubbles: true, ...init })
    target.dispatchEvent(event)
    return listStepOrOpen(event)
  }
  expect(press({ code: 'KeyJ', key: 'ㅓ' })).toBe(1)
  expect(press({ code: 'KeyK', key: 'ㅏ' })).toBe(-1)
  expect(press({ code: 'KeyJ', isComposing: true })).toBeNull()
  expect(press({ key: 'ArrowDown' })).toBeNull()
  expect(press({ key: 'Home' })).toBeNull()
  expect(press({ key: 'Enter' })).toBe('enter')
  expect(press({ key: 'Enter', repeat: true })).toBeNull()
  expect(press({ code: 'KeyJ' }, document.createElement('input'))).toBeNull()
})

it('leaves the arrow keys of a form to the form, which moving to another row would close', () => {
  document.body.innerHTML = '<button>다음 행</button><form><button type="button">월요일</button></form>'
  const pressed = [...document.querySelectorAll('button')].map((button) => {
    const event = new KeyboardEvent('keydown', { key: 'ArrowDown', bubbles: true })
    button.dispatchEvent(event)
    return listNavDelta(event)
  })
  expect(pressed).toEqual([1, null])
})
