import { afterEach, beforeEach, expect, it, vi } from 'vitest'

let instruments: typeof import('./instruments')
beforeEach(async () => {
  // Each test begins with a page that holds nothing.
  vi.resetModules()
  instruments = await import('./instruments')
})
afterEach(() => vi.unstubAllGlobals())

const piano = { bank: 0, program: 0 }, kit = { bank: 128, program: 0 }
const font = (byte: number) => new Response(new Uint8Array([byte]))

it('asks for an instrument once, also when it was brought before anything played', async () => {
  const request = vi.fn(async (url: string) => font(url.endsWith('/128/0') ? 9 : 1))
  vi.stubGlobal('fetch', request)
  instruments.bringInstruments([piano, kit])
  const [first, second] = await Promise.all([instruments.fontWith(piano), instruments.fontWith(piano)])
  expect(second).toBe(first)
  expect([...(await instruments.fontWith(kit)).bytes]).toEqual([9])
  expect(request).toHaveBeenCalledTimes(2)
})

it('keeps completed and pending instruments within their session generation', async () => {
  const { sessionEpoch } = await import('../../core/auth')
  let finishOldKit!: (answer: Response) => void
  const oldKitReply = new Promise<Response>(resolve => { finishOldKit = resolve })
  const request = vi.fn<(url: string) => Promise<Response>>()
    .mockResolvedValueOnce(font(1))
    .mockReturnValueOnce(oldKitReply)
    .mockResolvedValueOnce(font(2))
    .mockResolvedValueOnce(font(3))
  vi.stubGlobal('fetch', request)

  expect([...(await instruments.fontWith(piano)).bytes]).toEqual([1])
  const oldKit = instruments.fontWith(kit)
  const stale = expect(oldKit).rejects.toMatchObject({ name: 'AbortError' })
  sessionEpoch.value += 1

  expect([...(await instruments.fontWith(piano)).bytes]).toEqual([2])
  const newKit = await instruments.fontWith(kit)
  expect([...newKit.bytes]).toEqual([3])
  finishOldKit(font(9))
  await stale

  expect(await instruments.fontWith(kit)).toBe(newKit)
  expect(request).toHaveBeenCalledTimes(4)
})

it('asks again for an instrument that did not come, and says why to the one that plays it', async () => {
  const request = vi.fn(async () => Response.json({ code: 'soundfont_unreadable', error: 'it is damaged' }, { status: 503 }))
  vi.stubGlobal('fetch', request)
  instruments.bringInstruments([piano])
  await expect(instruments.fontWith(piano)).rejects.toThrow('it is damaged')
  request.mockResolvedValue(font(1))
  await vi.waitFor(async () => expect([...(await instruments.fontWith(piano)).bytes]).toEqual([1]))
})
