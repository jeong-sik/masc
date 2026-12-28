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

it.each([3, 4, 5])('looks beyond ASCII titles for GP%i text and discards the previous decoding', async version => {
  const ascii = new TextEncoder().encode('Study')
  const file = gpBinaryFixture(version, ascii, [0xc7, 0xd1, 0xb1, 0xdb])
  const before = file.slice()
  const { choose, get, closed, accept } = display({ name: 'Study.gp' + version, bytes: file })
  expect(get('title').textContent).toBe('Study')
  expect(get('section').textContent).not.toBe('A 한글')
  choose('euc-kr')
  expect(get('section').textContent).toBe('A 한글')
  expect(get('instruction').textContent).toBe('B 한글')
  expect(get('instruction').parentElement.textContent).toContain('1마디 · 트랙 1')
  if (version === 3) expect(get('lyric')).toBeNull()
  else expect(get('lyric').textContent).toBe('한글')
  choose('windows-1252')
  expect(get('cues').textContent).not.toContain('한글')
  get('cancel').click()
  await closed
  expect(accept).not.toHaveBeenCalled()
  expect(file).toEqual(before)
})

it('treats literal tags as text and clears all samples after a decoding error', async () => {
  const bytes = gpBinaryFixture(3, [65], new TextEncoder().encode('<em>cue</em>'))
  const { get, choose, closed, controller } = display({ name: 'Study.gp3', bytes })
  expect(get('instruction').textContent).toBe('B <em>cue</em>')
  expect(get('cues').querySelector('em')).toBeNull()
  bytes.fill(0)
  choose('euc-kr')
  expect(get('cues').hidden).toBe(true)
  expect(get('instruction')).toBeNull()
  expect(get('accept').disabled).toBe(true)
  controller.abort()
  await closed
})

it.each(['success', 'failure'])('a late %s cannot close or replace the next GP import', async outcome => {
  let finish
  const pending = new Promise((resolve, reject) => {
    finish = () => outcome === 'success' ? resolve() : reject(new Error('late'))
  })
  const first = display({ accept: vi.fn(() => pending) })
  first.get('accept').click()
  expect(first.get('cancel').disabled).toBe(true)
  first.controller.abort()
  await first.closed
  expect(first.get('encoding')).toBeNull()
  const second = display({ previous: { gpEncoding: 'euc-kr' } })
  finish()
  await Promise.resolve()
  expect(first.accept).toHaveBeenCalledTimes(1)
  expect(second.get('title').textContent).toBe('한글')
  expect(second.get('problem').textContent).toBe('')
  expect(second.get('accept').disabled).toBe(false)
  second.get('cancel').click()
  await second.closed
  expect(second.accept).not.toHaveBeenCalled()
})
