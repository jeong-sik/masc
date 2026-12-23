import { expect, it } from 'vitest'
import { readConnectRefusals } from './connect-refusals'

it('reads the reasons of a connection beside those of a save, and keeps the sentence of one it cannot read', () => {
  const refusals = readConnectRefusals({
    refusals: [
      { code: 'already_connected', account: 'glm-coding' },
      { code: 'not_on_this_computer', missing: 'the login' },
      { code: 'unknown_window', order: 'main', step: 2, service: 'made-up', model: 'new' },
      { code: 'not_a_model_server' },
      { code: 'something_newer' },
    ],
  }, 'said by the server')

  expect(refusals).toEqual([
    { code: 'already_connected', account: 'glm-coding' },
    { code: 'not_on_this_computer', missing: 'the login' },
    { code: 'unknown_window', place: { kind: 'order', name: 'main', step: 2 }, service: 'made-up', model: 'new' },
    { code: 'unreadable', message: 'said by the server' },
    { code: 'unreadable', message: 'said by the server' },
  ])
})
