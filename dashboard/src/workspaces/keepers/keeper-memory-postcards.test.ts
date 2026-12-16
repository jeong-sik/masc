import { html } from '../../lib/html'
import { cleanup, fireEvent, render, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { resetRouterForTests } from '../../routes/router'
import { KeeperMemoryTab } from './keeper-memory-tab'
import { makeSignedInSession } from '../../test-support/auth-session'
import { isKeeperMemoryFactsGqlUrl, keeperMemoryFactsFromLegacy } from '../../test-support/keeper-memory-graphql'
import { isKeeperPersonalMemoryGqlUrl, keeperPersonalMemoryFromLegacy } from '../../test-support/keeper-personal-memory-graphql'
import { RoutedScreen } from '../../test-support/routed-screen'
import { KeeperPersonalMemory } from './keeper-personal-memory'
import { memoryPostcardsPath } from './keeper-memory-postcards-api'
import type { KeeperOwnership } from './types'

const keeper = 'lumen'
const facts = ['a', 'b'].map((digit, i) => ({
  memory_id: `sha256-personal:${digit.repeat(64)}`,
  account: { kind: 'discord_user', version: 1, user_id: '101' },
  account_name: null, server_name: null, channel_name: null,
  conversation: { kind: 'discord', guild_id: null, channel_id: '102' },
  claim: i === 0 ? 'The blue seal on a gift of moth wings.' : 'The chapel under a red eclipse.',
  first_seen: 1, last_seen: i + 2, evidence_message_ids: ['103'],
}))
const fact = facts[0]!
const collection = memoryPostcardsPath(keeper, fact.memory_id)
const inventory = (ids: string[] = [], selected: string | null = null) => ({
  selected_version_id: selected, versions: ids.map(version_id => ({ version_id })),
})
const json = (data: unknown, status = 200) =>
  new Response(JSON.stringify(data), { status, headers: { 'Content-Type': 'application/json' } })

function openMemory(ownership: KeeperOwnership = { kind: 'operator' }) {
  const view = render(html`<${KeeperPersonalMemory}
    keeperName=${keeper} ownership=${ownership} onRetracted=${vi.fn()} />`)
  const disclosure = view.getByTestId('personal-memory-disclosure') as HTMLDetailsElement
  disclosure.open = true
  fireEvent(disclosure, new Event('toggle'))
  return view
}

function serve(f: (url: string, init?: RequestInit) => Response | Promise<Response>) {
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = String(input)
    if (isKeeperPersonalMemoryGqlUrl(url)) {
      return json(keeperPersonalMemoryFromLegacy({ keeper, present: true, revision: 1, facts }))
    }
    return f(url, init)
  }))
}

describe('memory postcards', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    bumpSessionEpoch()
    authSession.value = makeSignedInSession({ role: 'admin' })
  })

  afterEach(() => {
    cleanup()
    vi.unstubAllGlobals()
    resetRouterForTests()
  })

  it('draws for the chosen memory, keeps one version and reopens it after a redraw', async () => {
    const ids: string[] = []
    let saved: string | null = null
    const reads: string[] = []
    serve((url, init) => {
      if (url === collection && init?.method === 'GET') {
        expect(init.cache).toBe('no-store')
        reads.push(url)
      } else {
        expect(init?.method).toBe('POST')
        const body = JSON.parse(String(init?.body))
        expect(Object.keys(body)).toEqual(['version_id'])
        expect(new Headers(init?.headers).get('x-masc-csrf-token')).toBeTruthy()
        if (url === collection) ids.push(body.version_id)
        else if (url === `${collection}/selected` && ids.includes(body.version_id)) saved = body.version_id
        else throw new Error(`unexpected request ${url}`)
      }
      return json(inventory(ids, saved))
    })

    const view = openMemory()
    const open = within((await view.findByText(fact.claim)).closest('tr')!).getByRole('button', { name: '엽서' })
    expect(reads).toHaveLength(0)
    fireEvent.click(open)
    const draw = await view.findByRole('button', { name: '엽서 그리기' })
    expect(ids).toEqual([])
    fireEvent.click(draw)
    const first = (await view.findByRole('img')).getAttribute('src')
    expect(first).toBe(`${collection}/${ids[0]}/image`)
    expect(saved).toBeNull()
    fireEvent.click(view.getByRole('button', { name: '이 판본 보관' }))
    await view.findByRole('option', { name: /보관 중/ })

    fireEvent.click(view.getByRole('button', { name: '다시 그리기' }))
    await waitFor(() => expect(view.getByRole('img').getAttribute('src')).toBe(`${collection}/${ids[1]}/image`))
    expect(saved).toBe(ids[0])
    expect(ids[1]).not.toBe(ids[0])
    fireEvent.click(view.getByRole('button', { name: '엽서 닫기' }))
    expect(view.queryByRole('img')).toBeNull()
    fireEvent.click(open)
    expect((await view.findByRole('img')).getAttribute('src')).toBe(first)
    expect(reads).toHaveLength(2)
    fireEvent.input(view.getByRole('combobox'), { target: { value: ids[1] } })
    await waitFor(() => expect(view.getByRole('img').getAttribute('src')).toBe(`${collection}/${ids[1]}/image`))
  })

  it('opens only a current, authorized memory from a link, without generating', async () => {
    const routes: string[] = []
    serve((url, init) => {
      if (url.includes('/postcards')) {
        routes.push(url)
        expect(init?.method).toBe('GET')
        return json(inventory())
      }
      return json({}, 404)
    })
    const link = (id: string, targetKeeper = keeper) =>
      resetRouterForTests(`#/keepers/${targetKeeper}/memory?postcard=${encodeURIComponent(id)}`)
    link(fact.memory_id, 'different-keeper')
    const view = render(html`<${RoutedScreen} screen=${KeeperMemoryTab} keeperName=${keeper} ownership=${{ kind: 'operator' }} />`)
    expect(view.queryByTestId('personal-memory-disclosure')).toBeNull()
    link(fact.memory_id)
    await view.findByRole('button', { name: '엽서 그리기' })
    fireEvent.click(view.getByRole('button', { name: '엽서 닫기' }))
    await waitFor(() => expect(view.queryByRole('region', { name: '기억 엽서' })).toBeNull())
    link(facts[1]!.memory_id)
    const panel = await view.findByRole('region', { name: '기억 엽서' })
    expect(within(panel).getByText(facts[1]!.claim)).toBeTruthy()
    await within(panel).findByRole('button', { name: '엽서 그리기' })
    link(`sha256-personal:${'f'.repeat(64)}`)
    await view.findByText('이 엽서에 연결된 기억을 현재 목록에서 찾을 수 없습니다.')
    expect(routes).toEqual([collection, memoryPostcardsPath(keeper, facts[1]!.memory_id)])
  })

  it('picks ordinary Keeper memories without reading personal facts or generating on navigation', async () => {
    const ordinary = ['c', 'd'].map((hex, index) => ({
      memory_id: `sha256:${hex.repeat(64)}`, claim: ['A moon made of glass.', 'A candle in the library.'][index]!,
      first_seen: 1, last_seen: index + 2, category: 'story',
    }))
    const requests: { url: string; method: string }[] = []
    let acceptedId = ''
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      requests.push({ url, method: init?.method ?? 'GET' })
      if (isKeeperMemoryFactsGqlUrl(url)) return json(keeperMemoryFactsFromLegacy({
        ordinary: { present: true, revision: 1, facts: ordinary }, source_bound: { present: false },
      }, keeper))
      if (url.endsWith('/postcards')) {
        if (init?.method !== 'POST') return json(inventory())
        const body = JSON.parse(String(init.body))
        expect(Object.keys(body)).toEqual(['version_id'])
        acceptedId = body.version_id
        return json(inventory([acceptedId]))
      }
      return json({}, 404)
    }))
    const first = ordinary[0]!
    const second = ordinary[1]!
    resetRouterForTests(`#/keepers/${keeper}/memory?postcard=${encodeURIComponent(first.memory_id)}`)
    const view = render(html`<${RoutedScreen} screen=${KeeperMemoryTab} keeperName=${keeper} ownership=${{ kind: 'operator' }} />`)
    const firstPanel = await view.findByRole('region', { name: '기억 엽서' })
    expect(within(firstPanel).getByText(first.claim)).toBeTruthy()
    await within(firstPanel).findByRole('button', { name: '엽서 그리기' })
    expect((view.getByTestId('personal-memory-disclosure') as HTMLDetailsElement).open).toBe(false)
    fireEvent.click(view.getByRole('button', { name: '기억 하나 골라 보기' }))
    const secondPanel = await view.findByRole('region', { name: '기억 엽서' })
    expect(within(secondPanel).getByText(second.claim)).toBeTruthy()
    expect(requests.every(r => r.method === 'GET')).toBe(true)
    fireEvent.click(await within(secondPanel).findByRole('button', { name: '엽서 그리기' }))
    const expected = `/api/v1/keepers/${keeper}/memory/${encodeURIComponent(second.memory_id)}/postcards`
    expect((await within(secondPanel).findByRole('img')).getAttribute('src')).toBe(`${expected}/${acceptedId}/image`)
    expect(requests.filter(r => r.method === 'POST')).toEqual([{ url: expected, method: 'POST' }])
    expect(requests.some(r => isKeeperPersonalMemoryGqlUrl(r.url))).toBe(false)
  })

  it('reuses the version id after a lost response, even after closing the panel', async () => {
    const ids: string[] = []
    serve((_url, init) => {
      if (init?.method === 'GET') return json(inventory())
      const { version_id } = JSON.parse(String(init?.body))
      ids.push(version_id)
      if (ids.length === 1) throw new TypeError('연결 끊김')
      return json(inventory([version_id]))
    })
    const view = openMemory()
    const open = within((await view.findByText(fact.claim)).closest('tr')!).getByRole('button', { name: '엽서' })
    fireEvent.click(open)
    fireEvent.click(await view.findByRole('button', { name: '엽서 그리기' }))
    await view.findByText('연결 끊김')
    fireEvent.click(view.getByRole('button', { name: '엽서 닫기' }))
    fireEvent.click(open)
    fireEvent.click(await view.findByRole('button', { name: '같은 요청 다시 시도' }))
    await view.findByRole('img')
    expect(ids).toHaveLength(2)
    expect(ids[1]).toBe(ids[0])
  })

  it('keeps the gallery readable when a personal Keeper owner cannot draw', async () => {
    const ownerAccountId = 'acct-person-postcards'
    authSession.value = makeSignedInSession({ role: 'worker', accountId: ownerAccountId })
    const saved = '10a7f580-8c29-424b-9b4b-bcdc564468cb'
    serve((url, init) => {
      if (url !== collection) return json({}, 404)
      if (init?.method === 'POST') return json({ error: 'generation_not_permitted' }, 403)
      return json(inventory([saved], saved))
    })
    const view = openMemory({ kind: 'person', ownerAccountId })
    fireEvent.click(within((await view.findByText(fact.claim)).closest('tr')!).getByRole('button', { name: '엽서' }))
    fireEvent.click(await view.findByRole('button', { name: '다시 그리기' }))

    await view.findByText('이 Keeper의 엽서를 그릴 권한이 없습니다.')
    expect(view.getByRole('img').getAttribute('src')).toBe(`${collection}/${saved}/image`)
    expect(view.queryByRole('button', { name: '같은 요청 다시 시도' })).toBeNull()
  })

  it.each([
    ['generation_outcome_unknown', 409], ['invalid_generated_image', 502],
  ] as const)('starts a new edition only on explicit draw after %s', async (code, status) => {
    const saved = '10a7f580-8c29-424b-9b4b-bcdc564468cb'
    const requests: string[] = []
    serve((url, init) => {
      if (url !== collection) return json({}, 404)
      if (init?.method !== 'POST') return json(inventory([saved], saved))
      const { version_id } = JSON.parse(String(init.body))
      requests.push(version_id)
      return requests.length === 1 ? json({ error: code }, status) : json(inventory([saved, version_id], saved))
    })
    const view = openMemory()
    fireEvent.click(within((await view.findByText(fact.claim)).closest('tr')!).getByRole('button', { name: '엽서' }))
    fireEvent.click(await view.findByRole('button', { name: '다시 그리기' }))
    await view.findByText('이 요청의 엽서를 확인할 수 없습니다. 다시 그리기를 누르면 새 요청을 보냅니다.')
    expect(requests).toHaveLength(1)
    expect(view.queryByRole('button', { name: '같은 요청 다시 시도' })).toBeNull()
    expect(view.getByRole('img').getAttribute('src')).toBe(`${collection}/${saved}/image`)
    fireEvent.click(view.getByRole('button', { name: '다시 그리기' }))
    await waitFor(() => expect(requests).toHaveLength(2))
    expect(requests[1]).not.toBe(requests[0])
  })

  it('refreshes the gallery when the chosen edition is no longer available', async () => {
    const saved = '10a7f580-8c29-424b-9b4b-bcdc564468cb'
    const preview = '657ac617-0408-44c6-801c-a1263ad9faa0'
    let versionGone = false
    serve((url, init) => {
      if (url === `${collection}/selected` && init?.method === 'POST') {
        versionGone = true
        return json({ error: 'version_not_found' }, 404)
      }
      if (url === collection) return json(inventory(versionGone ? [saved] : [saved, preview], saved))
      return json({}, 404)
    })
    const view = openMemory()
    fireEvent.click(within((await view.findByText(fact.claim)).closest('tr')!).getByRole('button', { name: '엽서' }))
    fireEvent.input(await view.findByRole('combobox'), { target: { value: preview } })
    fireEvent.click(await view.findByRole('button', { name: '이 판본 보관' }))

    await view.findByText('이 판본을 찾을 수 없습니다.')
    expect((await view.findByRole('img')).getAttribute('src')).toBe(`${collection}/${saved}/image`)
    expect(view.getAllByRole('option')).toHaveLength(1)
  })

  it.each(['memory', 'account'] as const)('discards late writes after a change of %s', async change => {
    let finish!: () => void
    serve((_url, init) => {
      if (init?.method === 'GET') return json(inventory())
      const { version_id } = JSON.parse(String(init?.body))
      return new Promise(resolve => { finish = () => resolve(json(inventory([version_id]))) })
    })
    const view = openMemory()
    const open = within((await view.findByText(fact.claim)).closest('tr')!).getByRole('button', { name: '엽서' })
    fireEvent.click(open)
    fireEvent.click(await view.findByRole('button', { name: '엽서 그리기' }))
    await waitFor(() => expect(finish).toBeTypeOf('function'))
    if (change === 'memory') {
      const next = within(view.getByText(facts[1]!.claim).closest('tr')!).getByRole('button', { name: '엽서' })
      fireEvent.click(next)
      await view.findByRole('button', { name: '엽서 그리기' })
    } else {
      authSession.value = makeSignedInSession({ role: 'worker' })
      bumpSessionEpoch()
      await waitFor(() => expect(view.queryByRole('region', { name: '기억 엽서' })).toBeNull())
    }
    finish()
    await waitFor(() => expect(view.queryByRole('img')).toBeNull())
    if (change === 'account') expect(view.queryByText(fact.claim)).toBeNull()
  })
})
