import { act, cleanup, renderHook } from '@testing-library/react'
import { afterEach, expect, it, vi } from 'vitest'
import * as catalogue from './connect/listed-models'
import { useListings } from './listings'

afterEach(() => {
  cleanup()
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
})

const revision = 'a'.repeat(64)
const model = { model: 'nova', window: 4096, takes_tools: true, takes_images: null, efforts: ['low'], thinking_switch: false }
const identity = { ok: true, account: 'desk', source_revision: revision }

it('uses a fresh ID for each read and requires a complete reply for this account and revision', async () => {
  const ids = new Set<string>()
  let status = 200
  let change: Record<string, unknown> = {}
  const sent: unknown[] = []
  vi.stubGlobal('fetch', vi.fn<typeof fetch>(async (_input, init) => {
    const { account, expected_revision, listing_id } = JSON.parse(String(init?.body))
    sent.push({ account, expected_revision })
    ids.add(listing_id)
    return Response.json({ ...identity, listing_id, models: [model], ...change }, { status })
  }))
  const ask = () => catalogue.listModels('desk', revision)
  expect(await ask()).toEqual({ kind: 'listed', models: [
    { model: 'nova', window: 4096, takesTools: true, takesImages: null, efforts: ['low'], thinkingSwitch: false },
  ] })
  status = 202
  expect((await ask()).kind).toBe('failed')
  status = 200
  const invalid = [
    { ok: false }, { error: 'declined' }, { account: 'other' }, { listing_id: 'different' },
    { source_revision: 'b'.repeat(64) }, { listing_id: undefined }, { models: [model, model] },
    ...[{ model: ' ' }, { window: 0 }, { window: 1.5 }, { takes_tools: 'true' }, { takes_images: undefined },
      { thinking_switch: null }, { efforts: ['low', 'low'] }, { efforts: ['unexpected'] }].map((patch) => ({ models: [{ ...model, ...patch }] })),
  ]
  for (const patch of invalid) {
    change = patch
    expect((await ask()).kind).toBe('failed')
  }
  change = { models: [] }
  expect(await ask()).toEqual({ kind: 'listed', models: [] })
  expect(sent).toHaveLength(invalid.length + 3)
  for (const request of sent) expect(request).toEqual({ account: 'desk', expected_revision: revision })
  expect(ids.size).toBe(sent.length)
  for (const id of ids) expect(id).toMatch(/^[a-f0-9]{8}-[a-f0-9]{4}-7[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$/)
})

it('does not fall back to an untracked read', async () => {
  vi.stubGlobal('crypto', undefined)
  const send = vi.fn()
  vi.stubGlobal('fetch', send)
  expect((await catalogue.listModels('desk', revision)).kind).toBe('failed')
  expect(send).not.toHaveBeenCalled()
})

it('retires completed and pending listings, including when a revision is restored', async () => {
  const reads: { signal: AbortSignal | undefined; finish: (result: catalogue.ListedAnswer) => void }[] = []
  const call = vi.spyOn(catalogue, 'listModels').mockImplementation((_account, _on, signal) =>
    new Promise<catalogue.ListedAnswer>((finish) => { reads.push({ signal, finish }) }))
  const { signal: fileChanged } = new AbortController()
  const { result, rerender, unmount } = renderHook(
    ({ on }: { on: string | null }) => useListings(on, fileChanged),
    { initialProps: { on: 'first' as string | null } },
  )
  const old = result.current.askForModels
  act(() => {
    old('desk')
    old('desk')
    old('other')
  })
  expect(call).toHaveBeenCalledTimes(2)
  const empty = { kind: 'listed', models: [] } as const
  await act(async () => { reads[1]!.finish(empty) })
  expect(result.current.listings.get('desk')?.kind).toBe('asking')
  expect(result.current.listings.get('other')).toEqual(empty)
  rerender({ on: 'second' })
  expect(reads[0]!.signal?.aborted).toBe(true)
  expect(result.current.listings.size).toBe(0)
  act(() => { result.current.askForModels('desk') })
  expect(call).toHaveBeenLastCalledWith('desk', 'second', expect.any(AbortSignal))
  rerender({ on: 'first' })
  expect(result.current.listings.size).toBe(0)
  act(() => { old('other'); result.current.askForModels('desk') })
  expect(call).toHaveBeenCalledTimes(4)
  await act(async () => {
    reads[3]!.finish(empty)
    reads[2]!.finish({ kind: 'failed', message: 'second' })
    reads[0]!.finish({ kind: 'failed', message: 'first' })
  })
  expect([...result.current.listings]).toEqual([['desk', empty]])
  rerender({ on: null })
  act(() => { result.current.askForModels('desk') })
  expect(result.current.listings.get('desk')?.kind).toBe('failed')
  expect(call).toHaveBeenCalledTimes(4)
  rerender({ on: 'third' })
  act(() => { result.current.askForModels('desk') })
  unmount()
  expect(reads[4]!.signal?.aborted).toBe(true)
  await act(async () => { reads[4]!.finish(empty) })
})
