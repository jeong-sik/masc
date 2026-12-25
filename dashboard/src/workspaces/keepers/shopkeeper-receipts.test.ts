import { html } from '../../lib/html'
import { act, cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { observerHeaders } from '../../../fixtures/observer/headers'
import { resetObserverStateForTests, startObserverStream, subscribeObserverFrames, viewProvenance } from '../../core/observer'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { makeSignedInSession } from '../../test-support/auth-session'
import { ShopkeeperPortrait } from './shopkeeper-receipts'

const lumen = { name: 'lumen', ownership: { kind: 'operator' } } as const
const crown = { seq: 7, item: 'crown', amount_milli: '2450', at: '2026-11-30T23:09:18Z' }
const another = { ...crown, seq: 12, amount_milli: '97000' }
const lantern = { ...crown, seq: 18, item: 'lantern', amount_milli: '0' }
const path = '/api/v1/keepers/lumen/shop-receipts'
const trigger = { name: /^상점 주인 영수증 서랍 (열기|닫기)$/ }
const page = (keeper = lumen) => html`<${ShopkeeperPortrait} keeper=${keeper} />`
const reply = (receipts: unknown[], keeper = lumen.name as string) => Response.json({ keeper, receipts, next_before_seq: null })

async function openObserver() {
  let writer!: ReadableStreamDefaultController<Uint8Array>
  let sequence = 0
  const stream = new ReadableStream<Uint8Array>({ start(controller) { writer = controller } })
  void startObserverStream({
    autoReconnect: false,
    fetchImpl: async () => new Response(stream, { headers: observerHeaders }),
  })
  await waitFor(() => expect(viewProvenance.value).toBe('LIVE SSE'))
  return async (dataset: string, count = 1) => {
    const last = String(sequence + count)
    const delivered = new Promise<void>(resolve => {
      const unsubscribe = subscribeObserverFrames(frame => {
        if (frame.id === last) { unsubscribe(); resolve() }
      })
    })
    const wire = Array.from({ length: count }, () =>
      `id: ${++sequence}\nevent: workspace_dataset_changed\ndata: ${JSON.stringify({ type: 'workspace_dataset_changed', dataset })}\n\n`).join('')
    writer.enqueue(new TextEncoder().encode(wire))
    await act(async () => { await delivered })
  }
}

describe('shopkeeper receipt drawer', () => {
  beforeEach(() => { resetAuthStateForTests(); authSession.value = makeSignedInSession({ role: 'admin' }) })
  afterEach(() => { cleanup(); resetObserverStateForTests(); vi.unstubAllGlobals(); resetAuthStateForTests() })

  it('reads only when opened and prints each historical purchase using its own item and price', async () => {
    const get = vi.fn(() => Promise.resolve(reply([lantern, another, crown])))
    vi.stubGlobal('fetch', get)
    const view = render(page())
    expect(get).not.toHaveBeenCalled()
    fireEvent.click(view.getByRole('button', trigger))
    const first = await view.findByRole('article', { name: '영수증 18' })
    expect(first.textContent).toContain('등불')
    expect(first.textContent).toContain('0.000 C')
    expect(first.querySelector('[data-slot]')?.getAttribute('data-slot')).toBe('hand')
    expect(get).toHaveBeenCalledWith(path, expect.objectContaining({ cache: 'no-store', method: 'GET' }))

    const picker = view.getByRole('combobox', { name: '지난 영수증' })
    fireEvent.change(picker, { target: { value: '7' } })
    const historical = view.getByRole('article', { name: '영수증 7' })
    expect(historical.textContent).toContain('왕관')
    expect(historical.textContent).toContain('2.450 C')
    expect(historical.querySelector('time')?.dateTime).toBe(crown.at)
    expect(historical.querySelector('[data-slot]')?.getAttribute('data-slot')).toBe('head')
    fireEvent.change(picker, { target: { value: '12' } })
    expect(view.getByRole('article', { name: '영수증 12' }).textContent).toContain('97.000 C')
    fireEvent.click(view.getByRole('button', trigger))
    expect(view.queryByRole('article')).toBeNull()
    fireEvent.click(view.getByRole('button', trigger))
    await view.findByRole('article', { name: '영수증 18' })
    expect(get).toHaveBeenCalledTimes(2)
  })

  it('reads only the requested older page and can return to the newest receipts', async () => {
    const first = () => Response.json({ keeper: lumen.name, receipts: [lantern, another], next_before_seq: 12 })
    const older = () => Response.json({ keeper: lumen.name, receipts: [crown], next_before_seq: null })
    const get = vi.fn((url: string) => Promise.resolve(url === `${path}?before_seq=12` ? older() : first()))
    vi.stubGlobal('fetch', get)

    const view = render(page())
    fireEvent.click(view.getByRole('button', trigger))
    await view.findByRole('article', { name: '영수증 18' })
    expect(get).toHaveBeenCalledTimes(1)
    fireEvent.click(view.getByRole('button', { name: '이전 영수증' }))
    await view.findByRole('article', { name: '영수증 7' })
    expect(get).toHaveBeenLastCalledWith(`${path}?before_seq=12`, expect.objectContaining({ cache: 'no-store' }))
    expect(view.queryByRole('button', { name: '이전 영수증' })).toBeNull()
    fireEvent.click(view.getByRole('button', { name: '최근 영수증' }))
    await view.findByRole('article', { name: '영수증 18' })
    expect(get).toHaveBeenCalledTimes(3)
  })

  it('keeps the requested older page on retry after a new purchase arrives', async () => {
    const replies = [
      Response.json({ keeper: 'lumen', receipts: [lantern, another], next_before_seq: another.seq }),
      Response.json({ error: 'candle_receipts_rebuilding' }, { status: 503 }),
      reply([crown]),
      reply([{ ...lantern, seq: 22 }, lantern]),
    ]
    const get = vi.fn(async (_url: string) => replies.shift()!)
    vi.stubGlobal('fetch', get)
    const view = render(page())
    fireEvent.click(view.getByRole('button', trigger))
    await view.findByRole('article', { name: '영수증 18' })
    fireEvent.click(view.getByRole('button', { name: '이전 영수증' }))
    expect((await view.findByRole('alert')).textContent).toContain('영수증 이력을 복구하고 있습니다.')
    expect(view.queryByRole('article')).toBeNull()
    expect(view.queryByText('아직 이 Keeper의 구매 영수증이 없습니다.')).toBeNull()
    fireEvent.click(view.getByRole('button', { name: '구매 영수증 다시 불러오기' }))
    await view.findByRole('article', { name: '영수증 7' })
    fireEvent.click(view.getByRole('button', { name: '최근 영수증' }))
    await view.findByRole('article', { name: '영수증 22' })
    expect(get.mock.calls.map(([url]) => url)).toEqual([path, path + '?before_seq=12', path + '?before_seq=12', path])
  })

  it('withholds a previously empty observation while its projection is rebuilding', async () => {
    const announce = await openObserver()
    const get = vi.fn().mockResolvedValueOnce(reply([]))
      .mockResolvedValueOnce(Response.json({ error: 'candle_receipts_rebuilding' }, { status: 503 }))
      .mockResolvedValueOnce(reply([crown]))
    vi.stubGlobal('fetch', get)
    const view = render(page())
    fireEvent.click(view.getByRole('button', trigger))
    await view.findByText('아직 이 Keeper의 구매 영수증이 없습니다.')
    await announce('candle_shop_receipts')
    await view.findByRole('alert')
    expect(view.queryByText('아직 이 Keeper의 구매 영수증이 없습니다.')).toBeNull()
    await announce('candle_ledger')
    expect(get).toHaveBeenCalledTimes(2)
    await announce('candle_shop_receipts')
    await view.findByRole('article', { name: '영수증 7' })
  })

  it('ignores wallet grants and reads the open page when the receipt projection changes', async () => {
    const announce = await openObserver()
    const get = vi.fn()
      .mockResolvedValueOnce(Response.json({ keeper: lumen.name, receipts: [lantern], next_before_seq: 18 }))
      .mockResolvedValueOnce(reply([crown]))
      .mockResolvedValueOnce(reply([crown]))
    vi.stubGlobal('fetch', get)
    const view = render(page())
    fireEvent.click(view.getByRole('button', trigger))
    await view.findByRole('article', { name: '영수증 18' })
    await announce('candle_ledger', 100)
    view.rerender(html`<${ShopkeeperPortrait} keeper=${{ ...lumen, candle_account_revision: '100' }} />`)
    expect(get).toHaveBeenCalledTimes(1)
    fireEvent.click(view.getByRole('button', { name: '이전 영수증' }))
    await view.findByRole('article', { name: '영수증 7' })
    await announce('candle_shop_receipts')
    expect(get.mock.calls.map(([url]) => url)).toEqual([path, path + '?before_seq=18', path + '?before_seq=18'])
    fireEvent.click(view.getByRole('button', trigger))
    await announce('candle_shop_receipts')
    expect(get).toHaveBeenCalledTimes(3)
  })

  it('leaves the drawer empty when the buyer has no purchase', async () => {
    vi.stubGlobal('fetch', () => Promise.resolve(reply([])))
    const view = render(page())
    fireEvent.click(view.getByRole('button', trigger))
    await view.findByText('아직 이 Keeper의 구매 영수증이 없습니다.')
    expect(view.queryByRole('article')).toBeNull()
  })

  it.each([
    ['missing continuation', () => Response.json({ keeper: 'lumen', receipts: [crown] })],
    ['incorrect continuation', () => Response.json({ keeper: 'lumen', receipts: [crown], next_before_seq: 9 })],
    ['another buyer', () => reply([crown], 'vela')],
    ['a missing payment', () => reply([{ ...crown, amount_milli: null }])],
    ['an unknown item', () => reply([{ ...crown, item: 'fake' }])],
    ['a duplicate ledger sequence', () => reply([crown, crown])],
    ['an impossible calendar date', () => reply([{ ...crown, at: '2026-02-31T00:00:00Z' }])],
    ['a short date', () => reply([{ ...crown, at: '0' }])],
    ['a UTC offset', () => reply([{ ...crown, at: '2026-11-30T23:09:18+00:00' }])],
    ['fractional seconds', () => reply([{ ...crown, at: '2026-11-30T23:09:18.250Z' }])],
  ])('withholds an invalid receipt for %s', async (_why, response) => {
    vi.stubGlobal('fetch', () => Promise.resolve(response()))
    const view = render(page())
    fireEvent.click(view.getByRole('button', trigger))
    await view.findByRole('alert')
    expect(view.queryByRole('article')).toBeNull()
  })

  it('keeps the last receipt during a transient refresh failure and clears it when access is denied', async () => {
    const announce = await openObserver()
    const receipts = vi.fn()
      .mockResolvedValueOnce(reply([crown]))
      .mockResolvedValueOnce(Response.json({ error: 'temporary failure' }, { status: 500 }))
      .mockResolvedValueOnce(Response.json({ error: 'access denied' }, { status: 403 }))
    vi.stubGlobal('fetch', (url: string) => url === '/api/v1/auth/whoami'
      ? Promise.resolve(Response.json({ principal: { kind: 'human', id: 'acct-admin-1' }, role: 'admin' }))
      : receipts())
    const view = render(page())
    fireEvent.click(view.getByRole('button', trigger))
    await view.findByRole('article', { name: '영수증 7' })
    await announce('candle_shop_receipts')
    const alert = await view.findByRole('alert')
    expect(alert.textContent).toContain('마지막 조회 표시 중')
    expect(view.getByRole('article', { name: '영수증 7' })).toBeTruthy()
    fireEvent.click(view.getByRole('button', { name: '구매 영수증 다시 불러오기' }))
    await waitFor(() => {
      expect(view.getByRole('alert').textContent).not.toContain('마지막 조회 표시 중')
      expect(view.queryByRole('article')).toBeNull()
    })
    expect(receipts).toHaveBeenCalledTimes(3)
  })

  it('keeps the shop facts under the counter whether or not the viewer may open the drawer', () => {
    vi.stubGlobal('fetch', vi.fn())
    const facts = html`<p data-testid="facts">가격 정책 fixed</p>`
    const owner = render(html`<${ShopkeeperPortrait} keeper=${lumen}>${facts}</${ShopkeeperPortrait}>`)
    expect(owner.getByRole('button', trigger)).toBeTruthy()
    expect(owner.getByTestId('facts')).toBeTruthy()
    owner.unmount()
    const stranger = { name: 'vela', ownership: { kind: 'person', ownerAccountId: 'different' } } as const
    authSession.value = makeSignedInSession({ role: 'worker' })
    const visitor = render(html`<${ShopkeeperPortrait} keeper=${stranger}>${facts}</${ShopkeeperPortrait}>`)
    expect(visitor.queryByRole('button', trigger)).toBeNull()
    expect(visitor.getByRole('img', { name: 'Candle 상점 주인의 초상화' })).toBeTruthy()
    expect(visitor.getByTestId('facts')).toBeTruthy()
  })

  it('clears the previous drawer on session change and ignores late reads', async () => {
    let answer!: (r: Response) => void
    const fetch = vi.fn(() => new Promise<Response>(resolve => { answer = resolve }))
    vi.stubGlobal('fetch', fetch)
    const view = render(page())
    fireEvent.click(view.getByRole('button', trigger))
    await waitFor(() => expect(fetch).toHaveBeenCalledOnce())
    act(() => { bumpSessionEpoch(); authSession.value = makeSignedInSession({ role: 'worker' }) })
    view.rerender(html`<${ShopkeeperPortrait} keeper=${{ name: 'vela', ownership: { kind: 'person', ownerAccountId: 'different' } }} />`)
    await act(async () => { answer(reply([crown])); await Promise.resolve() })
    expect(view.queryByRole('button', trigger)).toBeNull()
    expect(view.queryByRole('article')).toBeNull()
    expect(fetch).toHaveBeenCalledTimes(1)
  })
})
