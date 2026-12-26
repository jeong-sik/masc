// @vitest-environment happy-dom
import type { ReadonlySignal } from '@preact/signals-react'
import { act, cleanup, render } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { h } from '../../../lib/html'
import type { KeeperEquipment } from '../../../lib/keeper-portrait'
import type { KeeperRosterItem } from '../../keepers/types'
import type { Candle } from '../../../flow-views/candle'

const read = vi.hoisted(() => vi.fn())
vi.mock('../../../core/relay-environment', async (original) => ({
  ...await original<typeof import('../../../core/relay-environment')>(), fetchRelaySnapshot: read,
}))

const BODY = {
  wax: 'IVORY', halfWidth: 30, halfHeight: 40, corner: 8, drips: [{ x: 0, length: 9, width: 4 }], flame: 'EMBER', flameSize: 1,
  flameLean: 0, twinFlame: false, horns: 'NUB', hornColour: 'SOOT', hornLength: 10, eyes: 'DOT', mouth: 'W', blush: false,
}
const member = (name: string, over: object = {}) => ({
  name, observation: { __typename: 'KeeperRosterReady', portrait: { __typename: 'KeeperPortraitReady', style: 'GOTHIC', body: { ...BODY, ...over } } },
})
const page = (members: readonly unknown[], nextOffset: number | null = null) => ({ ok: true, value: { keepers: { members, nextOffset } } })
const refused = { ok: false, error: { kind: 'validation', message: 'Field body is not defined' } }
const CROWN: KeeperEquipment = { face: 'bare_face', neck: 'bare_neck', head: 'crown', hand: 'empty_hand', base: 'no_dish', back: 'bare_back' }
type Roster = readonly Pick<KeeperRosterItem, 'name' | 'portrait_equipment'>[]
const keeper = (name: string, wears: KeeperEquipment | null = null) => ({ name, portrait_equipment: wears })

/** Each test begins with nothing kept. */
async function open(first: Roster) {
  vi.resetModules()
  const { useCandles } = await import('./look-candles')
  let candles: ReadonlySignal<ReadonlyMap<string, Candle>> | null = null
  function Room({ keepers }: { readonly keepers: Roster }) {
    candles = useCandles(keepers)
    return null
  }
  const view = render(h(Room, { keepers: first }))
  await act(() => vi.advanceTimersByTimeAsync(0))
  return {
    candle: (name: string) => candles?.value.get(name),
    show: async (keepers: Roster) => {
      view.rerender(h(Room, { keepers }))
      await act(() => vi.advanceTimersByTimeAsync(0))
    },
    wait: (ms: number) => act(() => vi.advanceTimersByTimeAsync(ms)),
  }
}

describe('the candles of the looks', () => {
  beforeEach(() => { vi.useFakeTimers(); read.mockReset() })
  afterEach(() => { cleanup(); vi.useRealTimers() })

  it('reads every page once, and again only for a Keeper it does not know', async () => {
    read.mockResolvedValueOnce(page([member('ada')], 1)).mockResolvedValueOnce(page([member('bo')]))
    const room = await open([keeper('ada'), keeper('bo')])
    expect([room.candle('ada')?.wax, room.candle('bo')?.wax]).toEqual(['ivory', 'ivory'])
    await room.wait(600_000)
    expect(read).toHaveBeenCalledTimes(2)
    read.mockResolvedValueOnce(page([member('ada'), member('bo'), member('cy', { wax: 'MINT' })]))
    await room.show([keeper('ada'), keeper('bo'), keeper('cy')])
    expect(room.candle('cy')?.wax).toBe('mint')
  })

  it('keeps one read across a reorder and cancels it if the roster becomes empty', async () => {
    let finish = () => {}
    read.mockImplementationOnce(() => new Promise(resolve => {
      finish = () => resolve(page([member('ada'), member('bo')]))
    }))
    const room = await open([keeper('ada'), keeper('bo')])
    const pending = read.mock.calls[0]?.[2]?.signal as AbortSignal
    await room.show([keeper('bo'), keeper('ada', CROWN)])
    expect(read).toHaveBeenCalledTimes(1)
    expect(pending.aborted).toBe(false)
    await room.show([])
    expect(pending.aborted).toBe(true)
    finish()
    await room.wait(60_000)
    expect(read).toHaveBeenCalledTimes(1)
    expect(room.candle('ada')).toBeUndefined()
  })

  it('keeps the candle itself while nothing about it changes', async () => {
    read.mockResolvedValue(page([member('ada'), member('bo')]))
    const room = await open([keeper('ada'), keeper('bo')])
    const [ada, bo] = [room.candle('ada'), room.candle('bo')]
    await room.show([keeper('ada'), keeper('bo', CROWN)])
    expect(room.candle('ada')).toBe(ada)
    expect(room.candle('bo')).not.toBe(bo)
    expect(room.candle('bo')?.wears).toEqual(CROWN)
  })

  it('pauses after a server that does not know the field, and then asks again', async () => {
    read.mockResolvedValueOnce(refused)
    const room = await open([keeper('ada')])
    await room.wait(30_000)
    expect(read).toHaveBeenCalledTimes(1)
    expect(room.candle('ada')).toBeUndefined()
    read.mockResolvedValueOnce(page([member('ada')]))
    await room.wait(31_000)
    expect(room.candle('ada')?.wax).toBe('ivory')
  })

  it('leaves out a candle with a trait no look can draw', async () => {
    read.mockResolvedValue(page([member('ada', { horns: 'ANTLER' }), member('bo')]))
    const room = await open([keeper('ada'), keeper('bo')])
    expect(room.candle('ada')).toBeUndefined()
    expect(room.candle('bo')).toBeDefined()
  })
})
