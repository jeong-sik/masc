// A picture is shown only when its bytes are the ones that it is named by.

import { waitFor } from '@testing-library/react'
import { afterEach, expect, it, vi } from 'vitest'
import { ok } from '../../lib/result'
import { sha256 } from '../../test-support/design-worker'
import { openLine } from './design-line'
import { openShelf } from './design-pictures'

afterEach(() => { vi.restoreAllMocks() })

it('joins the pieces of a picture, and shows none that came damaged', async () => {
  const bytes = Uint8Array.from({ length: 70 }, (_, index) => index)
  const sha = await sha256(bytes)
  let damaged = true
  const line = openLine(async ({ from: start }) => {
    const from = Number(start)
    const part = bytes.slice(from, from + 30)
    if (damaged && from === 30) part[0] = 255
    const next = from + part.length
    return ok({
      status: 'confirmed',
      result: {
        sha, type: 'image/webp', bytes: bytes.length, from, base64: btoa(String.fromCharCode(...part)),
        ...(next < bytes.length ? { next } : {}),
      },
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
