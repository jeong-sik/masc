import { describe, expect, it, vi } from 'vitest'
import { act, fireEvent, render, waitFor } from '@testing-library/react'
import { h } from '../../lib/html'
import { ok } from '../../lib/result'
import { bumpSessionEpoch } from '../../core/auth'
import { shellToasts } from '../../shell/shell-state'
import type { PatchbaySnapshot } from '../../patchbay/patchbay-model'
import { PatchbayRack } from './patchbay-rack'
import { shippedPresetTemplates } from './patchbay-server-presets.test-fixture'
import type { PatchbayTransport } from '../../patchbay/patchbay-relay'
import {
  blankRackSnapshot,
  cableCount,
  chassisEl,
  choosePatch,
  connectByDrag,
  container,
  leavePage,
  leaveRack,
  makeAndReview,
  makeMockTransport,
  mountListening,
  mountRack,
  openPresetMenu,
  OUT_JACK,
  patchbayChanged,
  patchSelect,
  previewPreset,
  q,
  saveButton,
  setUpRack,
  storedWithCable,
  templateItem,
  twoPatches,
} from './patchbay-rack.test-fixture'
import { makeFixtureSnapshot } from './patchbay-snapshot.test-fixture'

describe('unsaved edits on the rack', () => {
  setUpRack()

  it('shows the unsaved patch again when the rack is left and reopened, until it is saved', async () => {
    const savedCalls: Array<{ id: string; toml: string }> = []
    await mountRack(blankRackSnapshot(), { savedCalls })
    expect(leavePage()).toBe(false)
    await connectByDrag()
    expect(cableCount()).toBe(1)
    expect(leavePage()).toBe(true)

    await leaveRack()
    expect(leavePage()).toBe(true)
    await mountRack(blankRackSnapshot(), { savedCalls })
    expect(patchSelect().value).toBe('blank-rack')
    expect(cableCount()).toBe(1)
    expect(saveButton().disabled).toBe(false)
    expect(saveButton().textContent).toContain('*')

    await act(async () => {
      fireEvent.click(saveButton())
    })
    await waitFor(() => {
      expect(savedCalls).toHaveLength(1)
    })
    expect(savedCalls[0]!.toml).toContain(`from = "${OUT_JACK}"`)
    expect(leavePage()).toBe(false)

    // Saved: reopening shows what the workspace holds.
    await leaveRack()
    await mountRack(blankRackSnapshot())
    expect(cableCount()).toBe(0)
    expect(saveButton().disabled).toBe(true)
  })

  it('brings back a patch that was never saved as a new one', async () => {
    const savedCalls: Array<{ id: string; toml: string }> = []
    const noPatches: PatchbaySnapshot = { ...makeFixtureSnapshot(), patches: [] }
    await mountRack(noPatches)
    await connectByDrag()
    expect(patchSelect().value).toBe('patch-1')

    await leaveRack()
    await mountRack(noPatches, { savedCalls })
    expect(patchSelect().value).toBe('patch-1')
    expect(cableCount()).toBe(1)
    await act(async () => {
      fireEvent.click(saveButton())
    })
    await waitFor(() => {
      expect(savedCalls).toHaveLength(1)
    })
    expect(savedCalls[0]!.id).toBe('patch-1')
  })

  it('keeps the unsaved patch through the load that follows reopening and through a refresh, until the reader drops it', async () => {
    const transport: PatchbayTransport = {
      ...makeMockTransport([]),
      loadSnapshot: vi.fn(async () => ok(blankRackSnapshot())),
    }
    const mountLoading = async (refreshToken: number) => {
      await act(async () => {
        render(h(PatchbayRack, { isAdmin: true, canWrite: true, transport, refreshToken }), { container })
      })
      await waitFor(() => {
        expect(chassisEl().getAttribute('data-loading')).toBe('false')
      })
    }
    await mountLoading(0)
    await connectByDrag()
    expect(cableCount()).toBe(1)

    await leaveRack()
    await mountLoading(0)
    expect(transport.loadSnapshot).toHaveBeenCalledTimes(2)
    expect(cableCount()).toBe(1)
    expect(saveButton().disabled).toBe(false)
    // The rack around the patch is the one just loaded.
    expect(container.querySelector('[data-testid="pb-mod-group-builders"]')).not.toBeNull()
    // A deliberate switch to the connected layout still keeps the unsaved cable across a refresh.
    await act(async () => { fireEvent.click(q('pb-connected-only')!) })
    expect(q('pb-connected')).not.toBeNull()
    expect(cableCount()).toBe(1)

    // A refresh reads the list again and leaves the edits where they are.
    // The receipt belongs to the draft. It must not cover the refresh button.
    const toastMark = Math.max(0, ...shellToasts.peek().map((t) => t.id))
    expect(q('pb-draft-refreshed')).toBeNull()
    await mountLoading(1)
    expect(transport.loadSnapshot).toHaveBeenCalledTimes(3)
    expect(q('pb-connected')).not.toBeNull()
    expect(cableCount()).toBe(1)
    expect(leavePage()).toBe(true)
    const status = q('pb-draft-refreshed')?.closest('[role="status"]')
    expect(status).toBeTruthy()
    const first = status?.textContent
    await mountLoading(2)
    expect(transport.loadSnapshot).toHaveBeenCalledTimes(4)
    expect(q('pb-draft-refreshed')?.closest('[role="status"]')).toBe(status)
    expect(status?.textContent).not.toBe(first)
    expect(cableCount()).toBe(1)
    expect(saveButton().disabled).toBe(false)
    expect(shellToasts.peek().filter((t) => t.id > toastMark)).toEqual([])

    // The reader drops them: the stored patch is back and nothing is held.
    await act(async () => {
      fireEvent.click(q('patchbay-revert-btn')!)
    })
    expect(q('patchbay-unsaved-save')).toBeNull()
    await act(async () => {
      fireEvent.click(q('patchbay-unsaved-discard')!)
    })
    expect(cableCount()).toBe(0)
    expect(q('patchbay-unsaved-ask')).toBeNull()
    expect(q('patchbay-revert-btn')).toBeNull()
    expect(q('pb-draft-refreshed')).toBeNull()
    expect(leavePage()).toBe(false)
    await leaveRack()
    await mountLoading(1)
    expect(cableCount()).toBe(0)
  })

  it.each(['edit', 'cancel', 'continue'] as const)(
    'honours %s while the save before opening another patch is in flight',
    async (choice) => {
      let release!: () => void
      const held = new Promise<void>((resolve) => { release = resolve })
      const writes: Array<{ id: string; toml: string }> = []
      const base = makeMockTransport(writes)
      const transport: PatchbayTransport = {
        ...base,
        savePatch: async (id, toml, createOnly) => {
          await held
          return base.savePatch(id, toml, createOnly)
        },
      }
      await mountRack(twoPatches(), { transport })
      await connectByDrag()
      await choosePatch('triage')
      await act(async () => { fireEvent.click(q('patchbay-unsaved-save')!) })
      if (choice === 'edit') await act(async () => { fireEvent.click(q('pb-wake-AT_TICK')!) })
      if (choice === 'cancel') await act(async () => { fireEvent.click(q('patchbay-unsaved-cancel')!) })
      await act(async () => { release() })
      await waitFor(() => expect(writes).toHaveLength(1))
      expect(writes[0]!.toml).toContain('wake = "now"')
      expect(q('patchbay-unsaved-ask')).toBeNull()
      expect(patchSelect().value).toBe(choice === 'continue' ? 'triage' : 'blank-rack')
      expect(leavePage()).toBe(choice === 'edit')
      if (choice === 'edit') {
        expect(q('pb-wake-AT_TICK')?.getAttribute('aria-pressed')).toBe('true')
        await act(async () => { fireEvent.click(saveButton()) })
        await waitFor(() => expect(writes).toHaveLength(2))
        expect(writes[1]!.toml).toContain('wake = "at_tick"')
      }
    },
  )

  it('keeps typing begun after the move was requested, even if saving has already started', async () => {
    let release!: () => void
    const held = new Promise<void>((resolve) => { release = resolve })
    const base = makeMockTransport([])
    const transport: PatchbayTransport = { ...base, savePatch: async (...args) => {
      await held
      return base.savePatch(...args)
    } }
    await mountRack(twoPatches(), { transport })
    await connectByDrag()
    await act(async () => { fireEvent.click(q('patchbay-rename-btn')!) })
    await choosePatch('triage')
    await act(async () => { fireEvent.click(q('patchbay-unsaved-save')!) })
    await act(async () => { fireEvent.input(q('patchbay-rename-name')!, { target: { value: 'after save' } }) })
    expect(q('patchbay-unsaved-ask')).toBeNull()
    await act(async () => { release() })
    expect(patchSelect().value).toBe('blank-rack')
    expect((q('patchbay-rename-name') as HTMLInputElement).value).toBe('after save')
  })

  it.each(['removed', 'rewired'])('uses the latest patch list after the destination was %s during save', async (change) => {
    const snapshot = twoPatches()
    const destination = snapshot.patches[1]!
    const next = { current: change === 'removed' ? blankRackSnapshot() : {
      ...snapshot, patches: [snapshot.patches[0]!, { ...destination, cables: [] }],
    } }
    const { send, transport } = await mountListening(snapshot, next)
    let release!: () => void
    const held = new Promise<void>((resolve) => { release = resolve })
    vi.mocked(transport.savePatch).mockImplementationOnce(async (id, toml) => {
      await held
      return ok({ kind: 'saved', patch: { ...storedWithCable().patches[0]!, id, toml } })
    })
    await connectByDrag()
    await choosePatch(destination.id)
    await act(async () => { fireEvent.click(q('patchbay-unsaved-save')!) })
    await send(patchbayChanged())
    await act(async () => { release() })
    if (change === 'removed') {
      expect(patchSelect().value).toBe('blank-rack')
      expect(q('patchbay-error')).not.toBeNull()
    } else {
      expect(patchSelect().value).toBe(destination.id)
      expect(cableCount()).toBe(0)
    }
  })

  const twoPatchSnapshot = (): PatchbaySnapshot => {
    const base = blankRackSnapshot()
    return { ...base, patches: [base.patches[0]!, { ...base.patches[0]!, id: 'other', name: 'other' }] }
  }

  it('moves to the first patch when the one on the rack was removed elsewhere', async () => {
    const base = blankRackSnapshot()
    const wired = { ...storedWithCable().patches[0]!, id: 'other', name: 'other' }
    const next = { current: blankRackSnapshot() }
    // The saved patch the rack reports showing. A select whose value names no option
    // still shows its first one, so the select alone cannot tell the choice moved.
    const shown: Array<string | null> = []
    const { send } = await mountListening(
      { ...base, patches: [base.patches[0]!, wired] },
      next,
      (patchId) => shown.push(patchId),
    )
    await choosePatch('other')
    expect(cableCount()).toBe(1)
    expect(shown.at(-1)).toBe('other')

    await send(patchbayChanged())
    await waitFor(() => {
      expect(shown.at(-1)).toBe('blank-rack')
    })
    // The first patch is on the rack: its identity line is drawn, and the removed
    // patch's cable left with it.
    expect(q('pb-lane-head-btn')).not.toBeNull()
    expect(cableCount()).toBe(0)
    expect(leavePage()).toBe(false)
  })

  it('opens another patch at once when nothing is unsaved', async () => {
    await mountRack(twoPatchSnapshot())
    await choosePatch('other')
    expect(q('patchbay-unsaved-ask')).toBeNull()
    expect(patchSelect().value).toBe('other')
  })

  it('asks before another patch replaces unsaved edits, and drops them only when told to', async () => {
    await mountRack(twoPatchSnapshot())
    await connectByDrag()
    expect(cableCount()).toBe(1)

    await choosePatch('other')
    expect(q('patchbay-unsaved-ask')?.textContent).toContain('blank-rack')
    expect(patchSelect().value).toBe('blank-rack')
    expect(cableCount()).toBe(1)

    await act(async () => {
      fireEvent.click(q('patchbay-unsaved-cancel')!)
    })
    expect(q('patchbay-unsaved-ask')).toBeNull()
    expect(patchSelect().value).toBe('blank-rack')
    expect(cableCount()).toBe(1)
    expect(leavePage()).toBe(true)

    await choosePatch('other')
    await act(async () => {
      fireEvent.click(q('patchbay-unsaved-discard')!)
    })
    expect(q('patchbay-unsaved-ask')).toBeNull()
    expect(patchSelect().value).toBe('other')
    expect(cableCount()).toBe(0)
    expect(leavePage()).toBe(false)
  })

  it('saves the edits and then opens the other patch', async () => {
    const savedCalls: Array<{ id: string; toml: string }> = []
    await mountRack(twoPatchSnapshot(), { savedCalls })
    await connectByDrag()
    await choosePatch('other')
    await act(async () => {
      fireEvent.click(q('patchbay-unsaved-save')!)
    })
    await waitFor(() => {
      expect(patchSelect().value).toBe('other')
    })
    expect(savedCalls).toHaveLength(1)
    expect(savedCalls[0]!.id).toBe('blank-rack')
    expect(savedCalls[0]!.toml).toContain(`from = "${OUT_JACK}"`)
    expect(q('patchbay-unsaved-ask')).toBeNull()
    expect(leavePage()).toBe(false)
  })

  it('stays on the edited patch when the save before the move is refused', async () => {
    const transport: PatchbayTransport = {
      ...makeMockTransport([]),
      savePatch: vi.fn(async () => ok({ kind: 'validation_failure' as const, reason: 'cable c-1: unknown jack' })),
    }
    await mountRack(twoPatchSnapshot(), { transport })
    await connectByDrag()
    await choosePatch('other')
    await act(async () => {
      fireEvent.click(q('patchbay-unsaved-save')!)
    })
    await waitFor(() => {
      expect(q('patchbay-error')?.textContent).toContain('unknown jack')
    })
    expect(patchSelect().value).toBe('blank-rack')
    expect(cableCount()).toBe(1)
    expect(q('patchbay-unsaved-ask')).not.toBeNull()
  })

  it('asks before a new patch replaces unsaved edits', async () => {
    await mountRack(twoPatchSnapshot())
    await connectByDrag()
    await act(async () => {
      fireEvent.click(q('patchbay-new-patch-btn')!)
    })
    await act(async () => {
      fireEvent.submit(q('patchbay-new-patch-input')!.closest('form')!)
    })
    expect(q('patchbay-unsaved-ask')?.textContent).toContain('새 패치')
    expect(patchSelect().value).toBe('blank-rack')
    expect(cableCount()).toBe(1)

    const toastMark = Math.max(0, ...shellToasts.peek().map((t) => t.id))
    await act(async () => {
      fireEvent.click(q('patchbay-unsaved-discard')!)
    })
    expect(patchSelect().value).toBe('patch-1')
    expect(cableCount()).toBe(0)
    // An empty patch has nothing to be told about.
    expect(shellToasts.peek().filter((t) => t.id > toastMark)).toEqual([])
  })

  it('asks before a template replaces unsaved edits, and says what it opened once it has', async () => {
    await mountRack({ ...twoPatchSnapshot(), templates: [makeAndReview(), ...shippedPresetTemplates] })
    await connectByDrag()
    await openPresetMenu()
    const toastMark = Math.max(0, ...shellToasts.peek().map((t) => t.id))
    await act(async () => {
      fireEvent.click(templateItem('make-and-review')!)
    })
    // The edits stay on the rack and nothing is said to be open yet.
    expect(q('patchbay-unsaved-ask')?.textContent).toContain('템플릿을 새 패치로 열기 전에')
    expect(patchSelect().value).toBe('blank-rack')
    expect(cableCount()).toBe(1)
    expect(shellToasts.peek().filter((t) => t.id > toastMark)).toEqual([])

    await act(async () => {
      fireEvent.click(q('patchbay-unsaved-cancel')!)
    })
    expect(patchSelect().value).toBe('blank-rack')
    expect(shellToasts.peek().filter((t) => t.id > toastMark)).toEqual([])

    await openPresetMenu()
    await act(async () => {
      fireEvent.click(templateItem('make-and-review')!)
    })
    await act(async () => {
      fireEvent.click(q('patchbay-unsaved-discard')!)
    })
    expect(patchSelect().value).toBe('make-and-review')
    expect(shellToasts.peek().filter((t) => t.id > toastMark).map((t) => t.message).join(' ')).toContain('꺼진 초안 make-and-review')
  })

  it('opens a template under the next id when the edits it asked about were saved under its own', async () => {
    const savedCalls: Array<{ id: string; toml: string }> = []
    await mountRack({ ...blankRackSnapshot(), templates: [makeAndReview()] }, { savedCalls })
    // The template is on the rack, unsaved, under its own id. It is asked for again.
    await openPresetMenu()
    await act(async () => {
      fireEvent.click(templateItem('make-and-review')!)
    })
    expect(patchSelect().value).toBe('make-and-review')
    await openPresetMenu()
    const toastMark = Math.max(0, ...shellToasts.peek().map((t) => t.id))
    await act(async () => {
      fireEvent.click(templateItem('make-and-review')!)
    })
    expect(q('patchbay-unsaved-ask')).not.toBeNull()

    await act(async () => {
      fireEvent.click(q('patchbay-unsaved-save')!)
    })
    await waitFor(() => {
      expect(savedCalls.map((call) => call.id)).toEqual(['make-and-review'])
    })
    // The first is stored under the template's id, so the second takes the next one.
    await waitFor(() => {
      expect(patchSelect().value).toBe('make-and-review-1')
    })
    expect(shellToasts.peek().filter((t) => t.id > toastMark).map((t) => t.message).join(' ')).toContain('꺼진 초안 make-and-review-1')
  })

  it('asks about the edited patch a preset preview set aside before a template or a new patch replaces it', async () => {
    await mountRack({ ...twoPatchSnapshot(), templates: [makeAndReview(), ...shippedPresetTemplates] })
    await connectByDrag()
    await previewPreset()
    await openPresetMenu()
    await act(async () => {
      fireEvent.click(templateItem('make-and-review')!)
    })
    // The preview is left and the edited patch is back on the rack, with the question.
    expect(q('pb-preset-exit')).toBeNull()
    expect(q('patchbay-unsaved-ask')?.textContent).toContain('템플릿을 새 패치로 열기 전에')
    expect(patchSelect().value).toBe('blank-rack')
    expect(cableCount()).toBe(1)
    await act(async () => {
      fireEvent.click(q('patchbay-unsaved-cancel')!)
    })
    expect(patchSelect().value).toBe('blank-rack')
    expect(cableCount()).toBe(1)

    // A new patch made during a preview asks the same way.
    await previewPreset()
    await act(async () => {
      fireEvent.click(q('patchbay-new-patch-btn')!)
    })
    await act(async () => {
      fireEvent.submit(q('patchbay-new-patch-input')!.closest('form')!)
    })
    expect(q('pb-preset-exit')).toBeNull()
    expect(q('patchbay-unsaved-ask')?.textContent).toContain('새 패치를 만들기 전에')
    expect(cableCount()).toBe(1)
    await act(async () => {
      fireEvent.click(q('patchbay-unsaved-discard')!)
    })
    expect(patchSelect().value).toBe('patch-1')
  })

  it('asks about the edited patch a preset preview set aside before another patch replaces it', async () => {
    await mountRack(twoPatchSnapshot())
    await connectByDrag()
    await previewPreset()

    // Another patch: the preview ends, the edited patch is back, and the question is about it.
    await choosePatch('other')
    expect(q('pb-preset-exit')).toBeNull()
    expect(patchSelect().value).toBe('blank-rack')
    expect(cableCount()).toBe(1)
    expect(q('patchbay-unsaved-ask')?.textContent).toContain('blank-rack')
    await act(async () => {
      fireEvent.click(q('patchbay-unsaved-cancel')!)
    })

    // The patch that was set aside: it comes back with its edits and nothing is asked.
    await previewPreset()
    await choosePatch('blank-rack')
    expect(q('pb-preset-exit')).toBeNull()
    expect(q('patchbay-unsaved-ask')).toBeNull()
    expect(patchSelect().value).toBe('blank-rack')
    expect(cableCount()).toBe(1)
    expect(leavePage()).toBe(true)
  })

  it('brings the edited patch back when a refresh ends the preview that set it aside', async () => {
    const transport: PatchbayTransport = {
      ...makeMockTransport([]),
      loadSnapshot: vi.fn(async () => ok(blankRackSnapshot())),
    }
    const mountLoading = async (refreshToken: number) => {
      await act(async () => {
        render(h(PatchbayRack, { isAdmin: true, canWrite: true, transport, refreshToken }), { container })
      })
      await waitFor(() => {
        expect(chassisEl().getAttribute('data-loading')).toBe('false')
      })
    }
    await mountLoading(0)
    await connectByDrag()
    await previewPreset()

    await mountLoading(1)
    expect(transport.loadSnapshot).toHaveBeenCalledTimes(2)
    expect(q('pb-preset-exit')).toBeNull()
    expect(patchSelect().value).toBe('blank-rack')
    expect(cableCount()).toBe(1)
    expect(saveButton().disabled).toBe(false)
    expect(leavePage()).toBe(true)
  })

  it('forgets the unsaved patch when the session changes', async () => {
    await mountRack(blankRackSnapshot())
    await connectByDrag()
    await leaveRack()
    bumpSessionEpoch()
    expect(leavePage()).toBe(false)
    await mountRack(blankRackSnapshot())
    expect(cableCount()).toBe(0)
    expect(saveButton().disabled).toBe(true)
  })
})
