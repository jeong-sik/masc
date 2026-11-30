import { html } from 'htm/preact'
import { cleanup, fireEvent, render, waitFor } from '@testing-library/preact'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core/auth'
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
    resetShellStateForTests()
    resourceCache.clearAll()
    authSession.value = {
      kind: 'single_user_local',
      mode: 'single_user',
      tokenPresent: true,
      authMethods: { google: false, github: false, dev_token: false },
      workspaceId: 'default',
    }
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
      if (url.endsWith('/memory/personal')) {
        reads += 1
        return json(inventory(held))
      }
      if (url.endsWith('/memory/retractions')) {
        const body = JSON.parse(String(init?.body))
        retractions.push(body)
        held = []
        return json({
          ok: true, keeper: KEEPER, plan_id: body.plan_id,
          retractions: [{ memory_id: MEMORY_ID, outcome: 'retracted' }],
        })
      }
      throw new Error(`unexpected request: ${url}`)
    }))
    const onRetracted = vi.fn()
    const view = render(html`<${KeeperPersonalMemory} keeperName=${KEEPER} onRetracted=${onRetracted} />`)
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
      if (url.endsWith('/memory/personal')) {
        caches.push(init?.cache)
        return Promise.resolve(json(inventory([row])))
      }
      if (url.endsWith('/memory/retractions')) {
        sent.push(JSON.parse(String(init?.body)))
        return new Promise<Response>((resolve) => { answer = resolve })
      }
      return Promise.reject(new Error(`unexpected request: ${url}`))
    }))
    const onRetracted = vi.fn()
    const view = render(html`<${KeeperPersonalMemory} keeperName=${KEEPER} onRetracted=${onRetracted} />`)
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
      retractions: [{ memory_id: MEMORY_ID, outcome: 'retracted' }],
    }))

    await waitFor(() => expect(onRetracted).toHaveBeenCalledTimes(1))
    expect(shellToasts.value.some((t) => t.message === '개인 기억을 철회했습니다.')).toBe(true)
  })
})
