// @vitest-environment happy-dom
import { describe, it, expect, beforeEach, afterEach, vi } from 'vitest'
import { h, render } from 'preact'
import { fireEvent, waitFor } from '@testing-library/preact'
import {
  authSession,
  bumpSessionEpoch,
  resetAuthStateForTests,
} from '../core/auth'
import {
  makePlayerSession,
  makeSignedInSession,
  makeSignedOutSession,
} from '../test-support/auth-session'
import {
  loadAuthenticatedPortrait,
  resetPortraitCacheForTests,
} from '../lib/portrait-cache'
import { KeeperBadge, kSlot, kSigil, keeperPortraitUrl } from './keeper-badge'

describe('kSlot', () => {
  it('returns deterministic slot 1..12 for unknown ids', () => {
    const slot = kSlot('unknown-keeper-7')
    expect(slot).toBeGreaterThanOrEqual(1)
    expect(slot).toBeLessThanOrEqual(12)
    expect(kSlot('unknown-keeper-7')).toBe(slot)
  })

  it('distributes 100 random ids across at least 8 of 12 slots', () => {
    const seen = new Set<number>()
    for (let i = 0; i < 100; i++) seen.add(kSlot(`id-${i}`))
    expect(seen.size).toBeGreaterThanOrEqual(8)
  })
})

describe('kSigil', () => {
  it('extracts first + last segment initials for hyphenated ids without family collisions', () => {
    expect(kSigil('foo-bar')).toBe('FB')
    expect(kSigil('code-reviewer-sister')).toBe('CS')
    expect(kSigil('code-reviewer-brother')).toBe('CB')
    expect(kSigil('code-reviewer-father')).toBe('CF')
    expect(kSigil('code-reviewer-uncle')).toBe('CU')
    expect(kSigil('e-masc-the-leader')).toBe('EL')
    expect(kSigil('e-masc-the-scribe')).toBe('ES')
    expect(kSigil('alpha-beta-gamma')).toBe('AG')
  })

  it('falls back to first 2 letters for non-hyphenated ids', () => {
    expect(kSigil('agentcode')).toBe('AG')
    expect(kSigil('providerf')).toBe('PR')
  })

  it('uppercases lowercase ids', () => {
    expect(kSigil('alice')).toBe('AL')
  })

  it('strips non-alphanumeric chars before deriving', () => {
    expect(kSigil('ab.cd')).toBe('AB')
    expect(kSigil('foo!bar')).toBe('FO')
  })
})

describe('KeeperBadge & authenticated portrait cache', () => {
  let container: HTMLDivElement
  const origFetch = globalThis.fetch

  beforeEach(() => {
    resetAuthStateForTests()
    resetPortraitCacheForTests()
    container = document.createElement('div')
    document.body.appendChild(container)
  })

  afterEach(() => {
    render(null, container)
    container.remove()
    globalThis.fetch = origFetch
    vi.restoreAllMocks()
    resetPortraitCacheForTests()
    resetAuthStateForTests()
  })

  it('renders a soft-tinted chip with collision-free sigil and slot class', () => {
    render(h(KeeperBadge, { id: 'code-reviewer-sister' }), container)
    const chip = container.querySelector('.kb-chip')
    expect(chip).not.toBeNull()
    expect(chip?.classList.contains(`kb-slot-${kSlot('code-reviewer-sister')}`)).toBe(true)
    expect(container.querySelector('.kb-sigil')?.textContent).toBe('CS')
    expect(container.querySelector('.kb-label')?.textContent).toBe('code-reviewer-sister')
  })

  it('fetches portrait with same-origin cookies for signed-in members, caches blob URL, revokes on epoch bump, and falls back to sigil on error', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })

    const createObjSpy = vi.spyOn(URL, 'createObjectURL').mockReturnValue('blob:keeper-portrait-1')
    const revokeObjSpy = vi.spyOn(URL, 'revokeObjectURL').mockImplementation(() => {})
    const fetchMock = vi.fn(async () => new Response(new Blob(['png-bytes'], { type: 'image/png' }), {
      status: 200,
      headers: { 'Content-Type': 'image/png' },
    }))
    globalThis.fetch = fetchMock as unknown as typeof fetch

    render(h(KeeperBadge, { id: 'e-masc-the-leader', portrait: true, size: 'lg' }), container)

    await waitFor(() => {
      const img = container.querySelector('img.kb-portrait') as HTMLImageElement | null
      expect(img).not.toBeNull()
      expect(img?.getAttribute('src')).toBe('blob:keeper-portrait-1')
      expect(img?.getAttribute('data-portrait-url')).toBe(keeperPortraitUrl('e-masc-the-leader', 64))
    })

    expect(fetchMock).toHaveBeenCalledTimes(1)
    const [, init] = fetchMock.mock.calls[0] as unknown as [string, RequestInit]
    expect((init.headers as Record<string, string>).Authorization).toBeUndefined()
    expect(init.credentials).toBe('same-origin')
    expect(createObjSpy).toHaveBeenCalledTimes(1)

    // Subsequent load hits cache without re-fetching
    const cachedUrl = await loadAuthenticatedPortrait(keeperPortraitUrl('e-masc-the-leader', 64))
    expect(cachedUrl).toBe('blob:keeper-portrait-1')
    expect(fetchMock).toHaveBeenCalledTimes(1)

    // Image error falls back cleanly to sigil EL
    const img = container.querySelector('img.kb-portrait') as HTMLImageElement
    fireEvent.error(img)
    await waitFor(() => {
      expect(container.querySelector('img.kb-portrait')).toBeNull()
      expect(container.querySelector('.kb-sigil')?.textContent).toBe('EL')
    })

    // Session epoch bump revokes cached blob URLs
    bumpSessionEpoch()
    expect(revokeObjSpy).toHaveBeenCalledWith('blob:keeper-portrait-1')
  })

  it('cancels a shared portrait when its last badge leaves and keeps a replacement request alive', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    const create = vi.spyOn(URL, 'createObjectURL').mockReturnValue('blob:current')
    const requests: Array<{ signal: AbortSignal; respond: (r: Response) => void }> = []
    globalThis.fetch = (_url, init) => new Promise(resolve => {
      requests.push({ signal: init!.signal!, respond: resolve })
    })
    const badge = (key: string) => h(KeeperBadge, { key, id: 'shared', portrait: true })
    render(h('div', null, badge('first'), badge('second')), container)
    await waitFor(() => expect(requests).toHaveLength(1))
    render(h('div', null, badge('second')), container)
    expect(requests[0]!.signal.aborted).toBe(false)
    render(null, container)
    expect(requests[0]!.signal.aborted).toBe(true)

    render(badge('returning'), container)
    await waitFor(() => expect(requests).toHaveLength(2))
    // A transport can complete after cancellation, even after a new visit starts.
    requests[0]!.respond(new Response(new Blob(['old'], { type: 'image/png' })))
    const url = keeperPortraitUrl('shared')
    await new Promise(resolve => setTimeout(resolve, 0))
    expect(create).not.toHaveBeenCalled()
    const samePortrait = loadAuthenticatedPortrait(url)
    expect(requests).toHaveLength(2)
    requests[1]!.respond(new Response(new Blob(['current'], { type: 'image/png' })))
    expect(await samePortrait).toBe('blob:current')
    await waitFor(() => expect(container.querySelector('img')?.src).toBe('blob:current'))
    expect(create).toHaveBeenCalledTimes(1)
  })

  it('aborts an in-flight body read when the session changes', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    let finishBody!: () => void
    const body = new ReadableStream<Uint8Array>({
      start(controller) {
        controller.enqueue(new Uint8Array([1]))
        finishBody = () => controller.close()
      },
    })
    let signal: AbortSignal | null | undefined
    const create = vi.spyOn(URL, 'createObjectURL')
    const loading = loadAuthenticatedPortrait(keeperPortraitUrl('old-session'), async (_url, init) => {
      signal = init?.signal
      return new Response(body, { headers: { 'Content-Type': 'image/png' } })
    })
    await new Promise(resolve => setTimeout(resolve, 0))
    bumpSessionEpoch()
    expect(signal?.aborted).toBe(true)
    finishBody()
    expect(await loading).toBeNull()
    expect(create).not.toHaveBeenCalled()
  })

  it('does not request portraits for player or signed-out sessions', async () => {
    const fetchMock = vi.fn(async () => new Response('not found', { status: 404 }))
    const url = keeperPortraitUrl('codex-mcp-client', 64)

    for (const denied of [makePlayerSession(), makeSignedOutSession()]) {
      authSession.value = denied
      expect(await loadAuthenticatedPortrait(url, fetchMock as unknown as typeof fetch)).toBeNull()
    }
    expect(fetchMock).toHaveBeenCalledTimes(0)
  })

  it('caches 404/401 misses for signed-in members without retry spam', async () => {
    authSession.value = makeSignedInSession({ role: 'worker' })

    const fetchMock = vi.fn(async () => new Response('not found', { status: 404 }))
    const url = keeperPortraitUrl('codex-mcp-client', 64)

    const first = await loadAuthenticatedPortrait(url, fetchMock as unknown as typeof fetch)
    const second = await loadAuthenticatedPortrait(url, fetchMock as unknown as typeof fetch)
    expect(first).toBeNull()
    expect(second).toBeNull()
    expect(fetchMock).toHaveBeenCalledTimes(1)

    const [, init] = fetchMock.mock.calls[0] as unknown as [string, RequestInit]
    expect((init.headers as Record<string, string>).Authorization).toBeUndefined()
    expect(init.credentials).toBe('same-origin')
  })
})
