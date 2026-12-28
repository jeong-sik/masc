import { afterEach, expect, it, vi } from 'vitest'
import * as engine from '@coderline/alphatab'
import { gpBinaryFixture } from '../../../../tools/alphatex/test/gp-binary-fixture.mjs'
import { openGpText } from '../../../../tools/alphatex/studio-web/gp-text.mjs'

afterEach(() => document.body.replaceChildren())

function display(options = {}) {
  const controller = new AbortController()
  const accept = options.accept ?? vi.fn()
  const view = openGpText(document.body, {
    engine, signal: controller.signal, name: 'study.GP5', bytes: gpBinaryFixture(), accept, ...options,
  })
  const get = key => document.querySelector('[data-gp-text="' + key + '"]')
  function choose(value) {
    get('encoding').value = value
    get('encoding').dispatchEvent(new Event('change'))
  }
  return { ...view, controller, get, choose, accept }
}

it('previews the same bytes with another text decoder and retries a rejected import without duplicating it', async () => {
  const accept = vi.fn().mockRejectedValueOnce(new Error('retry')).mockResolvedValueOnce(undefined)
  const { get, choose, closed } = display({ accept })
  expect(get('title').textContent).not.toBe('한글')
  choose('euc-kr')
  expect(get('title').textContent).toBe('한글')
  expect(get('artist').textContent).toBe('한글 A')
  expect(get('tracks').firstElementChild.textContent).toBe('한글')
  expect(accept).not.toHaveBeenCalled()
  get('accept').click()
  get('accept').click()
  await Promise.resolve()
  expect(accept).toHaveBeenCalledTimes(1)
  expect(get('accept').disabled).toBe(false)
  get('accept').click()
  await closed
  expect(accept.mock.calls).toEqual([['euc-kr'], ['euc-kr']])
  expect(get('encoding')).toBeNull()
})

it('reuses the saved choice but never imports a cancelled preview or a damaged file', async () => {
  const current = display({ previous: { gpEncoding: 'euc-kr' } })
  expect(current.get('title').textContent).toBe('한글')
  current.choose('utf-8')
  current.get('cancel').click()
  await current.closed
  expect(current.accept).not.toHaveBeenCalled()
  const broken = display({ bytes: gpBinaryFixture(3) })
  broken.choose('euc-kr')
  expect(broken.get('accept').disabled).toBe(true)
  broken.get('accept').click()
  broken.controller.abort()
  await broken.closed
  expect(broken.accept).not.toHaveBeenCalled()
  expect(broken.get('title')).toBeNull()
})
