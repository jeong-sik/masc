import { html } from '../../lib/html'
import { act, cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { observerHeaders } from '../../../fixtures/observer/headers'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { resetObserverStateForTests, startObserverStream, subscribeObserverFrames, viewProvenance } from '../../core/observer'
import { makeSignedInSession } from '../../test-support/auth-session'
import { KeeperGiftWindows } from './keeper-gift-windows'

const giver = { name: 'lumen', ownership: { kind: 'operator' } } as const
const recipient = { name: 'vesper', ownership: { kind: 'operator' } } as const
const gift = { seq: 14, from_keeper: 'lumen', to_keeper: 'vesper', item: 'lantern', at: '2026-11-05T22:12:00Z' }
const source = { ...gift, role: 'giver' }
const other = { ...gift, role: 'recipient' }
const url = (name: string, seq?: number) => `/api/v1/keepers/${name}/gift-windows${seq === undefined ? '' : `?seq=${seq}`}`
function response(keeper: string, gifts: unknown[]) {
  return new Response(JSON.stringify({ keeper, gifts }), { status: 200, headers: { 'content-type': 'application/json' } })
}

/** Opens a live change stream and returns a function that writes a dataset notice to it. */
async function openObserver() {
  let writer!: ReadableStreamDefaultController<Uint8Array>
  let sequence = 0
  const stream = new ReadableStream<Uint8Array>({ start(controller) { writer = controller } })
  void startObserverStream({
    autoReconnect: false,
    fetchImpl: async () => new Response(stream, { headers: observerHeaders }),
  })
  await waitFor(() => expect(viewProvenance.value).toBe('LIVE SSE'))
  return async (dataset: string) => {
    const id = String(++sequence)
    const delivered = new Promise<void>(resolve => {
      const unsubscribe = subscribeObserverFrames(frame => {
        if (frame.id === id) { unsubscribe(); resolve() }
      })
    })
    const data = JSON.stringify({ type: 'workspace_dataset_changed', dataset })
    writer.enqueue(new TextEncoder().encode(`id: ${id}\nevent: workspace_dataset_changed\ndata: ${data}\n\n`))
    await act(async () => { await delivered })
  }
}

describe('paired gift postcards', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    bumpSessionEpoch()
    authSession.value = makeSignedInSession({ role: 'admin' })
  })
  afterEach(() => { cleanup(); resetObserverStateForTests(); vi.unstubAllGlobals() })

  it('reveals the other half only after reading both records for the selected transfer', async () => {
    const requests: string[] = []
    vi.stubGlobal('fetch', vi.fn(async (path: string, init: RequestInit) => {
      requests.push(path)
      expect(init.cache).toBe('no-store')
      if (path === url('lumen')) return response('lumen', [{ ...source, seq: 29 }, source])
      if (path === url('lumen', 14)) return response('lumen', [source])
      if (path === url('vesper', 14)) return response('vesper', [other])
      throw new Error('unexpected route')
    }))
    const view = render(html`<${KeeperGiftWindows} keeper=${giver} linked=${true} />`)
    const pick = await view.findByRole('combobox', { name: '선물 기록' }) as HTMLSelectElement
    expect(pick.value).toBe('29')
    expect(requests).toEqual([url('lumen')])
    fireEvent.change(pick, { target: { value: '14' } })
    fireEvent.click(view.getByRole('button', { name: /vesper의 창문 맞춰 보기/ }))
    const close = await view.findByRole('button', { name: '내 창문만 보기' })
    expect(requests).toEqual([url('lumen'), url('lumen', 14), url('vesper', 14)])
    fireEvent.click(close)
    expect(view.queryByRole('button', { name: '내 창문만 보기' })).toBeNull()
  })

  it.each([
    ['no matching receipt', () => response('vesper', []), '이 선물과 이어지는 창문을 찾을 수 없습니다.'],
    ['a different item', () => response('vesper', [{ ...other, item: 'book' }]), '이 선물과 이어지는 창문을 찾을 수 없습니다.'],
    ['private counterpart', () => new Response('forbidden', { status: 403 }), '상대 Keeper의 창문을 열 권한이 없습니다.'],
  ] as const)('keeps the first half when there is %s', async (_why, doOther, message) => {
    vi.stubGlobal('fetch', vi.fn(async (path: string) => path === url('vesper', 14)
      ? doOther() : response('lumen', [source])))
    const view = render(html`<${KeeperGiftWindows} keeper=${giver} linked=${true} />`)
    fireEvent.click(await view.findByRole('button', { name: /vesper의 창문 맞춰 보기/ }))
    expect(await view.findByText(message)).toBeTruthy()
    expect(view.queryByRole('button', { name: '내 창문만 보기' })).toBeNull()
  })

  it('clears the original half when its read has been revoked before joining', async () => {
    const fetcher = vi.fn(async (path: string) => path === url('lumen')
      ? response('lumen', [source]) : new Response('forbidden', { status: 403 }))
    vi.stubGlobal('fetch', fetcher)
    const view = render(html`<${KeeperGiftWindows} keeper=${giver} linked=${true} />`)
    fireEvent.click(await view.findByRole('button', { name: /vesper의 창문 맞춰 보기/ }))
    expect(await view.findByText('이 Keeper의 선물 엽서를 다시 확인할 수 없습니다.')).toBeTruthy()
    expect(view.queryByRole('button', { name: /vesper의 창문 맞춰 보기/ })).toBeNull()
    expect(fetcher.mock.calls.map(([path]) => path).filter(path => path.includes('/gift-windows'))).toEqual([url('lumen'), url('lumen', 14)])
  })

  it('keeps the chosen pair on ledger refresh and checks the counterpart again', async () => {
    let counterReads = 0
    let refresh = false
    vi.stubGlobal('fetch', vi.fn(async (path: string) => {
      if (path === url('lumen')) return response('lumen', refresh ? [{ ...source, seq: 29 }, source] : [source])
      if (path === url('lumen', 14)) return response('lumen', [source])
      if (path === url('vesper', 14)) {
        counterReads++
        return response('vesper', [other])
      }
      throw new Error('unexpected route')
    }))
    const view = render(html`<${KeeperGiftWindows} keeper=${giver} linked=${true} />`)
    fireEvent.click(await view.findByRole('button', { name: /vesper의 창문 맞춰 보기/ }))
    await view.findByRole('button', { name: '내 창문만 보기' })
    refresh = true
    view.rerender(html`<${KeeperGiftWindows} keeper=${{ ...giver, candle_account_revision: 'updated' }} linked=${true} />`)
    await waitFor(() => expect(counterReads).toBe(2))
    expect(await view.findByRole('button', { name: '내 창문만 보기' })).toBeTruthy()
    expect((view.getByRole('combobox') as HTMLSelectElement).value).toBe('14')
  })

  it('reads the gifts again when a notice names the ledger, not the receipt index', async () => {
    const announce = await openObserver()
    const get = vi.fn(async () => response('lumen', [{ ...source, seq: 29 }, source]))
    vi.stubGlobal('fetch', get)
    const view = render(html`<${KeeperGiftWindows} keeper=${giver} linked=${true} />`)
    await view.findByRole('combobox', { name: '선물 기록' })
    expect(get).toHaveBeenCalledTimes(1)
    await announce('candle_shop_receipts')
    expect(get).toHaveBeenCalledTimes(1)
    await announce('candle_ledger')
    await waitFor(() => expect(get).toHaveBeenCalledTimes(2))
  })

  it('rejects a late match after a session change', async () => {
    let unblock: ((value: Response) => void) | undefined
    let firstSession = true
    vi.stubGlobal('fetch', vi.fn(async (path: string) => {
      if (path === url('vesper', 14)) return new Promise<Response>(resolve => { unblock = resolve })
      return response('lumen', firstSession ? [source] : [])
    }))
    const view = render(html`<${KeeperGiftWindows} keeper=${giver} linked=${true} />`)
    fireEvent.click(await view.findByRole('button', { name: /vesper의 창문 맞춰 보기/ }))
    await waitFor(() => expect(unblock).toBeTypeOf('function'))
    await act(async () => { firstSession = false; bumpSessionEpoch() })
    expect(await view.findByText(/아직 주고받은 아이템이 없습니다/)).toBeTruthy()
    await act(async () => { unblock?.(response('vesper', [other])) })
    expect(view.queryByRole('button', { name: '내 창문만 보기' })).toBeNull()
  })

  it('starts on the recipient half and does not fetch an inaccessible Keeper', async () => {
    const fetcher = vi.fn(async () => response('vesper', [other]))
    vi.stubGlobal('fetch', fetcher)
    const view = render(html`<${KeeperGiftWindows} keeper=${recipient} linked=${true} />`)
    expect(await view.findByRole('button', { name: /lumen의 창문 맞춰 보기/ })).toBeTruthy()
    view.rerender(html`<${KeeperGiftWindows} keeper=${{ ...giver, ownership: { kind: 'person', ownerAccountId: 'other' } }} linked=${true} />`)
    expect(view.getByText('이 Keeper의 선물 엽서를 열 권한이 없습니다.')).toBeTruthy()
    expect(fetcher).toHaveBeenCalledTimes(1)
  })
})
