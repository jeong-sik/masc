import { describe, expect, it, vi } from 'vitest'
import { act, fireEvent, render, waitFor, within } from '@testing-library/react'
import { err, ok } from '../../lib/result'
import * as clipboard from '../../components/common/copyable-code'
import { shellToasts } from '../../shell/shell-state'
import { type PatchbaySnapshot, nextFreePatchId } from '../../patchbay/patchbay-model'
import { storageFailureMessage } from './patchbay-rack-helpers'
import { shippedPresetTemplates } from './patchbay-server-presets.test-fixture'
import type { PatchbayTransport } from '../../patchbay/patchbay-relay'
import {
  blankRackSnapshot,
  cableCount,
  choosePatch,
  connectByDrag,
  container,
  dragCableOutOf,
  IN_JACK,
  jackEl,
  leavePage,
  leaveRack,
  makeMockTransport,
  makeRecordingTransport,
  mountListening,
  mountRack,
  OUT_JACK,
  patchbayChanged,
  patchSelect,
  pointerAt,
  powerButton,
  previewPreset,
  q,
  saveButton,
  setUpRack,
  storedWithCable,
  twoPatches,
} from './patchbay-rack.test-fixture'
import { makeFixtureSnapshot } from './patchbay-snapshot.test-fixture'

describe('saving and naming a patch on the rack', () => {
  setUpRack()

  it('says a disk failure on save is the server disk, unlike a validation failure', async () => {
    for (const outcome of [
      { kind: 'storage_failure', reason: 'disk_full' },
      { kind: 'validation_failure', reason: 'invalid_toml' },
    ] as const) {
      const transport: PatchbayTransport = {
        ...makeMockTransport([]),
        savePatch: vi.fn(async () => ok(outcome)),
      }
      await mountRack({ ...makeFixtureSnapshot(), patches: [] }, { transport })
      await dragCableOutOf(OUT_JACK)
      await act(async () => {
        fireEvent.pointerUp(jackEl(IN_JACK)!, pointerAt(320, 350))
      })
      await act(async () => {
        fireEvent.click(container.querySelector('[data-testid="patchbay-save-btn"]') as HTMLButtonElement)
      })
      await waitFor(() => {
        expect(container.querySelector('[data-testid="patchbay-error"]')?.textContent).toContain(outcome.reason)
      })
      const shown = container.querySelector('[data-testid="patchbay-error"]')?.textContent ?? ''
      expect(shown.includes(storageFailureMessage(outcome.reason))).toBe(outcome.kind === 'storage_failure')
      await act(async () => {
        render(null, { container })
      })
    }
  })

  it('saves a patch no one saved yet as create-only, and a stored patch as a replacement', async () => {
    const newSaves: Array<{ id: string; toml: string; createOnly: boolean }> = []
    await mountRack({ ...makeFixtureSnapshot(), patches: [] }, { transport: makeRecordingTransport(newSaves) })
    await connectByDrag()
    await act(async () => {
      fireEvent.click(saveButton())
    })
    await waitFor(() => {
      expect(newSaves).toHaveLength(1)
    })
    expect(newSaves[0]!.id).toBe('patch-1')
    expect(newSaves[0]!.createOnly).toBe(true)

    await leaveRack()
    const storedSaves: Array<{ id: string; toml: string; createOnly: boolean }> = []
    await mountRack(blankRackSnapshot(), { transport: makeRecordingTransport(storedSaves) })
    await connectByDrag()
    await act(async () => {
      fireEvent.click(saveButton())
    })
    await waitFor(() => {
      expect(storedSaves).toHaveLength(1)
    })
    expect(storedSaves[0]!.id).toBe('blank-rack')
    expect(storedSaves[0]!.createOnly).toBe(false)
  })

  it('keeps the draft under a free id when the server says its id is already used', async () => {
    const base = makeFixtureSnapshot()
    // What the server lists by now: someone saved patch-1, and patch-2 is a file it cannot read.
    const listedAfterRefusal: PatchbaySnapshot = {
      ...base,
      patches: [{ ...base.patches[0]!, id: 'patch-1', name: 'theirs' }],
      refusedPatches: [{ idOrFile: 'patch-2', reason: 'invalid_toml', detail: 'not a patch' }],
    }
    const saves: Array<{ id: string; toml: string; createOnly: boolean }> = []
    await mountRack(
      { ...base, patches: [] },
      { transport: makeRecordingTransport(saves, { refusals: 1, listedAfterRefusal }) },
    )
    const shelf = () => container.querySelector<HTMLElement>('[data-pb-shelf-scroll="bot"]')!
    shelf().scrollLeft = 180
    await connectByDrag()
    expect(patchSelect().value).toBe('patch-1')
    expect(shelf().scrollLeft).toBe(180)
    const rack = within(container)
    await act(async () => { fireEvent.click(q('pb-connected-only')!) })
    await act(async () => { fireEvent.click(rack.getByRole('button', { name: '간격' })) })
    await act(async () => { fireEvent.click(rack.getByRole('button', { name: '곡선' })) })

    await act(async () => {
      fireEvent.click(saveButton())
    })
    await waitFor(() => {
      expect(patchSelect().value).toBe('patch-3')
    })
    // Nothing of the draft is lost, and the stored patch-1 is now listed beside it.
    expect(rack.getByRole('button', { name: '곡선', pressed: true })).toBeTruthy()
    expect(cableCount()).toBe(1)
    expect(saveButton().disabled).toBe(false)
    expect([...patchSelect().options].map((o) => o.value)).toEqual(['patch-3', 'patch-1'])
    const notice = container.querySelector('[data-testid="patchbay-error"]')?.textContent ?? ''
    expect(notice).toContain('patch-1')
    expect(notice).toContain('patch-3')

    await act(async () => {
      fireEvent.click(saveButton())
    })
    await waitFor(() => {
      expect(saves).toHaveLength(2)
    })
    expect(saves[1]!.id).toBe('patch-3')
    expect(saves[1]!.createOnly).toBe(true)
    expect(saves[1]!.toml).toContain(`from = "${OUT_JACK}"`)
  })

  it('does not give a new patch the id of a patch file it could not read', async () => {
    await mountRack({
      ...makeFixtureSnapshot(),
      patches: [],
      refusedPatches: [{ idOrFile: 'patch-1', reason: 'invalid_toml', detail: 'not a patch' }],
    })
    await connectByDrag()
    expect(patchSelect().value).toBe('patch-2')
  })

  it('applies a preset as create-only unless it replaces a patch this screen lists', async () => {
    const saves: Array<{ id: string; toml: string; createOnly: boolean }> = []
    await mountRack(
      { ...makeFixtureSnapshot(), patches: [] },
      { transport: makeRecordingTransport(saves, { refusals: 1 }) },
    )
    const applyPreset = async (mode: 'skip-only' | 'overwrite'): Promise<void> => {
      await act(async () => {
        fireEvent.click(container.querySelector('[data-testid="pb-preset-menu-btn"]') as HTMLButtonElement)
      })
      await act(async () => {
        fireEvent.click(container.querySelector('[data-testid="pb-preset-preset-it-studio"]') as HTMLButtonElement)
      })
      await act(async () => {
        fireEvent.click(container.querySelector('[data-testid="pb-preset-apply"]') as HTMLButtonElement)
      })
      if (mode === 'overwrite') {
        await act(async () => {
          fireEvent.click(container.querySelector('[data-testid="pb-preset-mode-overwrite"]') as HTMLInputElement)
        })
      }
      await act(async () => {
        fireEvent.click(container.querySelector('[data-testid="pb-preset-sheet-submit"]') as HTMLButtonElement)
      })
    }

    // The server already holds the preset's id: nothing is written and the sheet says so.
    await applyPreset('skip-only')
    await waitFor(() => {
      expect(saves).toHaveLength(1)
    })
    expect(saves[0]).toMatchObject({ id: 'preset-it-studio', createOnly: true })
    const refusal = container.querySelector('[data-testid="pb-preset-sheet-error"]')?.textContent ?? ''
    expect(refusal).toContain('preset-it-studio')
    expect(refusal).toContain('덮어쓰지 않았습니다')

    // Applied for real, the preset is listed; choosing to overwrite it is the one save that may replace.
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-sheet-submit"]') as HTMLButtonElement)
    })
    await waitFor(() => {
      expect(container.querySelector('[data-testid="pb-preset-sheet"]')).toBeNull()
    })
    expect(saves[1]).toMatchObject({ id: 'preset-it-studio', createOnly: true })
    await applyPreset('overwrite')
    await waitFor(() => {
      expect(saves).toHaveLength(3)
    })
    expect(saves[2]).toMatchObject({ id: 'preset-it-studio', createOnly: false })
  })

  it('numbers a taken patch id onward', () => {
    expect(nextFreePatchId('patch-1', ['patch-1', 'patch-2'])).toBe('patch-3')
    expect(nextFreePatchId('patch-1', [])).toBe('patch-2')
    expect(nextFreePatchId('release', ['release'])).toBe('release-1')
    expect(nextFreePatchId('my-flow', ['my-flow', 'my-flow-1'])).toBe('my-flow-2')
  })

  it('applies a typed name to the newly announced wiring and keeps the server description', async () => {
    const snapshot = twoPatches()
    const other = snapshot.patches[1]!
    const updated = { ...other, description: 'remote description',
      cables: other.cables.map((c) => ({ ...c, toJack: 'keeper:updated.in.inbox' })) }
    const { send, transport } = await mountListening(snapshot, {
      current: { ...snapshot, patches: [snapshot.patches[0]!, updated] },
    })
    await choosePatch(other.id)
    await act(async () => { fireEvent.click(q('patchbay-rename-btn')!) })
    await act(async () => { fireEvent.input(q('patchbay-rename-name')!, { target: { value: 'my title' } }) })
    await send(patchbayChanged())
    await act(async () => { fireEvent.submit(q('patchbay-rename-form')!) })
    await act(async () => { fireEvent.click(saveButton()) })
    const toml = vi.mocked(transport.savePatch).mock.calls[0]![1]
    expect(toml).toContain('name = "my title"')
    expect(toml).toContain('description = "remote description"')
    expect(toml).toContain('to = "keeper:updated.in.inbox"')
    expect(toml).not.toContain(IN_JACK)
  })

  it('does not rename a replacement patch when the original disappears', async () => {
    const { send, transport } = await mountListening(twoPatches(), { current: blankRackSnapshot() })
    await choosePatch('triage')
    await act(async () => { fireEvent.click(q('patchbay-rename-btn')!) })
    await act(async () => { fireEvent.input(q('patchbay-rename-name')!, { target: { value: 'keep for me' } }) })
    await send(patchbayChanged())
    await act(async () => { fireEvent.submit(q('patchbay-rename-form')!) })
    expect(patchSelect().value).toBe('blank-rack')
    expect((q('patchbay-rename-name') as HTMLInputElement).value).toBe('keep for me')
    expect(q('patchbay-error')).not.toBeNull()
    expect(leavePage()).toBe(false)
    expect(transport.savePatch).not.toHaveBeenCalled()
  })

  it.each(['create', 'cancel'] as const)(
    'keeps a typed new patch ID after the server withdraws a preset until %s',
    async (choice) => {
      const initial = { ...twoPatches(), templates: [...shippedPresetTemplates] }
      const { send, transport } = await mountListening(initial, { current: { ...initial, templates: [] } })
      await previewPreset()
      await act(async () => { fireEvent.click(q('patchbay-new-patch-btn')!) })
      const id = () => q('patchbay-new-patch-input') as HTMLInputElement | null
      await act(async () => { fireEvent.input(id()!, { target: { value: 'review-ideas' } }) })
      await send(patchbayChanged())
      await waitFor(() => expect(q('patchbay-error')?.textContent).toContain('프리셋'))
      expect(patchSelect().value).toBe('blank-rack')
      expect(id()?.value).toBe('review-ideas')
      const form = id()!.closest('form')!
      await act(async () => {
        if (choice === 'create') fireEvent.submit(form)
        else fireEvent.click(within(form).getByText('취소'))
      })
      expect(id()).toBeNull()
      expect(patchSelect().value).toBe(choice === 'create' ? 'review-ideas' : 'blank-rack')
      expect(transport.savePatch).not.toHaveBeenCalled()
    },
  )

  it('keeps a typed new patch ID until its form is submitted or cancelled', async () => {
    await mountRack(twoPatches())
    await act(async () => { fireEvent.click(q('patchbay-new-patch-btn')!) })
    await act(async () => {
      fireEvent.input(q('patchbay-new-patch-input')!, { target: { value: 'release-flow' } })
    })
    await choosePatch('triage')
    const field = q('patchbay-new-patch-input') as HTMLInputElement
    expect(field.value).toBe('release-flow')
    expect(document.activeElement).toBe(field)
    await act(async () => { fireEvent.submit(field.closest('form')!) })
    expect(patchSelect().value).toBe('release-flow')
    await choosePatch('triage')
    expect(q('patchbay-unsaved-ask')).not.toBeNull()
  })

  it('saves a newer edit to the just-created patch without creating it twice', async () => {
    let release!: () => void
    const held = new Promise<void>((resolve) => { release = resolve })
    const requests: Array<{ id: string; toml: string; createOnly: boolean }> = []
    const transport: PatchbayTransport = {
      ...makeMockTransport([]),
      savePatch: async (id, toml, createOnly) => {
        requests.push({ id, toml, createOnly })
        await held
        return ok({ kind: 'saved', patch: { ...storedWithCable().patches[0]!, id, toml } })
      },
    }
    await mountRack(twoPatches(), { transport })
    await makeNewPatch()
    await connectByDrag()
    await choosePatch('triage')
    await act(async () => { fireEvent.click(q('patchbay-unsaved-save')!) })
    expect((q('pb-preset-menu-btn') as HTMLButtonElement).disabled).toBe(true)
    expect((q('pb-walkthrough-menu-btn') as HTMLButtonElement).disabled).toBe(true)
    await act(async () => { fireEvent.click(q('pb-wake-AT_TICK')!) })
    await act(async () => { release() })
    expect(patchSelect().value).toBe(requests[0]!.id)
    expect(saveButton().disabled).toBe(false)
    await act(async () => { fireEvent.click(saveButton()) })
    expect(requests.map(({ id, createOnly }) => [id, createOnly])).toEqual([
      ['patch-1', true], ['patch-1', false],
    ])
    expect(requests[1]!.toml).toContain('wake = "at_tick"')
  })

  const powerState = () => q('patchbay-power-state')?.textContent?.trim()

  const toastsSince = (mark: number) =>
    shellToasts.peek().filter((t) => t.id > mark).map((t) => t.message).join(' ')
  const toastMarkNow = () => Math.max(0, ...shellToasts.peek().map((t) => t.id))
  const makeNewPatch = async () => {
    await act(async () => {
      fireEvent.click(q('patchbay-new-patch-btn')!)
    })
    await act(async () => {
      fireEvent.submit(q('patchbay-new-patch-input')!.closest('form')!)
    })
  }

  it('recovers the server revision after a lost first save response without creating another patch', async () => {
    const transport = makeMockTransport([])
    const offline = err({ kind: 'network' as const, status: 0, code: 'network', message: 'offline', retryable: true })
    vi.mocked(transport.savePatch).mockResolvedValueOnce(offline)
    const copy = vi.spyOn(clipboard, 'copyToClipboard').mockResolvedValue(true)
    const click = async (el: Element) => { await act(async () => { fireEvent.click(el) }) }
    const initial = blankRackSnapshot()
    await mountRack(initial, { transport })
    await makeNewPatch()
    await click(saveButton())
    const [id, toml, createOnly] = vi.mocked(transport.savePatch).mock.calls[0]!
    expect(createOnly).toBe(true)
    const stored = { ...initial.patches[0]!, id, name: id, enabled: false, toml, revision: 'accepted' }
    vi.mocked(transport.loadSnapshot)
      .mockResolvedValueOnce(offline)
      .mockResolvedValueOnce(ok({ ...initial, patches: [...initial.patches, stored] }))
    await click(q('patchbay-revert-btn')!)
    await click(q('patchbay-unsaved-copy')!)
    expect(copy).toHaveBeenCalledWith(toml)
    expect(q('patchbay-unsaved-save')).toBeNull()
    await click(q('patchbay-unsaved-discard')!)
    expect(leavePage()).toBe(true)
    expect(patchSelect().value).toBe(id)
    await click(q('patchbay-revert-btn')!)
    await click(q('patchbay-unsaved-discard')!)
    expect(leavePage()).toBe(false)
    expect(patchSelect().value).toBe(id)
    expect(transport.savePatch).toHaveBeenCalledTimes(1)
    expect(transport.deletePatch).not.toHaveBeenCalled()
    await click(powerButton())
    await click(saveButton())
    expect(vi.mocked(transport.savePatch).mock.calls[1]).toEqual([id, expect.any(String), false, stored.revision])
  })

  it.each(['empty', 'other'] as const)('reports a missing draft id without writing when the server returns %s', async mode => {
    const initial = { ...blankRackSnapshot(), patches: [] }
    const fresh = mode === 'empty' ? initial : blankRackSnapshot()
    const transport = makeMockTransport([])
    vi.mocked(transport.loadSnapshot).mockResolvedValueOnce(ok(fresh))
    await mountRack(initial, { transport })
    await connectByDrag()
    const id = patchSelect().value
    const mark = toastMarkNow()
    await act(async () => { fireEvent.click(q('patchbay-revert-btn')!) })
    expect(q('patchbay-unsaved-ask')?.textContent).toContain(id)
    await act(async () => { fireEvent.click(q('patchbay-unsaved-discard')!) })
    expect(transport.loadSnapshot).toHaveBeenCalledTimes(1)
    expect(transport.savePatch).not.toHaveBeenCalled()
    expect(transport.deletePatch).not.toHaveBeenCalled()
    expect(toastsSince(mark)).toContain(id)
    const other = fresh.patches[0]
    if (other) {
      expect(patchSelect().value).toBe(other.id)
      expect(toastsSince(mark)).toContain(other.id)
    }
    expect(cableCount()).toBe(0)
    expect(leavePage()).toBe(false)
  })

  it('starts a new patch switched off, says so when it is saved, and names the button by what it does', async () => {
    const savedCalls: Array<{ id: string; toml: string }> = []
    const base = makeMockTransport(savedCalls)
    // The stored patch comes back on or off as the document sent says.
    const transport: PatchbayTransport = {
      ...base,
      savePatch: vi.fn(async (id: string, toml: string, createOnly: boolean) => {
        const res = await base.savePatch(id, toml, createOnly)
        return res.ok && res.value.kind === 'saved'
          ? ok({ kind: 'saved' as const, patch: { ...res.value.patch, enabled: toml.includes('enabled = true') } })
          : res
      }),
    }
    await mountRack(blankRackSnapshot(), { transport })
    // A stored patch that is on: the visible state and the switch agree.
    expect(powerState()).toBe('켜짐')
    expect(powerButton().getAttribute('aria-checked')).toBe('true')

    await makeNewPatch()
    expect(patchSelect().value).toBe('patch-1')
    expect(powerState()).toBe('꺼짐')
    expect(powerButton().getAttribute('aria-checked')).toBe('false')

    let mark = toastMarkNow()
    await act(async () => {
      fireEvent.click(saveButton())
    })
    await waitFor(() => {
      expect(savedCalls).toHaveLength(1)
    })
    expect(savedCalls[0]!.toml).toContain('enabled = false')
    await waitFor(() => {
      expect(toastsSince(mark)).toContain('꺼져 있습니다')
    })

    await act(async () => {
      fireEvent.click(powerButton())
    })
    expect(powerState()).toBe('켜짐')
    expect(powerButton().getAttribute('aria-checked')).toBe('true')
    mark = toastMarkNow()
    await act(async () => {
      fireEvent.click(saveButton())
    })
    await waitFor(() => {
      expect(savedCalls).toHaveLength(2)
    })
    expect(savedCalls[1]!.toml).toContain('enabled = true')
    await waitFor(() => {
      expect(toastsSince(mark)).toContain('저장됨')
    })
    expect(toastsSince(mark)).not.toContain('꺼져 있습니다')
  })

  it('makes the patch a first cable starts switched off, and says how to turn it on', async () => {
    await mountRack({ ...makeFixtureSnapshot(), patches: [] })
    const mark = toastMarkNow()
    await connectByDrag()
    expect(powerState()).toBe('꺼짐')
    expect(toastsSince(mark)).toContain('꺼진 채로')
  })

  it('renames a patch and edits its description, and keeps its id', async () => {
    const savedCalls: Array<{ id: string; toml: string }> = []
    await mountRack(blankRackSnapshot(), { savedCalls })
    const nameInput = () => q('patchbay-rename-name') as HTMLInputElement
    const descriptionInput = () => q('patchbay-rename-description') as HTMLInputElement
    const submitRename = async () => {
      await act(async () => {
        fireEvent.submit(q('patchbay-rename-form')!)
      })
    }

    expect(q('patchbay-rename-form')).toBeNull()
    await act(async () => {
      fireEvent.click(q('patchbay-rename-btn')!)
    })
    expect(nameInput().value).toBe('blank-rack')
    expect(descriptionInput().value).toBe('')
    expect(q('patchbay-rename-form')?.textContent).toContain('ID blank-rack')
    // A patch saved without a description takes no line for it.
    expect(q('patchbay-description')).toBeNull()

    // A name is needed: the strip stays open and nothing changes.
    await act(async () => {
      fireEvent.input(nameInput(), { target: { value: '   ' } })
    })
    await submitRename()
    expect(q('patchbay-rename-form')).not.toBeNull()
    expect(q('patchbay-error')?.textContent).toContain('패치 이름')
    expect(saveButton().disabled).toBe(true)

    await act(async () => {
      fireEvent.input(nameInput(), { target: { value: '  릴리스 점검  ' } })
      fireEvent.input(descriptionInput(), { target: { value: ' 배포 전에 도는 흐름 ' } })
    })
    await submitRename()
    expect(q('patchbay-rename-form')).toBeNull()
    expect(q('patchbay-error')).toBeNull()
    expect(patchSelect().value).toBe('blank-rack')
    expect(patchSelect().selectedOptions[0]?.textContent).toContain('릴리스 점검')
    expect(q('patchbay-description')?.textContent).toBe('배포 전에 도는 흐름')

    await act(async () => {
      fireEvent.click(saveButton())
    })
    await waitFor(() => {
      expect(savedCalls).toHaveLength(1)
    })
    expect(savedCalls[0]!.id).toBe('blank-rack')
    expect(savedCalls[0]!.toml).toContain('name = "릴리스 점검"')
    expect(savedCalls[0]!.toml).toContain('description = "배포 전에 도는 흐름"')
  })

  it('closes the rename strip on Escape or 취소 without changing the patch', async () => {
    await mountRack(blankRackSnapshot())
    await act(async () => {
      fireEvent.click(q('patchbay-rename-btn')!)
    })
    await act(async () => {
      fireEvent.input(q('patchbay-rename-name')!, { target: { value: 'other name' } })
    })
    await act(async () => {
      fireEvent.keyDown(window, { key: 'Escape' })
    })
    expect(q('patchbay-rename-form')).toBeNull()
    expect(saveButton().disabled).toBe(true)

    await act(async () => {
      fireEvent.click(q('patchbay-rename-btn')!)
    })
    // The strip opens with the patch's name again, not with what was typed before.
    expect((q('patchbay-rename-name') as HTMLInputElement).value).toBe('blank-rack')
    await act(async () => {
      fireEvent.click([...q('patchbay-rename-form')!.querySelectorAll('button')].find((b) => b.textContent?.trim() === '취소')!)
    })
    expect(q('patchbay-rename-form')).toBeNull()
    expect(patchSelect().selectedOptions[0]?.textContent).toContain('blank-rack')
  })
})
