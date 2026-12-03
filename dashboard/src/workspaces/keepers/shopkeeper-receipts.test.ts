import { html } from 'htm/preact'
import { act, cleanup, fireEvent, render, waitFor } from '@testing-library/preact'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { makeSignedInSession } from '../../test-support/auth-session'
import { ShopkeeperPortrait } from './shopkeeper-receipts'

const lumen = { name: 'lumen', ownership: { kind: 'operator' } } as const
const crown = { seq: 7, item: 'crown', amount_milli: '2450', at: '2026-11-30T23:09:18Z' }
const another = { ...crown, seq: 12, amount_milli: '97000' }
const lantern = { ...crown, seq: 18, item: 'lantern', amount_milli: '0' }
const path = '/api/v1/keepers/lumen/shop-receipts'
const trigger = { name: /상점 주인.*영수증 서랍/ }
const page = (keeper = lumen) => html`<${ShopkeeperPortrait} keeper=${keeper} />`
const reply = (receipts: unknown[], keeper = lumen.name as string) => Response.json({ keeper, receipts })

describe('shopkeeper receipt drawer', () => {
  beforeEach(() => { resetAuthStateForTests(); authSession.value = makeSignedInSession({ role: 'admin' }) })
  afterEach(() => { cleanup(); vi.unstubAllGlobals(); resetAuthStateForTests() })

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

  it('leaves the drawer empty when the buyer has no purchase', async () => {
    vi.stubGlobal('fetch', () => Promise.resolve(reply([])))
    const view = render(page())
    fireEvent.click(view.getByRole('button', trigger))
    await view.findByText('아직 이 Keeper의 구매 영수증이 없습니다.')
    expect(view.queryByRole('article')).toBeNull()
  })

  it.each([
    ['another buyer', () => reply([crown], 'vela')],
    ['a missing payment', () => reply([{ ...crown, amount_milli: null }])],
    ['an unknown item', () => reply([{ ...crown, item: 'fake' }])],
    ['a duplicate ledger sequence', () => reply([crown, crown])],
  ])('withholds an invalid receipt for %s', async (_why, response) => {
    vi.stubGlobal('fetch', () => Promise.resolve(response()))
    const view = render(page())
    fireEvent.click(view.getByRole('button', trigger))
    await view.findByRole('alert')
    expect(view.queryByRole('article')).toBeNull()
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
