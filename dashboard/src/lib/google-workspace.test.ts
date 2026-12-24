import { describe, expect, it } from 'vitest'
import { googleWebClient } from './google-workspace'

const CALLBACK = 'https://masc.example/oauth/callback'
const web = { client_id: ' id-1 ', client_secret: ' secret-1 ', redirect_uris: [CALLBACK] }

describe('the OAuth client file Google Cloud hands out', () => {
  it('gives the two values of a web client that names this callback', () => {
    expect(googleWebClient(JSON.stringify({ web }), CALLBACK))
      .toEqual({ ok: true, value: { clientId: 'id-1', clientSecret: 'secret-1' } })
  })

  it.each([
    ['a file that is not JSON', 'secret-1'],
    ['a desktop app', JSON.stringify({ installed: web })],
    ['a service account', JSON.stringify({ type: 'service_account', web })],
    ['a client without a secret', JSON.stringify({ web: { ...web, client_secret: '' } })],
    ['a callback that differs by one slash', JSON.stringify({ web: { ...web, redirect_uris: [`${CALLBACK}/`] } })],
  ])('refuses %s without repeating what the file holds', (_name, text) => {
    const read = googleWebClient(text, CALLBACK)
    expect(read.ok).toBe(false)
    expect(read.ok ? '' : read.message).not.toContain('secret-1')
  })
})
