import { describe, expect, it } from 'vitest'
import { decodeOAuthClientSetup } from './oauth-client-setup'

// The shape lib/server/server_keeper_oauth.ml client_setup_fields sends, one step per look.
const served = {
  url: 'https://console.example/apps',
  steps: [
    { look: 'type_in', field: 'Name', value: 'masc', say: 'a' },
    { look: 'type_in', field: 'Redirect', button: '+ Add', value_from: 'callback_url', say: 'b' },
    { look: 'tick', field: 'Agent', say: 'c' },
    { look: 'press', field: 'Continue', say: 'd' },
    { look: 'copy_back', fields: ['Client ID', 'Client Secret'], say: 'e' },
  ],
  limits: ['one account'],
}

describe('decodeOAuthClientSetup', () => {
  it('reads every look the server sends', () => {
    expect(decodeOAuthClientSetup(served)).toEqual({
      url: served.url,
      steps: [
        { look: 'type_in', field: 'Name', button: null, entry: { kind: 'text', text: 'masc' }, say: 'a' },
        { look: 'type_in', field: 'Redirect', button: '+ Add', entry: { kind: 'callback_url' }, say: 'b' },
        { look: 'tick', field: 'Agent', say: 'c' },
        { look: 'press', field: 'Continue', say: 'd' },
        { look: 'copy_back', fields: ['Client ID', 'Client Secret'], say: 'e' },
      ],
      limits: ['one account'],
    })
  })

  // Half a guide leads to a page that fails at the step left out.
  it.each([
    ['an unknown look', { look: 'drag', field: 'x', say: 'x' }],
    ['a field with both value and value_from', { look: 'type_in', field: 'x', value: 'v', value_from: 'callback_url', say: 'x' }],
    ['a value_from the screen cannot fill', { look: 'type_in', field: 'x', value_from: 'home', say: 'x' }],
    ['a step with nothing to say', { look: 'press', field: 'x' }],
    ['a copy_back with an empty field', { look: 'copy_back', fields: ['Client ID', ''], say: 'x' }],
  ])('drops the whole guide for %s', (_, bad) => {
    expect(decodeOAuthClientSetup({ ...served, steps: [...served.steps, bad] })).toBeUndefined()
  })

  it('drops a guide whose page is not https', () => {
    expect(decodeOAuthClientSetup({ ...served, url: 'http://console.example/apps' })).toBeUndefined()
  })
})
