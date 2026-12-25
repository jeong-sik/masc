import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { resetAuthStateForTests } from './auth'
import {
  SERVER_BOOT_STEPS,
  decodeBootingRefusal,
  decodeReadiness,
  serverBoot,
  setServerBoot,
} from './server-boot'
import { SERVER_BOOT_POLL_MS, probeServerBoot, startServerBootWatch } from './server-boot-watch'
import { apiGet } from './transport'

function jsonResponse(body: unknown, status: number): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  })
}

describe('core/server-boot decoding', () => {
  it('reads a not-ready 503 as booting and names a step it knows', () => {
    expect(decodeReadiness(503, { ready: false, phase: 'blocking', step: 'starting_executors' }))
      .toEqual({ kind: 'booting', step: 'starting_executors' })
  })

  it('names no step for a step word this bundle does not know', () => {
    expect(decodeReadiness(503, { ready: false, phase: 'blocking', step: 'a_step_added_later' }))
      .toEqual({ kind: 'booting', step: null })
  })

  it('reads a ready 200 by its phase', () => {
    expect(decodeReadiness(200, { ready: true, phase: 'ready' })).toEqual({ kind: 'serving' })
    expect(decodeReadiness(200, { ready: true, phase: 'lazy' })).toEqual({ kind: 'settling' })
    expect(decodeReadiness(200, { ready: true, phase: 'degraded' })).toEqual({ kind: 'degraded' })
  })

  it('does not turn an answer that contradicts itself into a boot state', () => {
    expect(decodeReadiness(200, { ready: true, phase: 'blocking' }).kind).toBe('unreachable')
    expect(decodeReadiness(200, { ready: false, phase: 'blocking' }).kind).toBe('unreachable')
    expect(decodeReadiness(503, { ready: true, phase: 'ready' }).kind).toBe('unreachable')
    expect(decodeReadiness(502, '<html>bad gateway</html>').kind).toBe('unreachable')
  })

  it('knows every step the server names, in order', () => {
    expect(new Set(SERVER_BOOT_STEPS).size).toBe(SERVER_BOOT_STEPS.length)
    expect(SERVER_BOOT_STEPS[0]).toBe('initializing')
    expect(SERVER_BOOT_STEPS[SERVER_BOOT_STEPS.length - 1]).toBe('starting_keeper_loops')
  })

  it('takes only the server_booting 503 refusal as a boot state', () => {
    const body = { error: 'the server is still starting', code: 'server_booting', step: 'closing_open_turns' }
    expect(decodeBootingRefusal(503, body)).toEqual({ kind: 'booting', step: 'closing_open_turns' })
    expect(decodeBootingRefusal(500, body)).toBeNull()
    expect(decodeBootingRefusal(503, { error: 'the store could not be read', code: 'store_unavailable' })).toBeNull()
    expect(decodeBootingRefusal(503, null)).toBeNull()
  })
})

describe('core/transport on a server that is starting', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    setServerBoot({ kind: 'serving' })
  })

  afterEach(() => {
    resetAuthStateForTests()
    setServerBoot({ kind: 'serving' })
  })

  it('fails with the booting code and tells the shell which step the server is on', async () => {
    const fetchMock = vi.fn(async () =>
      jsonResponse({ error: 'the server is still starting', code: 'server_booting', step: 'starting_executors' }, 503),
    )
    const res = await apiGet('/api/v1/music/capabilities', { fetchImpl: fetchMock as unknown as typeof fetch })
    expect(res).toMatchObject({
      ok: false,
      error: { kind: 'server', status: 503, code: 'server_booting', retryable: true },
    })
    expect(serverBoot.value).toEqual({ kind: 'booting', step: 'starting_executors' })
  })

  it('leaves the boot state alone for a 503 that is not the booting refusal', async () => {
    const fetchMock = vi.fn(async () =>
      jsonResponse({ error: 'the store could not be read', code: 'store_unavailable' }, 503),
    )
    const res = await apiGet('/api/v1/music/capabilities', { fetchImpl: fetchMock as unknown as typeof fetch })
    expect(res).toMatchObject({ ok: false, error: { status: 503, code: 'store_unavailable' } })
    expect(serverBoot.value).toEqual({ kind: 'serving' })
  })
})

describe('core/server-boot-watch', () => {
  afterEach(() => {
    vi.useRealTimers()
    vi.unstubAllGlobals()
    setServerBoot({ kind: 'serving' })
  })

  it('probes /health/ready and reports a connection that fails as unreachable', async () => {
    const down = vi.fn(async () => {
      throw new TypeError('Failed to fetch')
    })
    expect(await probeServerBoot(down as unknown as typeof fetch)).toEqual({
      boot: { kind: 'unreachable', reason: 'Failed to fetch' },
    })
    expect(down).toHaveBeenCalledWith('/health/ready', expect.objectContaining({ cache: 'no-store' }))
  })

  it('follows the start from a booting refusal until the server serves, then stops asking', async () => {
    vi.useFakeTimers()
    const answers = [
      jsonResponse({ ready: false, phase: 'blocking', step: 'activating_owner_state' }, 503),
      jsonResponse({ ready: false, phase: 'blocking', step: 'starting_keeper_loops' }, 503),
      jsonResponse({ ready: true, phase: 'ready' }, 200),
    ]
    const fetchMock = vi.fn(async () => answers.shift() ?? jsonResponse({ ready: true, phase: 'ready' }, 200))
    vi.stubGlobal('fetch', fetchMock)

    setServerBoot({ kind: 'booting', step: 'closing_open_turns' })
    const stop = startServerBootWatch()
    await vi.advanceTimersByTimeAsync(0)
    expect(serverBoot.value).toEqual({ kind: 'booting', step: 'activating_owner_state' })

    await vi.advanceTimersByTimeAsync(SERVER_BOOT_POLL_MS)
    expect(serverBoot.value).toEqual({ kind: 'booting', step: 'starting_keeper_loops' })

    await vi.advanceTimersByTimeAsync(SERVER_BOOT_POLL_MS)
    expect(serverBoot.value).toEqual({ kind: 'serving' })

    const callsWhenServing = fetchMock.mock.calls.length
    await vi.advanceTimersByTimeAsync(SERVER_BOOT_POLL_MS * 5)
    expect(fetchMock.mock.calls.length).toBe(callsWhenServing)
    stop()
  })
})
