// A picture is shown only when its bytes are the ones that it is named by.

import { waitFor } from '@testing-library/react'
import { expect, it } from 'vitest'
import { ok } from '../../lib/result'
import { sha256 } from '../../test-support/design-worker'
import { openLine } from './design-line'
import { openShelf } from './design-pictures'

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

  shelf.want([sha])
  await waitFor(() => expect(shelf.picture(sha).value.kind).toBe('failed'))
  expect(opened).toEqual([])

  damaged = false
  shelf.retry()
  await waitFor(() => expect(shelf.picture(sha).value).toEqual({ kind: 'here', url: 'blob:whole' }))
  expect(opened).toEqual([[...bytes]])
})
