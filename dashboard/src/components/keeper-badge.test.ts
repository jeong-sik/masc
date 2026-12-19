// @vitest-environment happy-dom
import { describe, it, expect, beforeEach, afterEach, vi } from 'vitest'
import { h } from '../lib/html'
import { render, fireEvent, waitFor } from '@testing-library/react'
import { batch } from '@preact/signals-react'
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
  it('preserves non-Latin initials and never leaves a missing portrait blank', () => {
    expect(kSigil('하늘')).toBe('하늘')
    expect(kSigil('새벽-기록')).toBe('새기')
    expect(kSigil('𠮷野')).toBe('𠮷野')
    expect(kSigil('---')).toBe('?')
  })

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

  function pendingTransport() {
    const requests: Array<{ signal: AbortSignal; respond: (response: Response) => void }> = []
    const fetch: typeof globalThis.fetch = (_url, init) => new Promise(resolve => {
      requests.push({ signal: init!.signal!, respond: resolve })
    })
    return { requests, fetch }
  }

  beforeEach(() => {
    resetAuthStateForTests()
    resetPortraitCacheForTests()
    container = document.createElement('div')
    document.body.appendChild(container)
  })

  afterEach(() => {
    render(null, { container })
    container.remove()
    globalThis.fetch = origFetch
    vi.restoreAllMocks()
    resetPortraitCacheForTests()
    resetAuthStateForTests()
  })

  it('renders a soft-tinted chip with collision-free sigil and slot class', () => {
    render(h(KeeperBadge, { id: 'code-reviewer-sister' }), { container })
    const chip = container.querySelector('.kb-chip')
    expect(chip).not.toBeNull()
    expect(chip?.classList.contains(`kb-slot-${kSlot('code-reviewer-sister')}`)).toBe(true)
    expect(container.querySelector('.kb-sigil')?.textContent).toBe('CS')
    expect(container.querySelector('.kb-label')?.textContent).toBe('code-reviewer-sister')
  })

  it('persona prints the name beside a decorative avatar, with no chip box', () => {
    render(h(KeeperBadge, { id: 'code-reviewer-sister', variant: 'persona' }), { container })
    const persona = container.querySelector('.kb-persona')
    expect(persona).not.toBeNull()
    expect(container.querySelector('.kb-chip')).toBeNull()
    expect(persona?.querySelector('.kb-name')?.textContent?.trim()).toBe('code-reviewer-sister')
    expect(persona?.querySelector('.kb-sigil')?.getAttribute('aria-hidden')).toBe('true')
  })

  it('a chip carries no size class and fits its avatar, while a sigil alone keeps its name for readers', () => {
    render(h('div', null,
      h(KeeperBadge, { id: 'code-reviewer-sister' }),
      h(KeeperBadge, { id: 'code-reviewer-sister', variant: 'sigil' }),
    ), { container })
    const chip = container.querySelector('.kb-chip')
    expect([...(chip?.classList ?? [])].some((c) => c.startsWith('kb-chip--'))).toBe(false)
    const sigils = container.querySelectorAll('.kb-sigil')
    expect(sigils[0]?.getAttribute('aria-hidden')).toBe('true')
    expect(sigils[1]?.getAttribute('aria-hidden')).toBe('false')
    expect(sigils[1]?.classList.contains('kb-sigil--md')).toBe(true)
    // @ts-expect-error a chip takes no size: its avatar is fitted to the chip
    h(KeeperBadge, { id: 'code-reviewer-sister', size: 'sm' })
  })

  it('persona shows the portrait at its own size as decoration beside the name', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    vi.spyOn(URL, 'createObjectURL').mockReturnValue('blob:keeper-portrait-persona')
    vi.spyOn(URL, 'revokeObjectURL').mockImplementation(() => {})
    globalThis.fetch = vi.fn(async () => new Response(new Blob(['png-bytes'], { type: 'image/png' }), {
      status: 200,
      headers: { 'Content-Type': 'image/png' },
    })) as unknown as typeof fetch

    render(h(KeeperBadge, { id: 'e-masc-the-leader', variant: 'persona', portrait: true }), { container })

    await waitFor(() => {
      const img = container.querySelector('.kb-persona img.kb-portrait')
      expect(img).not.toBeNull()
      expect(img?.getAttribute('alt')).toBe('')
      expect(img?.getAttribute('aria-hidden')).toBe('true')
      expect(img?.classList.contains('kb-portrait--md')).toBe(true)
    })
    expect(container.querySelector('.kb-persona .kb-name')?.textContent?.trim()).toBe('e-masc-the-leader')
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

    render(h(KeeperBadge, { id: 'e-masc-the-leader', portrait: true }), { container })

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
    const { requests, fetch } = pendingTransport()
    globalThis.fetch = fetch
    const badge = (key: string) => h(KeeperBadge, { key, id: 'shared', portrait: true })
    render(h('div', null, badge('first'), badge('second')), { container })
    await waitFor(() => expect(requests).toHaveLength(1))
    render(h('div', null, badge('second')), { container })
    expect(requests[0]!.signal.aborted).toBe(false)
    render(null, { container })
    expect(requests[0]!.signal.aborted).toBe(true)

    render(badge('returning'), { container })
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

  it('keeps a new epoch request started before batched session notifications run', async () => {
    authSession.value = makeSignedInSession({ role: 'worker' })
    vi.spyOn(URL, 'createObjectURL').mockReturnValue('blob:next-epoch')
    const { requests, fetch } = pendingTransport()
    const url = keeperPortraitUrl('batched')
    const old = loadAuthenticatedPortrait(url, fetch)
    const current = batch(() => {
      bumpSessionEpoch()
      return loadAuthenticatedPortrait(url, fetch)
    })
    expect(requests.map(r => r.signal.aborted)).toEqual([true, false])
    requests[0]!.respond(new Response(null, { status: 404 }))
    requests[1]!.respond(new Response(new Blob(['current'], { type: 'image/png' })))
    expect(await old).toBeNull()
    expect(await current).toBe('blob:next-epoch')
    expect(await loadAuthenticatedPortrait(url, fetch)).toBe('blob:next-epoch')
    expect(requests).toHaveLength(2)
  })

  it('keeps a replacement started by an abort listener on the old worker', async () => {
    authSession.value = makeSignedInSession({ role: 'worker' })
    vi.spyOn(URL, 'createObjectURL').mockReturnValue('blob:replacement')
    const { requests, fetch } = pendingTransport()
    const url = keeperPortraitUrl('reentrant')
    const old = loadAuthenticatedPortrait(url, fetch)
    let replacement: Promise<string | null> | undefined
    requests[0]!.signal.addEventListener('abort', () => {
      replacement = loadAuthenticatedPortrait(url, fetch)
    })
    bumpSessionEpoch()
    const joined = loadAuthenticatedPortrait(url, fetch)
    expect(requests.map(r => r.signal.aborted)).toEqual([true, false])
    requests[0]!.respond(new Response(null, { status: 404 }))
    requests[1]!.respond(new Response(new Blob(['current'], { type: 'image/png' })))
    expect(await Promise.all([old, replacement, joined])).toEqual([null, 'blob:replacement', 'blob:replacement'])
  })

  it('keeps a new reader opened while revoking a previous epoch blob URL', async () => {
    authSession.value = makeSignedInSession({ role: 'worker' })
    vi.spyOn(URL, 'createObjectURL').mockReturnValueOnce('blob:old').mockReturnValueOnce('blob:new')
    const { requests, fetch } = pendingTransport()
    const url = keeperPortraitUrl('revoked')
    const previous = loadAuthenticatedPortrait(url, fetch)
    requests[0]!.respond(new Response(new Blob(['old'], { type: 'image/png' })))
    expect(await previous).toBe('blob:old')
    let replacement: Promise<string | null> | undefined
    const revoke = vi.spyOn(URL, 'revokeObjectURL').mockImplementation(() => {
      replacement = loadAuthenticatedPortrait(url, fetch)
    })
    bumpSessionEpoch()
    const joined = loadAuthenticatedPortrait(url, fetch)
    expect(revoke.mock.calls).toEqual([['blob:old']])
    expect(requests).toHaveLength(2)
    expect(requests[1]!.signal.aborted).toBe(false)
    requests[1]!.respond(new Response(new Blob(['new'], { type: 'image/png' })))
    expect(await Promise.all([replacement, joined])).toEqual(['blob:new', 'blob:new'])
  })

  it('shares the worker with a direct reader that joins inside the first fetch', async () => {
    authSession.value = makeSignedInSession({ role: 'worker' })
    vi.spyOn(URL, 'createObjectURL').mockReturnValue('blob:shared')
    const { requests, fetch } = pendingTransport()
    const reader = new AbortController()
    const url = keeperPortraitUrl('joined')
    let direct: Promise<string | null> | undefined
    const first = loadAuthenticatedPortrait(url, (input, init) => {
      const response = fetch(input, init)
      direct = loadAuthenticatedPortrait(url, fetch)
      reader.abort()
      return response
    }, reader.signal)
    expect(requests.map(r => r.signal.aborted)).toEqual([false])
    requests[0]!.respond(new Response(new Blob(['shared'], { type: 'image/png' })))
    expect(await Promise.all([first, direct])).toEqual([null, 'blob:shared'])
  })

  it.each(['last reader', 'session'] as const)('registers the worker before transport cancels the %s', async reason => {
    authSession.value = makeSignedInSession({ role: 'worker' })
    vi.spyOn(URL, 'createObjectURL').mockReturnValue('blob:retry')
    const { requests, fetch } = pendingTransport()
    const reader = new AbortController()
    const url = keeperPortraitUrl('synchronous-cancel')
    const old = loadAuthenticatedPortrait(url, (input, init) => {
      const result = fetch(input, init)
      if (reason === 'last reader') reader.abort()
      else bumpSessionEpoch()
      return result
    }, reader.signal)
    const workerAborted = requests[0]!.signal.aborted
    requests[0]!.respond(new Response(null, { status: 404 }))
    expect(await old).toBeNull()
    const retryFetch = vi.fn(async () => new Response(new Blob(['retry'], { type: 'image/png' })))
    const retried = await loadAuthenticatedPortrait(url, retryFetch)
    expect({ workerAborted, fetches: retryFetch.mock.calls.length, retried })
      .toEqual({ workerAborted: true, fetches: 1, retried: 'blob:retry' })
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
