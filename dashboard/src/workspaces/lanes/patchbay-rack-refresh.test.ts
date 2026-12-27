import { describe, expect, it, vi } from 'vitest'
import { act, fireEvent, render, waitFor } from '@testing-library/react'
import { h } from '../../lib/html'
import { err, ok } from '../../lib/result'
import * as observer from '../../core/observer'
import type { ObserverListener } from '../../core/observer'
import { shellToasts } from '../../shell/shell-state'
import { forgetUnsavedPatch } from '../../patchbay/patchbay-drafts'
import { PatchbayRack } from './patchbay-rack'
import type { PatchbayTransport } from '../../patchbay/patchbay-relay'
import {
  blankRackSnapshot,
  cableCount,
  chassisEl,
  connectByDrag,
  container,
  leavePage,
  makeMockTransport,
  makeRecordingTransport,
  mountListening,
  mountRack,
  patchbayChanged,
  patchSelect,
  q,
  saveButton,
  setUpRack,
  storedWithCable,
} from './patchbay-rack.test-fixture'

describe('the rack hears of changes', () => {
  setUpRack()

  it.each(['mount', 'refresh'])('rereads a change received during the %s request', async (phase) => {
    const listeners = new Set<ObserverListener>()
    vi.spyOn(observer, 'subscribeObserverFrames').mockImplementation((listener) => {
      listeners.add(listener)
      return () => { listeners.delete(listener) }
    })
    const first = storedWithCable()
    let release: () => void = () => {}
    const held = new Promise<void>((resolve) => { release = resolve })
    // A concurrent Relay subscriber shares the in-flight response, even after a change.
    let settled = false
    const transport: PatchbayTransport = {
      ...makeMockTransport([]),
      loadSnapshot: vi.fn(async () => {
        if (settled) return ok(first)
        await held
        settled = true
        return ok(first)
      }),
    }
    const rack = (refreshToken: number) => h(PatchbayRack, {
      isAdmin: true, canWrite: true, transport, refreshToken,
      initialSnapshot: phase === 'refresh' ? first : undefined,
    })
    await act(async () => { render(rack(0), { container }) })
    if (phase === 'refresh') await act(async () => { render(rack(1), { container }) })
    expect(transport.loadSnapshot).toHaveBeenCalledTimes(1)
    await act(async () => {
      for (const listener of listeners) listener(patchbayChanged())
      release()
    })
    await waitFor(() => expect(chassisEl().getAttribute('data-loading')).toBe('false'))
    expect(transport.loadSnapshot).toHaveBeenCalledTimes(2)
  })

  it('rereads a change during the lookup for a free patch id without losing edits', async () => {
    const listeners = new Set<ObserverListener>()
    vi.spyOn(observer, 'subscribeObserverFrames').mockImplementation((listener) => {
      listeners.add(listener)
      return () => { listeners.delete(listener) }
    })
    let release: () => void = () => {}
    const held = new Promise<void>((resolve) => { release = resolve })
    const listed = { ...storedWithCable(), patches: [] }
    const transport: PatchbayTransport = {
      ...makeRecordingTransport([], { refusals: 1 }),
      loadSnapshot: vi.fn()
        .mockImplementationOnce(async () => { await held; return ok(listed) })
        .mockImplementation(async () => ok(listed)),
    }
    await mountRack(listed, { transport })
    await connectByDrag()
    await act(async () => { fireEvent.click(saveButton()) })
    expect(transport.loadSnapshot).toHaveBeenCalledTimes(1)
    await act(async () => {
      for (const listener of listeners) listener(patchbayChanged())
      release()
    })
    await waitFor(() => expect(patchSelect().value).toBe('patch-2'))
    expect(transport.loadSnapshot).toHaveBeenCalledTimes(2)
    expect(cableCount()).toBe(1)
    expect(saveButton().disabled).toBe(false)
  })

  it('reads the patches again when the server says the patchbay changed, and on no other dataset', async () => {
    const next = { current: storedWithCable() }
    const { transport, send } = await mountListening(blankRackSnapshot(), next)
    expect(cableCount()).toBe(0)

    await send({ ...patchbayChanged(), data: { type: 'workspace_dataset_changed', dataset: 'machine_live' } })
    expect(transport.loadSnapshot).toHaveBeenCalledTimes(1)

    await send(patchbayChanged())
    await waitFor(() => {
      expect(cableCount()).toBe(1)
    })
    expect(transport.loadSnapshot).toHaveBeenCalledTimes(2)
    // A stored copy is not an edit.
    expect(leavePage()).toBe(false)
  })

  it('reads the clock again with the patches, so a cable that rang between two ticks is drawn 최근 활동', async () => {
    vi.useFakeTimers({ toFake: ['Date'] })
    try {
      const tick = 1_800_000_000
      vi.setSystemTime(tick * 1000)
      const rang = storedWithCable()
      const next = {
        current: {
          ...rang,
          patches: [{
            ...rang.patches[0]!,
            cables: rang.patches[0]!.cables.map((c) => ({ ...c, lastFiredAt: tick + 5.5, lastSubjectKey: 'task-1' })),
          }],
        },
      }
      const { send } = await mountListening(storedWithCable(), next)
      // 5.5 s after the last tick the cable rings and the server says so; the next tick is 4.5 s away.
      vi.setSystemTime((tick + 5.5) * 1000)
      await send(patchbayChanged())
      await waitFor(() => {
        expect(container.querySelector('[data-testid="patchbay-cable-stored-cable"]')?.getAttribute('data-flow-state')).toBe('live')
      })
    } finally {
      vi.useRealTimers()
    }
  })

  it('releases focus and Escape when a live update removes the open module picker', async () => {
    const { send } = await mountListening(storedWithCable(), { current: blankRackSnapshot() })
    const fullscreen = container.querySelector<HTMLButtonElement>('[data-testid="pb-fullscreen-toggle"]')!
    await act(async () => { fireEvent.click(fullscreen) })
    await act(async () => { fireEvent.click(container.querySelector('[data-testid="pb-modules-menu-btn"]')!) })
    expect(container.querySelector('[data-testid="pb-modules-menu"]')?.contains(document.activeElement)).toBe(true)
    await send(patchbayChanged())
    await waitFor(() => expect(container.querySelector('[data-testid="pb-modules-menu-btn"]')).toBeNull())
    expect(document.activeElement).toBe(fullscreen)
    await act(async () => { fireEvent.keyDown(fullscreen, { key: 'Escape' }) })
    expect(fullscreen.getAttribute('aria-pressed')).toBe('false')
  })

  it('keeps unsaved edits through an announced change and says nothing about it', async () => {
    const next = { current: blankRackSnapshot() }
    const { transport, send } = await mountListening(blankRackSnapshot(), next)
    await connectByDrag()
    expect(cableCount()).toBe(1)
    const toastMark = Math.max(0, ...shellToasts.peek().map((t) => t.id))

    await send(patchbayChanged())
    await waitFor(() => {
      expect(transport.loadSnapshot).toHaveBeenCalledTimes(2)
    })
    expect(cableCount()).toBe(1)
    expect(saveButton().disabled).toBe(false)
    expect(leavePage()).toBe(true)
    expect(shellToasts.peek().filter((t) => t.id > toastMark)).toHaveLength(0)
    forgetUnsavedPatch()
  })

  it('reads once more after a burst, not once per frame', async () => {
    const next = { current: storedWithCable() }
    let release: () => void = () => {}
    const held = new Promise<void>((resolve) => { release = resolve })
    const { transport, send } = await mountListening(blankRackSnapshot(), next)
    const answer = transport.loadSnapshot as ReturnType<typeof vi.fn>
    answer.mockImplementationOnce(async () => {
      await held
      return ok(blankRackSnapshot())
    })

    await send(patchbayChanged())
    await send(patchbayChanged())
    await send(patchbayChanged())
    expect(transport.loadSnapshot).toHaveBeenCalledTimes(2)
    await act(async () => {
      release()
    })
    // The changes heard while the read ran start one read, and it sees the last one.
    await waitFor(() => {
      expect(cableCount()).toBe(1)
    })
    expect(transport.loadSnapshot).toHaveBeenCalledTimes(3)
  })

  it('reads again when the observer stream comes back, and not when it drops', async () => {
    const next = { current: storedWithCable() }
    const { transport, reconnect, resync } = await mountListening(blankRackSnapshot(), next)
    expect(cableCount()).toBe(0)

    await resync()
    expect(transport.loadSnapshot).toHaveBeenCalledTimes(1)
    await reconnect()
    await waitFor(() => {
      expect(cableCount()).toBe(1)
    })
    expect(transport.loadSnapshot).toHaveBeenCalledTimes(2)
  })

  it('tells the observer the view caught up only when a read lands', async () => {
    const next = { current: storedWithCable() }
    const { transport, send, synced } = await mountListening(blankRackSnapshot(), next)
    expect(synced).not.toHaveBeenCalled()

    await send(patchbayChanged())
    await waitFor(() => {
      expect(cableCount()).toBe(1)
    })
    expect(synced).toHaveBeenCalledTimes(1)

    const answer = transport.loadSnapshot as ReturnType<typeof vi.fn>
    answer.mockImplementationOnce(async () =>
      err({ kind: 'server', status: 500, code: null, message: 'read failed', retryable: true }))
    await send(patchbayChanged())
    await waitFor(() => {
      expect(q('patchbay-error')?.textContent).toContain('read failed')
    })
    expect(synced).toHaveBeenCalledTimes(1)
  })
})
