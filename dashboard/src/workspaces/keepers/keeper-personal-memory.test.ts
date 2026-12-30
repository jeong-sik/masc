import { html } from '../../lib/html'
import { cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { makeSignedInSession } from '../../test-support/auth-session'
import { isKeeperPersonalMemoryGqlUrl, keeperPersonalMemoryFromLegacy } from '../../test-support/keeper-personal-memory-graphql'
import { resourceCache } from '../../core/resource-cache'
import { resetShellStateForTests, shellToasts } from '../../shell/shell-state'
import { KeeperPersonalMemory } from './keeper-personal-memory'
import { decodeKeeperPersonalMemory } from './keeper-personal-memory-api'

const KEEPER = 'code-reviewer-sister'
const MEMORY_ID = `sha256-personal:${'a'.repeat(64)}`

const row = {
  memory_id: MEMORY_ID,
  account: { kind: 'discord_user', version: 1, user_id: '900000000000000001' },
  account_name: 'person one',
  server_name: null,
  channel_name: null,
  conversation: { kind: 'discord', guild_id: '900000000000000003', channel_id: '900000000000000002' },
  claim: 'reply to this account in Korean',
  first_seen: 1_700_000_000.5,
  last_seen: 1_700_000_100,
  evidence_message_ids: ['900000000000000004'],
}

const inventory = (facts: unknown[]) => ({ keeper: KEEPER, present: true, revision: 4, facts })

describe('personal memory decoding', () => {
  it('reads the closed server shape', () => {
    expect(decodeKeeperPersonalMemory(inventory([row]), KEEPER)).toEqual(inventory([row]))
    expect(decodeKeeperPersonalMemory({ keeper: KEEPER, present: false }, KEEPER))
      .toEqual({ keeper: KEEPER, present: false })
  })

  it('rejects what it does not know instead of defaulting it', () => {
    const rejected: unknown[] = [
      inventory([{ ...row, display_name: 'nickname' }]),
      inventory([{ ...row, account: { ...row.account, kind: 'slack_user' } }]),
      inventory([{ ...row, account: { ...row.account, version: 2 } }]),
      inventory([{ ...row, memory_id: `sha256:${'a'.repeat(64)}` }]),
      inventory([{ ...row, evidence_message_ids: [] }]),
      { keeper: KEEPER, present: true, revision: 4 },
      { keeper: 'another-keeper', present: false },
    ]
    for (const raw of rejected) expect(() => decodeKeeperPersonalMemory(raw, KEEPER)).toThrow()
  })
})

describe('personal memory section', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    bumpSessionEpoch()
    resetShellStateForTests()
    resourceCache.clearAll()
    authSession.value = makeSignedInSession({ role: 'admin' })
  })

  afterEach(() => {
    cleanup()
    resetShellStateForTests()
    vi.restoreAllMocks()
    vi.unstubAllGlobals()
  })

  it('reads only when opened, and retracts only after a reason is confirmed', async () => {
    const json = (data: unknown) =>
      new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } })
    let held = [row]
    let reads = 0
    const retractions: { plan_id: string; retractions: unknown }[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (isKeeperPersonalMemoryGqlUrl(url)) {
        reads += 1
        return json(keeperPersonalMemoryFromLegacy(inventory(held)))
      }
      if (url.endsWith('/memory/retractions')) {
        const body = JSON.parse(String(init?.body))
        retractions.push(body)
        held = []
        return json({
          ok: true, keeper: KEEPER, plan_id: body.plan_id,
          retractions: [{
            memory_id: MEMORY_ID, outcome: 'retracted', revision: 8,
            removed_memory_ids: [MEMORY_ID], support_invalidations: [],
          }],
        })
      }
      throw new Error(`unexpected request: ${url}`)
    }))
    const onRetracted = vi.fn()
    const view = render(html`<${KeeperPersonalMemory} keeperName=${KEEPER} ownership=${{ kind: 'operator' }} onRetracted=${onRetracted} />`)
    expect(reads).toBe(0)

    const disclosure = view.getByTestId('personal-memory-disclosure') as HTMLDetailsElement
    disclosure.open = true
    fireEvent(disclosure, new Event('toggle'))
    await view.findByText(row.claim)
    expect(view.getByText('Discord 사용자 person one (900000000000000001)')).toBeTruthy()

    fireEvent.click(view.getByRole('button', { name: '철회' }))
    fireEvent.click(view.getByRole('button', { name: '철회 확정' }))
    expect((await view.findByRole('alert')).textContent).toContain('철회 사유를 입력하세요.')
    expect(retractions).toHaveLength(0)

    fireEvent.input(view.getByLabelText('개인 기억 철회 사유'), { target: { value: 'asked to forget' } })
    fireEvent.click(view.getByRole('button', { name: '철회 확정' }))
    await waitFor(() => expect(onRetracted).toHaveBeenCalledTimes(1))
    expect(retractions[0]?.retractions).toEqual([{ memory_id: MEMORY_ID, reason: 'asked to forget' }])
    expect(shellToasts.value.some((t) => t.message === '개인 기억을 철회했습니다.')).toBe(true)
    await view.findByText('개인 fact 없음')
    expect(view.queryByText(row.claim)).toBeNull()
  })

  it('reads without an ETag cache and reports a retraction sent before closing', async () => {
    const json = (data: unknown) =>
      new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } })
    const caches: (RequestCache | undefined)[] = []
    let answer: (response: Response) => void = () => {}
    const sent: { plan_id: string }[] = []
    vi.stubGlobal('fetch', vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (isKeeperPersonalMemoryGqlUrl(url)) {
        caches.push(init?.cache)
        return Promise.resolve(json(keeperPersonalMemoryFromLegacy(inventory([row]))))
      }
      if (url.endsWith('/memory/retractions')) {
        sent.push(JSON.parse(String(init?.body)))
        return new Promise<Response>((resolve) => { answer = resolve })
      }
      return Promise.reject(new Error(`unexpected request: ${url}`))
    }))
    const onRetracted = vi.fn()
    const view = render(html`<${KeeperPersonalMemory} keeperName=${KEEPER} ownership=${{ kind: 'operator' }} onRetracted=${onRetracted} />`)
    const disclosure = view.getByTestId('personal-memory-disclosure') as HTMLDetailsElement
    disclosure.open = true
    fireEvent(disclosure, new Event('toggle'))
    await view.findByText(row.claim)
    expect(caches).toEqual(['no-store'])

    fireEvent.click(view.getByRole('button', { name: '철회' }))
    fireEvent.input(view.getByLabelText('개인 기억 철회 사유'), { target: { value: 'asked to forget' } })
    fireEvent.click(view.getByRole('button', { name: '철회 확정' }))
    await waitFor(() => expect(sent).toHaveLength(1))

    disclosure.open = false
    fireEvent(disclosure, new Event('toggle'))
    await waitFor(() => expect(view.queryByText(row.claim)).toBeNull())
    answer(json({
      ok: true, keeper: KEEPER, plan_id: sent[0]?.plan_id,
      retractions: [{
        memory_id: MEMORY_ID, outcome: 'retracted', revision: 8,
        removed_memory_ids: [MEMORY_ID], support_invalidations: [],
      }],
    }))

    await waitFor(() => expect(onRetracted).toHaveBeenCalledTimes(1))
    expect(shellToasts.value.some((t) => t.message === '개인 기억을 철회했습니다.')).toBe(true)
  })

  it.each(['snapshot_pending', 'append_unconfirmed'] as const)(
    'keeps recovery evidence after closing the list for %s',
    async (code) => {
      const json = (data: unknown, status = 200) =>
        new Response(JSON.stringify(data), { status, headers: { 'Content-Type': 'application/json' } })
      let writes = 0
      let reads = 0
      let revision = 4
      const onRetracted = vi.fn()
      vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
        const url = String(input)
        if (isKeeperPersonalMemoryGqlUrl(url)) {
          reads += 1
          return json(keeperPersonalMemoryFromLegacy({ ...inventory(revision < 5 ? [row] : []), revision }))
        }
        if (url.endsWith('/memory/retractions')) {
          writes += 1
          const body = JSON.parse(String(init?.body))
          return json({
            ok: false, code: 'memory_unwritable', unwritable: code, keeper: KEEPER,
            plan_id: body.plan_id, stopped_at_memory_id: MEMORY_ID, retractions: [],
            what_committed: 'diagnostic only',
            ...(code === 'snapshot_pending'
              ? { effect_disposition: 'proven_post_effect', commit_seq: 9, revision: 5 }
              : { effect_disposition: 'effect_outcome_unknown' }),
          }, 503)
        }
        throw new Error(`unexpected request: ${url}`)
      }))
      const view = render(html`<${KeeperPersonalMemory} keeperName=${KEEPER} ownership=${{ kind: 'operator' }} onRetracted=${onRetracted} />`)
      const disclosure = view.getByTestId('personal-memory-disclosure') as HTMLDetailsElement
      const toggle = (open: boolean) => {
        disclosure.open = open
        fireEvent(disclosure, new Event('toggle'))
      }
      toggle(true)
      await view.findByText(row.claim)
      fireEvent.click(view.getByRole('button', { name: '철회' }))
      fireEvent.input(view.getByLabelText('개인 기억 철회 사유'), { target: { value: 'asked to forget' } })
      fireEvent.click(view.getByRole('button', { name: '철회 확정' }))
      const verify = () => view.findByRole('button', { name: /저널 확인 후 개인 기억 다시 불러오기/ })
      await verify()
      expect(reads).toBe(1)
      expect(view.queryByText(row.claim)).toBeNull()
      expect(view.queryByRole('button', { name: '철회 확정' })).toBeNull()
      toggle(false)
      await waitFor(() => expect(view.queryByRole('alert')).toBeNull())
      toggle(true)
      await waitFor(() => expect(reads).toBe(2))
      await waitFor(async () => expect((await verify() as HTMLButtonElement).disabled).toBe(false))
      if (code === 'snapshot_pending') {
        fireEvent.click(await verify())
        await waitFor(() => expect(reads).toBe(3))
        await waitFor(async () => expect((await verify() as HTMLButtonElement).disabled).toBe(false))
      }
      expect(view.queryByRole('button', { name: '철회' })).toBeNull()
      expect(onRetracted).not.toHaveBeenCalled()
      revision = 5
      fireEvent.click(await verify())
      await view.findByText('개인 fact 없음')
      expect(onRetracted).toHaveBeenCalledTimes(1)
      expect(writes).toBe(1)
    },
  )

  it.each(['lost body', 'missing receipt', 'failed reconciliation'] as const)(
    'reconciles the exact fact before a second write after %s',
    async (scenario) => {
      const json = (data: unknown) =>
        new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } })
      let reads = 0
      let writes = 0
      const onRetracted = vi.fn()
      vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
        const url = String(input)
        if (isKeeperPersonalMemoryGqlUrl(url)) {
          reads += 1
          if (reads === 1) return json(keeperPersonalMemoryFromLegacy(inventory([row])))
          if (scenario === 'failed reconciliation' && reads === 2) return new Response('', { status: 503 })
          const facts = scenario === 'missing receipt' ? [row] : []
          return json(keeperPersonalMemoryFromLegacy({ ...inventory(facts), revision: 5 }))
        }
        if (url.endsWith('/memory/retractions')) {
          writes += 1
          if (scenario !== 'missing receipt') return new Response('', { status: 200 })
          const body = JSON.parse(String(init?.body))
          return json({ ok: true, keeper: KEEPER, plan_id: body.plan_id, retractions: [] })
        }
        throw new Error(`unexpected request: ${url}`)
      }))

      const view = render(html`<${KeeperPersonalMemory} keeperName=${KEEPER} ownership=${{ kind: 'operator' }} onRetracted=${onRetracted} />`)
      const disclosure = view.getByTestId('personal-memory-disclosure') as HTMLDetailsElement
      disclosure.open = true
      fireEvent(disclosure, new Event('toggle'))
      await view.findByText(row.claim)
      fireEvent.click(view.getByRole('button', { name: '철회' }))
      fireEvent.input(view.getByLabelText('개인 기억 철회 사유'), { target: { value: 'asked to forget' } })
      fireEvent.click(view.getByRole('button', { name: '철회 확정' }))
      await waitFor(() => expect(reads).toBe(2))

      if (scenario === 'failed reconciliation') {
        const retry = await view.findByRole('button', { name: '철회 결과 다시 조회' })
        const confirm = view.getByRole('button', { name: '철회 확정' }) as HTMLButtonElement
        expect(confirm.disabled).toBe(true)
        expect(onRetracted).not.toHaveBeenCalled()
        fireEvent.click(retry)
        await waitFor(() => expect(reads).toBe(3))
      }
      if (scenario === 'missing receipt') {
        await view.findByText(/최신 목록에 이 항목이 있습니다/)
        expect(view.queryByRole('button', { name: '철회 확정' })).toBeNull()
        expect(onRetracted).not.toHaveBeenCalled()
        expect((view.getByRole('button', { name: '철회' }) as HTMLButtonElement).disabled).toBe(false)
      } else {
        await view.findByText('개인 fact 없음')
        await waitFor(() => expect(view.queryByRole('button', { name: '철회 확정' })).toBeNull())
        expect(onRetracted).toHaveBeenCalledTimes(1)
        expect(shellToasts.value.some((t) => t.message === '개인 기억을 철회했습니다.')).toBe(false)
      }
      expect(writes).toBe(1)
    },
  )

  it.each(['disclosure', 'memory tab'] as const)('keeps an in-flight write locked across %s reopen', async (scope) => {
    const json = (data: unknown) =>
      new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } })
    let answer: (response: Response) => void = () => {}
    let present = true
    let writes = 0
    const onRetracted = vi.fn()
    vi.stubGlobal('fetch', vi.fn((input: RequestInfo | URL) => {
      const url = String(input)
      if (isKeeperPersonalMemoryGqlUrl(url)) return Promise.resolve(json(keeperPersonalMemoryFromLegacy(inventory(present ? [row] : []))))
      if (url.endsWith('/memory/retractions')) {
        writes += 1
        return new Promise<Response>((resolve) => { answer = resolve })
      }
      return Promise.reject(new Error(`unexpected request: ${url}`))
    }))

    const component = html`<${KeeperPersonalMemory} keeperName=${KEEPER} ownership=${{ kind: 'operator' }} onRetracted=${onRetracted} />`
    let view = render(component)
    const toggle = (open: boolean) => {
      const disclosure = view.getByTestId('personal-memory-disclosure') as HTMLDetailsElement
      disclosure.open = open
      fireEvent(disclosure, new Event('toggle'))
    }
    toggle(true)
    await view.findByText(row.claim)
    fireEvent.click(view.getByRole('button', { name: '철회' }))
    fireEvent.input(view.getByLabelText('개인 기억 철회 사유'), { target: { value: 'asked to forget' } })
    fireEvent.click(view.getByRole('button', { name: '철회 확정' }))
    await waitFor(() => expect(writes).toBe(1))

    if (scope === 'memory tab') {
      view.unmount()
      view = render(component)
    } else {
      toggle(false)
      await waitFor(() => expect(view.queryByText(row.claim)).toBeNull())
    }
    toggle(true)
    await view.findByText(row.claim)
    const action = view.getByRole('button', { name: '철회' }) as HTMLButtonElement
    expect(action.disabled).toBe(true)

    present = false
    answer(new Response('', { status: 200 }))
    await view.findByText('개인 fact 없음')
    await waitFor(() => expect(onRetracted).toHaveBeenCalledTimes(1))
    expect(writes).toBe(1)
  })

  it('shows a proven pre-write refusal and permits correcting the reason', async () => {
    const json = (data: unknown, status = 200) =>
      new Response(JSON.stringify(data), { status, headers: { 'Content-Type': 'application/json' } })
    let reads = 0
    const onRetracted = vi.fn()
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isKeeperPersonalMemoryGqlUrl(url)) {
        reads += 1
        return json(keeperPersonalMemoryFromLegacy(inventory([row])))
      }
      if (url.endsWith('/memory/retractions')) {
        return json({ error: { code: 'invalid_request', message: 'invalid cleanup reason' } }, 400)
      }
      throw new Error(`unexpected request: ${url}`)
    }))
    const view = render(html`<${KeeperPersonalMemory} keeperName=${KEEPER} ownership=${{ kind: 'operator' }} onRetracted=${onRetracted} />`)
    const disclosure = view.getByTestId('personal-memory-disclosure') as HTMLDetailsElement
    disclosure.open = true
    fireEvent(disclosure, new Event('toggle'))
    await view.findByText(row.claim)
    fireEvent.click(view.getByRole('button', { name: '철회' }))
    fireEvent.input(view.getByLabelText('개인 기억 철회 사유'), { target: { value: 'asked to forget' } })
    fireEvent.click(view.getByRole('button', { name: '철회 확정' }))
    expect((await view.findByRole('alert')).textContent).toContain('invalid cleanup reason')
    expect((view.getByRole('button', { name: '철회 확정' }) as HTMLButtonElement).disabled).toBe(false)
    expect(reads).toBe(1)
    expect(onRetracted).not.toHaveBeenCalled()
  })
})
