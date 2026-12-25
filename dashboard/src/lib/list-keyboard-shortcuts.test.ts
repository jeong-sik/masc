// @vitest-environment jsdom

import { expect, it } from 'vitest'
import { listNavDelta } from './list-keyboard-shortcuts'

it('leaves the arrow keys of a form to the form, which moving to another row would close', () => {
  document.body.innerHTML = '<button>다음 행</button><form><button type="button">월요일</button></form>'
  const pressed = [...document.querySelectorAll('button')].map((button) => {
    const event = new KeyboardEvent('keydown', { key: 'ArrowDown', bubbles: true })
    button.dispatchEvent(event)
    return listNavDelta(event)
  })
  expect(pressed).toEqual([1, null])
})
