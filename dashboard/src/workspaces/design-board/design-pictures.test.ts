// A picture is shown only when its bytes are the ones that it is named by.

import { waitFor } from '@testing-library/react'
import { afterEach, expect, it, vi } from 'vitest'
import type { ApiError } from '../../core/transport'
import { err, ok } from '../../lib/result'
import { sha256 } from '../../test-support/design-worker'
import { openLine } from './design-line'
import { openShelf } from './design-pictures'

afterEach(() => { vi.restoreAllMocks() })

it('joins the pieces of a picture, and shows none that came damaged', async () => {
  const bytes = Uint8Array.from({ length: 70 }, (_, index) => index)
  const sha = await sha256(bytes)
  let damaged = true
  const line = openLine(async ({ of }) => {
    const { from } = (of as readonly { readonly from: number }[])[0]!
    const part = bytes.slice(from, from + 30)
    if (damaged && from === 30) part[0] = 255
    const next = from + part.length
    return ok({
      status: 'confirmed',
      result: { pictures: [{
        sha, type: 'image/webp', bytes: bytes.length, from, base64: btoa(String.fromCharCode(...part)),
        ...(next < bytes.length ? { next } : {}),
      }] },
    })
  })
  const opened: number[][] = []
  const shelf = openShelf(line, async (file) => {
    opened.push([...new Uint8Array(await file.arrayBuffer())])
    return { url: 'blob:whole' }
  })

  const drop = shelf.want([sha])
  await waitFor(() => expect(shelf.picture(sha).value.kind).toBe('failed'))
  expect(opened).toEqual([])

  shelf.retry()
  expect(shelf.picture(sha).value.kind).toBe('coming')
  await waitFor(() => expect(shelf.picture(sha).value.kind).toBe('failed'))

  // Whoever comes back to the board wants it again only after the new try.
  drop()
  damaged = false
  shelf.retry()
  shelf.want([sha])
  await waitFor(() => expect(shelf.picture(sha).value).toEqual({ kind: 'here', url: 'blob:whole' }))
  expect(opened).toEqual([[...bytes]])
})

it('asks for a page by the draft that it belongs to, and gives it no address that opens as a page', async () => {
  const text = '<!DOCTYPE html><h1>바쁜빵</h1>'
  const bytes = new TextEncoder().encode(text)
  const sha = await sha256(bytes)
  const asked: unknown[] = []
  const line = openLine(async (action) => {
    asked.push(action)
    return ok({
      status: 'confirmed',
      result: { sha, type: 'text/html', bytes: bytes.length, from: 0, base64: btoa(String.fromCharCode(...bytes)) },
    })
  })
  const made = vi.spyOn(URL, 'createObjectURL').mockReturnValue('blob:words')
  const shelf = openShelf(line)

  shelf.want([{ sha, design: 'slow-bread', draft: 2 }])
  await waitFor(() => expect(shelf.picture(sha).value).toEqual({ kind: 'here', url: 'blob:words', text }))
  expect(asked).toEqual([{ kind: 'page', design: 'slow-bread', draft: 2, from: 0 }])
  expect((made.mock.lastCall?.[0] as Blob).type).toBe('text/plain;charset=utf-8')
})

type Asked = readonly { readonly sha: string }[]

it('shows what came, says what cannot be read, and asks again for what had no room in the answer', async () => {
  const bytes = [1, 2, 3, 4].map(n => Uint8Array.of(n))
  const shas = await Promise.all(bytes.map(one => sha256(one)))
  const asked: string[][] = []
  const line = openLine(async ({ of }) => {
    const wanted = (of as Asked).map(({ sha }) => sha)
    asked.push(wanted)
    const pictures = wanted.slice(0, 2).map(sha => (sha === shas[1] ? { sha, say: '그 그림을 읽지 못했습니다.' }
      : { sha, type: 'image/webp', bytes: 1, from: 0, base64: btoa(String.fromCharCode(...bytes[shas.indexOf(sha)]!)) }))
    return ok({ status: 'confirmed', result: { pictures } })
  })
  const shelf = openShelf(line, async () => ({ url: 'blob:one' }))

  shelf.want(shas)
  await waitFor(() => expect(shas.map(sha => shelf.picture(sha).value.kind)).toEqual(['here', 'failed', 'here', 'here']))
  expect(shelf.picture(shas[1]!).value).toEqual({ kind: 'failed', say: '그 그림을 읽지 못했습니다.' })
  const answered = shas.slice(0, 2)
  expect(asked.flat().filter(sha => answered.includes(sha))).toEqual(answered)
})

it('comes to an end when the answers leave out what was asked for first', async () => {
  let questions = 0
  const line = openLine(async () => {
    questions += 1
    return ok({ status: 'confirmed', result: { pictures: [] } })
  })
  const shelf = openShelf(line)
  const shas = ['a', 'b'].map(letter => letter.repeat(64))

  shelf.want(shas)
  await waitFor(() => expect(shas.map(sha => shelf.picture(sha).value.kind)).toEqual(['failed', 'failed']))
  expect(questions).toBeLessThanOrEqual(shas.length)
})

it('asks for each picture by itself after the answer about several came too late, and fails only what is late again', async () => {
  const bytes = [1, 2, 3].map(n => Uint8Array.of(n))
  const shas = await Promise.all(bytes.map(one => sha256(one)))
  const late: ApiError = { kind: 'timeout', status: null, code: 'request_timeout', message: 'Request timed out', retryable: true }
  const asked: string[][] = []
  const line = openLine(async ({ of }) => {
    const wanted = (of as Asked).map(({ sha }) => sha)
    asked.push(wanted)
    const [sha = ''] = wanted
    if (wanted.length > 1 || sha === shas[1]) return err(late)
    const base64 = btoa(String.fromCharCode(...bytes[shas.indexOf(sha)]!))
    return ok({ status: 'confirmed', result: { pictures: [{ sha, type: 'image/webp', bytes: 1, from: 0, base64 }] } })
  })
  const shelf = openShelf(line, async () => ({ url: 'blob:one' }))

  shelf.want(shas)
  await waitFor(() => expect(shas.map(sha => shelf.picture(sha).value.kind)).toEqual(['here', 'failed', 'here']))
  expect(asked).toEqual([shas, ...shas.map(sha => [sha])])
})

it('does not ask once more for pictures that the server refuses', async () => {
  const busy: ApiError = { kind: 'server', status: 429, code: 'rate_limited', message: 'Too many requests', retryable: false }
  let questions = 0
  const line = openLine(async () => { questions += 1; return err(busy) })
  const shelf = openShelf(line)
  const shas = ['a', 'b', 'c'].map(letter => letter.repeat(64))

  shelf.want(shas)
  await waitFor(() => expect(shas.map(sha => shelf.picture(sha).value.kind)).toEqual(['failed', 'failed', 'failed']))
  expect(questions).toBe(1)
})

it('asks for several pictures before one has come, each once, and sends what a person does beside them', async () => {
  const out: { readonly kind: unknown; readonly shas: readonly string[]; readonly answer: () => void }[] = []
  const line = openLine(({ kind, of = [] }) => new Promise(resolve => {
    const shas = (of as Asked).map(({ sha }) => sha)
    out.push({ kind, shas, answer: () => resolve(ok({ status: 'confirmed', result: { pictures: shas.map(sha => ({ sha, say: '없습니다.' })) } })) })
  }))
  const shelf = openShelf(line)
  const shas = Array.from({ length: 40 }, (_, index) => index.toString(16).padStart(64, '0'))
  const asked = () => out.flatMap(one => one.shas)

  shelf.want(shas)
  expect(out.length).toBeGreaterThan(1)
  expect(asked().length).toBeGreaterThan(out.length)
  expect(asked().length).toBeLessThan(shas.length)

  void line.act('unpin', { design: 'bakery', id: 1 })
  expect(out.at(-1)?.kind).toBe('unpin')

  for (let i = 0; i < out.length; i += 1) {
    out[i]?.answer()
    await new Promise(resolve => setTimeout(resolve, 0))
  }
  expect(asked()).toEqual(shas)
})
