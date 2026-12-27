// @vitest-environment jsdom
import { describe, expect, it, vi } from 'vitest'
import {
  isKeepersRosterGqlUrl,
  isKeepersTurnsGqlUrl,
  makeKeepersRosterGqlEnvelope,
  makeKeepersTurnsGqlEnvelope,
} from '../../test-support/keepers-graphql'
import { html } from '../../lib/html'
import { act, render, fireEvent, waitFor } from '@testing-library/react'
import { formatObserved } from '../../core/resource-cache'
import { bumpSessionEpoch } from '../../core/auth'
import { gqlCandleLedgerReady, isKeeperCandleLedgerRead } from '../../test-support/candle-graphql'
import { resolveRoute } from '../../routes/router'
import { RoutedScreen } from '../../test-support/routed-screen'
import { buildPortraitPreviewUrl } from './keeper-items-api'
import { KeeperPortraitCandleTab } from './keeper-portrait-candle-tab'
import { REFRESH_BUSY_LABEL } from '../../components/primitives/refresh-button'
import { KeepersWorkspace } from './index'
import { formatMilliCandleObserved } from '../../api/keeper-diagnostics'
import { makeRosterKeeper, queuedOperations, setUpKeeperScreens } from './keeper-screens.test-fixture'

describe('the portrait and wardrobe', () => {
  setUpKeeperScreens()

  it('builds Portrait preview URLs with the observed equipment and decimal-string Candle values', () => {
    const url = buildPortraitPreviewUrl('code-reviewer-sister', 256, 'crown', {
      face: 'glasses',
      neck: 'bare_neck',
      head: 'bare_head',
      hand: 'empty_hand',
      base: 'no_dish',
      back: 'bare_back',
    })
    const parsed = new URL(url, 'http://localhost')
    expect(parsed.pathname).toBe('/api/v1/keepers/code-reviewer-sister/portrait.png')
    expect(parsed.searchParams.get('size')).toBe('256')
    expect(parsed.searchParams.get('preview')).toBe('crown')
    expect(parsed.searchParams.has('style')).toBe(false)
    expect(JSON.parse(parsed.searchParams.get('expected_equipment') ?? '{}')).toEqual({
      face: 'glasses',
      neck: 'bare_neck',
      head: 'bare_head',
      hand: 'empty_hand',
      base: 'no_dish',
      back: 'bare_back',
    })

    expect(formatObserved(formatMilliCandleObserved('987654321000'))).toBe('987,654,321.000')
  })

  it('renders honest Portrait try-on preview (single bare item id) and KeepersWorkspace 2-pane shell', async () => {
    let releaseTurns!: () => void
    const waitForTurns = new Promise<void>((resolve) => { releaseTurns = resolve })
    const requestedUrls: string[] = []
    const mockFetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      requestedUrls.push(url)
      const json = (data: unknown) =>
        new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } })
      if (isKeeperCandleLedgerRead(input)) {
        return json({
          data: gqlCandleLedgerReady({
            ledgerState: 'PRESENT',
            totalEvents: 1,
            policy: {
              configuration: 'ENABLED',
              disabledReason: null,
              pricingMode: 'FIXED',
              halfLife: { mode: 'DECAY', halfLifeHours: 168, halfLifeSec: 604800 },
            },
            supply: {
              issuedMilli: '50000',
              burnedMilli: '5000',
              circulatingMilli: '45000',
              totalSupplyMilli: '50000',
              activeKeepers: 1,
            },
            balances: [
              {
                keeper: 'code-reviewer-sister',
                balanceMilli: '12500',
                decayedMilli: '1250',
                lastEventUnix: 100,
                ownedItems: ['glasses'],
              },
            ],
            recentEvents: [
              {
                seq: 1,
                atUnix: 100,
                atRfc3339: '2026-11-24T00:00:00Z',
                kind: 'GRANTED',
                item: null,
                slot: null,
                choice: null,
                equipped: null,
                goalId: null,
                amountMilli: '12500',
                reason: null,
              },
            ],
          }),
        })
      }
      if (url.includes('/api/v1/keepers/code-reviewer-sister/items')) {
        return json({
          status: 'ready',
          keeper: 'code-reviewer-sister',
          account_revision: '1',
          equipment: makeRosterKeeper().portrait_equipment,
          balance_milli: '12500',
          owned_items: ['glasses'],
          catalog: [
            { id: 'glasses', slot: 'face', price_status: 'priced', price_milli: '5000' },
            { id: 'crown', slot: 'head', price_status: 'priced', price_milli: '9000' },
            { id: 'leaf_wings', slot: 'back', price_status: 'priced', price_milli: '12501' },
          ],
        })
      }
      if (isKeepersRosterGqlUrl(url)) {
        return json(makeKeepersRosterGqlEnvelope({
          keepers: [
            { name: 'code-reviewer-sister', ownership: { kind: 'operator' }, status: 'running', phase: 'running', health: 'healthy', attention: { state: 'clear' }, paused: false, keepalive_running: true, runtime_id: 'claude-code', context_ratio: 0.4 },
          ],
        }))
      }
      if (isKeepersTurnsGqlUrl(url)) {
        await waitForTurns
        return json(makeKeepersTurnsGqlEnvelope({ keepers: [{ keeper_name: 'code-reviewer-sister', status: 'ok', turn: { lane: 'chat_operation' } }] }))
      }
      if (url.includes('/portrait.png')) {
        return new Response(new Uint8Array([0x89, 0x50, 0x4e, 0x47]), {
          status: 200,
          headers: { 'Content-Type': 'image/png' },
        })
      }
      if (url.includes('/chat/history/page')) return json({ messages: [], has_more: false, next_cursor: null })
      if (url.includes('/chat/operations')) return json(queuedOperations())
      return json({})
    })
    vi.spyOn(URL, 'createObjectURL').mockImplementation(() => `blob:portrait-${requestedUrls.length}`)
    vi.stubGlobal('fetch', mockFetch)

    const pc = render(html`<${RoutedScreen} screen=${KeeperPortraitCandleTab} keeper=${makeRosterKeeper()} onMutated=${vi.fn()} />`)
    // The read on mount is out: the refresh button says so, and stops when it ends.
    expect(pc.getByRole('button', { name: REFRESH_BUSY_LABEL }).getAttribute('aria-busy')).toBe('true')
    await waitFor(() => expect(pc.container.textContent).toContain('12.500 C'))
    await waitFor(() => expect(pc.getByRole('button', { name: '새로고침' }).getAttribute('aria-busy')).toBe('false'))
    const policyNote = pc.container.querySelector('[role="note"]')
    expect(policyNote?.classList.contains('kp-roster-sub')).toBe(true)
    expect(policyNote?.classList.contains('kp-pill')).toBe(false)
    const everyone = [...pc.container.querySelectorAll('a')].map(link => resolveRoute(link.hash.slice(1)))
    expect(everyone).toContainEqual(expect.objectContaining({ workspace: 'work', subroute: 'candle' }))
    // Must NOT spoof /mcp purchase; clicking preview updates portrait img to bare `?preview=crown` via authenticated blob fetch
    fireEvent.click(pc.getByRole('button', { name: '왕관 미리보기' }))
    await waitFor(() => {
      const img = pc.container.querySelector('img.kp-portrait-preview') as HTMLImageElement | null
      expect(img).not.toBeNull()
      expect(img?.getAttribute('data-portrait-url')).toContain('preview=crown')
      expect(img?.getAttribute('src')).toMatch(/^blob:/)
    })
    expect(requestedUrls.some((u) => u.includes('preview=crown'))).toBe(true)
    const autoImage = pc.container.querySelector('img.kp-portrait-preview')!
    const autoSrc = autoImage.getAttribute('src')
    const expectedOutfit = new URL(autoImage.getAttribute('data-portrait-url')!, 'http://localhost').searchParams.get('expected_equipment')
    fireEvent.click(pc.getByRole('button', { name: '고딕' }))
    await waitFor(() => {
      const image = pc.container.querySelector('img.kp-portrait-preview')!
      const styled = new URL(image.getAttribute('data-portrait-url')!, 'http://localhost')
      expect(styled.searchParams.get('style')).toBe('gothic')
      expect(styled.searchParams.get('preview')).toBe('crown')
      expect(styled.searchParams.get('expected_equipment')).toBe(expectedOutfit)
      expect(image.getAttribute('src')).not.toBe(autoSrc)
    })
    expect(requestedUrls.some(url => url.includes('/memory-scenes/'))).toBe(false)
    fireEvent.click(pc.getByRole('button', { name: '자동' }))
    await waitFor(() => expect(pc.container.querySelector('img.kp-portrait-preview')?.getAttribute('src')).toBe(autoSrc))
    fireEvent.input(pc.getByRole('combobox', { name: '카탈로그 필터' }), { target: { value: 'back' } })
    await waitFor(() => expect(pc.queryByRole('button', { name: '왕관 미리보기' })).toBeNull())
    expect(pc.getByText(/0.001 C 부족/)).toBeTruthy()
    fireEvent.click(pc.getByRole('button', { name: '나뭇잎 날개 미리보기' }))
    await waitFor(() => expect(requestedUrls.some(u => {
      const params = new URL(u, 'http://localhost').searchParams
      return params.get('preview') === 'leaf_wings' && JSON.parse(params.get('expected_equipment') ?? '{}').back === 'bare_back'
    })).toBe(true))
    expect(requestedUrls.some((u) => u === '/mcp')).toBe(false)
    pc.unmount()

    const onNavigate = vi.fn()
    const ws = render(
      html`<${RoutedScreen} screen=${KeepersWorkspace} subroute="" entityId="code-reviewer-sister" entityTab="chat" onNavigate=${onNavigate} onInspect=${vi.fn()} />`,
    )
    await waitFor(() => expect(ws.getByRole('heading', { name: 'code-reviewer-sister' })).toBeTruthy())
    expect(ws.container.querySelector('main.kp-stage')).toBeNull()
    expect(ws.container.querySelector('section.kp-stage[aria-label="Keeper 작업 공간"]')).not.toBeNull()
    fireEvent.click(ws.getByTestId('keeper-meta-menu'))
    expect(ws.getByTestId('keeper-status-says').textContent).toBe('지금 일하는지 확인하는 중입니다.')
    fireEvent.click(ws.getByTestId('keeper-meta-menu'))
    expect(ws.container.querySelectorAll('*').length).toBeLessThan(1200)
    fireEvent.click(ws.getByRole('tab', { name: '기억' }))
    expect(onNavigate).toHaveBeenCalledWith('/keepers/code-reviewer-sister/memory')

    releaseTurns()
    await waitFor(() => expect(ws.queryByText('● 대화 턴')).toBeTruthy())
  })

  it('offers a free purchase draft for a worn but unowned starter ornament within the current session', async () => {
    const keeper = makeRosterKeeper()
    let ownsGlasses = false
    let walletRefresh: Promise<void> | null = null
    const fetch = vi.fn(async (input: RequestInfo | URL, _init?: RequestInit) => {
      if (String(input).includes('/portrait.png')) {
        return new Response(new Uint8Array([0x89, 0x50, 0x4e, 0x47]), { headers: { 'Content-Type': 'image/png' } })
      }
      if (String(input).endsWith('/items') && walletRefresh) {
        await walletRefresh
        return Response.json({ status: 'off', keeper: keeper.name, portrait: { state: 'ready', equipment: keeper.portrait_equipment } })
      }
      const payload = String(input).endsWith('/items')
        ? { status: 'ready', keeper: keeper.name, equipment: keeper.portrait_equipment,
          balance_milli: '0', owned_items: ownsGlasses ? ['glasses'] : [],
          catalog: [{ id: 'glasses', slot: 'face', price_status: 'priced', price_milli: '0' }] }
        : isKeeperCandleLedgerRead(input)
          ? { data: gqlCandleLedgerReady({ ledgerState: 'MISSING' }) }
          : { data: {} }
      return new Response(JSON.stringify(payload), { headers: { 'Content-Type': 'application/json' } })
    })
    vi.stubGlobal('fetch', fetch)

    const openDraft = vi.fn()
    const wardrobe = render(html`<${RoutedScreen} screen=${KeeperPortraitCandleTab} keeper=${keeper} onMutated=${vi.fn()} onOpenChatDraft=${openDraft} />`)
    const glassesPreview = { name: '안경 미리보기' }
    const requestDraft = { name: 'Keeper에게 보낼 문구' }
    fireEvent.click(await wardrobe.findByRole('button', glassesPreview))
    fireEvent.click(wardrobe.getByText('Keeper 대화 요청 문구'))
    const draft = wardrobe.getByRole('textbox', requestDraft) as HTMLTextAreaElement
    expect(draft.value).toBe('glasses 장신구를 최대 0 milli-Candle에 구매하고 착용해 줘.')
    expect(draft.readOnly).toBe(true)

    let releaseWallet!: () => void
    walletRefresh = new Promise<void>(resolve => { releaseWallet = resolve })
    const prepare = wardrobe.getByText('대화 초안에 담기', { selector: 'button' })
    const refresh = wardrobe.getByRole('button', { name: '새로고침' })
    act(() => {
      refresh.click()
      prepare.click()
    })
    expect(openDraft).not.toHaveBeenCalled()
    expect(wardrobe.queryByText('대화 초안에 담기')).toBeNull()
    expect(wardrobe.queryByText('Keeper 대화 요청 문구')).toBeNull()
    await act(async () => releaseWallet())
    await wardrobe.findByText(/Candle 상점이 꺼져 있습니다/)
    expect(wardrobe.queryByText('대화 초안에 담기')).toBeNull()

    walletRefresh = null
    ownsGlasses = true
    act(() => { bumpSessionEpoch() })
    expect(wardrobe.queryByText('Keeper 대화 요청 문구')).toBeNull()
    fireEvent.click(await wardrobe.findByRole('button', glassesPreview))
    expect(wardrobe.getByRole('button', glassesPreview).getAttribute('aria-pressed')).toBe('true')
    expect(wardrobe.queryByText('Keeper 대화 요청 문구')).toBeNull()
    expect(fetch.mock.calls.every(([, init]) => (init?.method ?? 'GET') === 'GET')).toBe(true)
  })
})
