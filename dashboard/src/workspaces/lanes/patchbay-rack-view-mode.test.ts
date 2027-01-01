import { parse as parseToml } from 'smol-toml'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { act, fireEvent, render, waitFor, within } from '@testing-library/react'
import { h } from '../../lib/html'
import { err, ok } from '../../lib/result'
import { readRehearsal, type Rehearse } from '../../api/patchbay-plan-wire'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { patchbayPath } from '../../routes/paths'
import { makeSignedInSession } from '../../test-support/auth-session'
import { shellToasts } from '../../shell/shell-state'
import type {
  PatchbayCable,
  PatchbayGroup,
  PatchbayPatch,
  PatchbaySnapshot,
  PatchbayTemplate,
} from '../../patchbay/patchbay-model'
import { PATCHBAY_WALKTHROUGH_TRACKS } from './patchbay-walkthrough'
import { hiddenModulesByPatch } from './patchbay-hidden-modules'
import { PatchbayRack } from './patchbay-rack'
import { PATCHBAY_PRESETS, shippedPresetTemplates } from './patchbay-server-presets.test-fixture'
import type { PatchbayTransport } from '../../patchbay/patchbay-relay'
import { SUMMARY_LINES_SHOWN } from './patchbay-module-summary'
import {
  blankRackSnapshot,
  container,
  leavePage,
  makeMockTransport,
  mountListening,
  mountRack,
  patchbayChanged,
  setUpRack,
  startEditing,
  storedWithCable,
} from './patchbay-rack.test-fixture'
import { makeFixtureSnapshot } from './patchbay-snapshot.test-fixture'

describe('보기 and 편집', () => {
  setUpRack()

  // 「WKBL 넘겨주기」: one domain port wired to three Keepers, on a rack whose Add-on, groups,
  // tools and other Keeper this patch does not use. A second patch has no cable yet.
  const handoffSnapshot = (): PatchbaySnapshot => {
    const base = makeFixtureSnapshot()
    const toKeeper = (id: string, keeper: string): PatchbayCable => ({
      id,
      fromJack: 'domain:verifier.out.verdict_approved',
      toJack: `keeper:${keeper}.in.inbox`,
      wake: 'NOW',
      whenFilter: 'any',
      excludeActor: false,
      gate: null,
    })
    return {
      ...base,
      configuredKeeperNames: ['wkbl-data', 'wkbl-front', 'wkbl-web-leader', 'music-keeper'],
      patches: [
        {
          id: 'wkbl-handoff',
          revision: 'handoff-base',
          name: 'WKBL 넘겨주기',
          description: '',
          enabled: true,
          operatorAuthority: false,
          toml: '',
          walks: [],
          utilities: [],
          cables: [toKeeper('c1', 'wkbl-data'), toKeeper('c2', 'wkbl-front'), toKeeper('c3', 'wkbl-web-leader')],
        },
        blankRackSnapshot().patches[0]!,
      ],
    }
  }
  const onRack = (testId: string) => container.querySelector<HTMLElement>(`[data-testid="${testId}"]`)
  const press = async (testId: string) => {
    await act(async () => {
      fireEvent.click(onRack(testId)!)
    })
  }
  const choosePatch = async (patchId: string) => {
    await act(async () => {
      fireEvent.change(onRack('patchbay-patch-select')!, { target: { value: patchId } })
    })
  }
  const mode = () => onRack('pb-mode-toggle')?.dataset.mode
  // What a reader hid lives in this browser across tests; each test starts with every module shown.
  afterEach(async () => {
    await act(async () => resetAuthStateForTests())
    if (hiddenModulesByPatch.peek().size === 0) return
    await act(async () => { hiddenModulesByPatch.value = new Map() })
  })

  it('keeps the chosen jack and the unsaved wire while inspecting only enabled inputs from other patches', async () => {
    const base = handoffSnapshot()
    const original = base.patches[0]!
    const jack = 'group:reviewers.in.dispatch_one'
    const first = { ...original.cables[0]!, toJack: jack }
    const current = { ...original, cables: [first] }
    const input = { ...first, fromJack: 'domain:tasks.out.task_submitted', id: 'same-jack', members: ['wkbl-front'] }
    const other = { ...original, id: 'other', cables: [input,
      { ...input, toJack: 'group:reviewers.in.broadcast', id: 'all-members' }] }
    const initial = { ...base, patches: [current, other, { ...other, enabled: false, id: 'off' }] }
    const next = { current: { ...base, patches: [current],
      refusedPatches: [{ idOrFile: 'other', reason: 'invalid_toml', detail: null }] } }
    const { send, transport } = await mountListening(initial, next)
    await startEditing(container)
    await press('pb-flow-chip-1')
    await press('pb-wake-CARRY')
    const inputs = within(container).getByTestId('pb-other-inputs')
    await act(async () => { fireEvent.click(inputs.querySelector('summary')!) })
    const link = within(inputs).getByRole('link')
    expect(link.getAttribute('href')).toBe('#' + patchbayPath(other.id))
    expect(link.getAttribute('target')).toBe('_blank')
    expect(inputs.querySelector('code')?.textContent).toContain(input.id)
    expect(within(inputs).getByRole('listitem').textContent).toContain('wkbl-front')
    await send(patchbayChanged())
    await waitFor(() => expect(link.isConnected).toBe(false))
    const currentRead = within(container).getByTestId('pb-other-inputs')
    expect(currentRead.querySelector('[role="note"]')).not.toBeNull()
    expect(currentRead.querySelector('a')).toBeNull()
    vi.mocked(transport.loadSnapshot).mockResolvedValueOnce(err({
      kind: 'server', status: 503, code: null, message: 'read failed', retryable: true,
    }))
    await send(patchbayChanged())
    await waitFor(() => expect(onRack('patchbay-error')).not.toBeNull())
    expect(onRack('pb-other-inputs')).toBeNull()
    expect(onRack('pb-wake-CARRY')?.getAttribute('aria-pressed')).toBe('true')
    expect(transport.savePatch).not.toHaveBeenCalled()
  })

  it('rehearses the open review against its stored revision, hiding both sides on input or base change', async () => {
    authSession.value = makeSignedInSession()
    const base = handoffSnapshot()
    const patch = base.patches[0]!
    const from = patch.cables[0]!.fromJack
    const scoped = { ...patch, cables: patch.cables.map(c => c.id === 'c2' ? { ...c, whenFilter: 'goal:pilot' } : c) }
    const original = { ...base, patches: [scoped], outJacks: [{ jack: from, produced: true, exampleInput: 'verdict' as const }] }
    const next = { current: { ...original, patches: [{ ...patch, revision: 'changed' }] } }
    const rehearse = vi.fn<Rehearse>(async (_, ask) => {
      const sample = { from, actor: null, goal_id: null, effects: [{ kind: 'wake', cables: ['c1'] }],
        skipped: [{ cable: 'c2', reason: 'goal_mismatch' }] }
      return ok(readRehearsal({ kind: 'compared', sample, before: sample }, ask))
    })
    const { send, transport } = await mountListening(original, next, undefined, { rehearse })
    await startEditing(container)
    await press('pb-flow-chip-1')
    await press('pb-wake-CARRY')
    const bar = within(onRack('pb-draft-bar')!)
    await act(async () => { fireEvent.click(bar.getByRole('button', { name: '변경 검토' })) })
    await press('pb-version-compare')
    await bar.findByTestId('recipe-trial-run')
    expect(rehearse).not.toHaveBeenCalled()
    await press('recipe-trial-run')
    const [, ask] = rehearse.mock.calls[0]!
    expect(ask).toMatchObject({ patchId: patch.id, expectedRevision: patch.revision,
      sample: { from, actor: null, goalId: null } })
    expect(ask.beforeCableIds).toEqual(new Set(patch.cables.map(c => c.id)))
    expect(parseToml(ask.draftToml).cables).toMatchObject([
      { id: 'c1', wake: 'carry' }, { id: 'c2', wake: 'now' }, { id: 'c3', wake: 'now' },
    ])
    const results = await bar.findByTestId('pb-version-results')
    const missed = results.querySelectorAll('[data-skip="goal_mismatch"] [data-cable="c2"]')
    expect(missed).toHaveLength(2)
    expect(missed[0]?.textContent).toContain('wkbl-front')
    expect(missed[0]?.textContent).toContain('pilot')
    const [before, after] = results.querySelectorAll('[data-cable="c1"]')
    expect(before?.textContent).toContain('wkbl-data')
    expect(after?.textContent).toContain('wkbl-data')
    expect(before?.textContent).not.toEqual(after?.textContent)
    await act(async () => { fireEvent.change(bar.getByTestId('recipe-trial-producer'), { target: { value: 'wkbl-front' } }) })
    expect(results.isConnected).toBe(false)
    rehearse.mockResolvedValueOnce(err({
      kind: 'validation', status: 400, code: null, message: 'Provide one example event for the draft.', retryable: false,
    }))
    await press('recipe-trial-run')
    expect(bar.queryByTestId('pb-version-results')).toBeNull()
    expect(bar.getByRole('alert').querySelector('details')).not.toBeNull()
    let answer!: (value: Awaited<ReturnType<Rehearse>>) => void
    rehearse.mockImplementationOnce(() => new Promise(resolve => { answer = resolve }))
    await press('recipe-trial-run')
    await press('recipe-trial-run')
    expect(rehearse).toHaveBeenCalledTimes(3)
    const [, latest, signal] = rehearse.mock.calls[2]!
    expect(latest.sample.producer).toBe('wkbl-front')
    await act(async () => { fireEvent.keyDown(document.body, { key: 'Escape' }) })
    expect(onRack('pb-wake-CARRY')?.getAttribute('aria-pressed')).toBe('true')
    await send(patchbayChanged())
    await waitFor(() => expect(signal.aborted).toBe(true))
    await act(async () => answer(ok({ kind: 'blocked', reason: 'old response' })))
    expect(bar.queryByTestId('pb-version-compare')).toBeNull()
    expect(bar.queryByText(/old response/)).toBeNull()
    expect(transport.savePatch).not.toHaveBeenCalled()
  })

  it('opens a linked patch in 보기 when the address arrives before its cables', async () => {
    const snapshot = handoffSnapshot()
    const transport = { ...makeMockTransport([]), loadSnapshot: vi.fn(async () => ok(snapshot)) }
    await mountRack(undefined, { requestedPatchId: snapshot.patches[0]!.id, transport })
    await waitFor(() => expect(onRack('pb-modules-menu-btn')).not.toBeNull())
    expect(mode()).toBe('view')
    expect(onRack('pb-add-menu-btn')).toBeNull()
    await press('pb-modules-menu-btn')
    await press('pb-module-toggle-keeper:wkbl-front')
    expect(onRack('pb-direct-keeper-wkbl-front')).toBeNull()
    await press('pb-module-toggle-keeper:wkbl-front')
    expect(onRack('pb-direct-keeper-wkbl-front')).not.toBeNull()
    await press('pb-modules-menu-btn')
    await startEditing(container)
    expect(onRack('pb-add-menu-btn')).not.toBeNull()
    expect(transport.savePatch).not.toHaveBeenCalled()
  })

  // 「새 패치」 lived only in the 추가 menu, which 보기 does not draw, so a reader on a saved
  // patch with cables had no way to start another patch.
  it('starts a new patch from 보기', async () => {
    await mountRack(handoffSnapshot())
    expect(mode()).toBe('view')

    await press('patchbay-new-patch-btn')
    expect(mode()).toBe('view')
    const input = onRack('patchbay-new-patch-input') as HTMLInputElement
    const slug = input.value
    expect(slug).not.toBe('')
    await act(async () => {
      fireEvent.submit(input.closest('form')!)
    })

    expect((onRack('patchbay-patch-select') as HTMLSelectElement).value).toBe(slug)
    expect(mode()).toBe('edit')
  })

  it('opens a saved patch with cables in 보기 and draws only the modules its cables name', async () => {
    await mountRack(handoffSnapshot())
    expect(mode()).toBe('view')
    expect(onRack('pb-mode-toggle')?.textContent?.trim()).toBe('편집 시작')

    expect(onRack('pb-jack-domain:verifier.out.verdict_approved')).not.toBeNull()
    expect(onRack('pb-jack-domain:tasks.out.task_submitted')).toBeNull()
    for (const keeper of ['wkbl-data', 'wkbl-front', 'wkbl-web-leader']) {
      expect(onRack(`pb-jack-keeper:${keeper}.in.inbox`)).not.toBeNull()
    }
    expect(onRack('pb-jack-keeper:music-keeper.in.inbox')).toBeNull()
    expect(onRack('pb-jack-keeper:b-1.in.inbox')).toBeNull()
    expect(onRack('pb-mod-addon-run1-wkbl')).toBeNull()
    expect(onRack('pb-mod-group-builders')).toBeNull()
    expect(onRack('pb-mod-tools')).toBeNull()
    expect(onRack('pb-zone-logic')).toBeNull()

    // Adding, saving and deleting are 편집 steps; a patch with nothing unsaved has nothing to save.
    expect(onRack('pb-add-menu-btn')).toBeNull()
    expect(onRack('patchbay-delete-btn')).toBeNull()
    expect(onRack('patchbay-save-btn')).toBeNull()

    await press('pb-view-horizontal')
    expect(onRack('pb-connected')).not.toBeNull()
    expect(onRack('pb-connect-search')).toBeNull()
    // A jack does not pick up a cable here, and says how to change that.
    const toastMark = Math.max(0, ...shellToasts.peek().map((t) => t.id))
    await press('pb-jack-domain:verifier.out.verdict_approved')
    expect(onRack('patchbay-armed-strip')).toBeNull()
    expect(shellToasts.peek().filter((t) => t.id > toastMark).map((t) => t.message))
      .toEqual(['보기 중입니다. 연결을 바꾸려면 「편집 시작」을 누르세요.'])

    // A cable's settings are shown, not changed.
    await press('pb-flow-chip-1')
    expect(onRack('patchbay-cable-strip')).not.toBeNull()
    expect(onRack('pb-cable-unplug')).toBeNull()
    expect((onRack('pb-wake-NOW') as HTMLButtonElement).disabled).toBe(true)
  })

  it('edits the selected wire in place, previews locally and retries a refused whole-patch save', async () => {
    const snapshot = handoffSnapshot()
    const patch = snapshot.patches[0]!
    const saved: Array<{ id: string; toml: string }> = []
    const transport = makeMockTransport(saved)
    vi.mocked(transport.savePatch).mockResolvedValueOnce(err({
      kind: 'server', status: 503, code: null, message: 'storage unavailable', retryable: true,
    }))
    await mountRack(snapshot, { transport })
    await press('pb-flow-chip-1')
    const panel = within(container).getByRole('complementary', { name: '선택한 연결' })
    const settings = within(panel)
    const edit = settings.getByRole('button', { name: '이 연결 편집' })
    expect(settings.queryByTestId('pb-cable-save-patch')).toBeNull()
    await act(async () => { edit.focus(); fireEvent.click(edit) })
    expect(document.activeElement).toBe(panel)
    expect(mode()).toBe('edit')
    const save = settings.getByRole('button', { name: '패치 저장' })
    expect(save).toHaveProperty('disabled', true)
    expect(onRack('pb-draft-bar')).toBeNull()
    await press('pb-wake-CARRY')
    await press('pb-cable-pulse')
    expect(settings.getByRole('status').dataset.result).toBe('open')
    panel.scrollTop = 200
    await press('pb-flow-chip-2')
    expect(panel.scrollTop).toBe(0)
    expect(settings.queryByRole('status')).toBeNull()
    expect(onRack('pb-draft-receivers')?.textContent).toContain('wkbl-data')
    expect(onRack('pb-draft-receivers')?.textContent).not.toContain('wkbl-front')
    await press('pb-wake-AT_TICK')
    const bar = within(onRack('pb-draft-bar')!)
    const review = bar.getByRole('button', { name: '변경 검토' })
    await act(async () => { fireEvent.click(review) })
    const sheet = within(container).getByRole('dialog', { name: '패치 버전 비교' })
    const updates = within(sheet).getAllByRole('listitem')
    expect(updates.map(row => row.dataset.change)).toEqual(['modify', 'modify'])
    expect(updates[0]?.textContent).toContain('wkbl-data')
    expect(updates[1]?.textContent).toContain('wkbl-front')
    await act(async () => { fireEvent.click(within(sheet).getByRole('button', { name: '현재 내용 유지' })) })
    expect(transport.savePatch).not.toHaveBeenCalled()
    expect(save).toHaveProperty('disabled', false)
    await act(async () => { fireEvent.click(save) })
    await waitFor(() => expect(bar.getByTestId('patchbay-error').textContent).toContain('storage unavailable'))
    expect(settings.getByTestId('pb-wake-AT_TICK').getAttribute('aria-pressed')).toBe('true')
    expect(save).toHaveProperty('disabled', false)
    await act(async () => { fireEvent.click(bar.getByTestId('patchbay-save-btn')) })
    await waitFor(() => expect(saved).toHaveLength(1))
    expect(onRack('pb-draft-bar')).toBeNull()
    expect(transport.savePatch).toHaveBeenLastCalledWith(patch.id, saved[0]!.toml, false, patch.revision)
    expect(parseToml(saved[0]!.toml).cables).toMatchObject([
      { id: 'c1', wake: 'carry' }, { id: 'c2', wake: 'at_tick' }, { id: 'c3', wake: 'now' },
    ])
    expect(onRack('patchbay-save-btn')).toHaveProperty('disabled', true)
  })

  it('restores a disconnected cable in order with its settings, preserving subsequent edits on other cables', async () => {
    const saved: Array<{ id: string; toml: string }> = []
    await mountRack(handoffSnapshot(), { savedCalls: saved })
    await startEditing(container)
    await press('pb-flow-chip-2')
    const opener = within(container).getByRole('button', { name: '선택한 연결 보기' })
    expect(onRack('pb-flow-chip-2')?.nextElementSibling).toBe(opener)
    await press('pb-wake-AT_TICK')
    await press('pb-cable-unplug')
    expect(document.activeElement).toBe(onRack('pb-undo-unplug'))
    expect(onRack('pb-draft-receivers')?.textContent).toContain('wkbl-front')
    expect(onRack('patchbay-cable-c2')).toBeNull()
    await press('pb-flow-chip-1')
    await press('pb-wake-CARRY')
    await press('pb-undo-unplug')
    expect(onRack('pb-undo-unplug')).toBeNull()
    expect(onRack('pb-wake-AT_TICK')?.getAttribute('aria-pressed')).toBe('true')
    expect(saved).toHaveLength(0)
    await press('patchbay-save-btn')
    await waitFor(() => expect(saved).toHaveLength(1))
    expect(parseToml(saved[0]!.toml).cables).toMatchObject([
      { id: 'c1', wake: 'carry' }, { id: 'c2', wake: 'at_tick' }, { id: 'c3', wake: 'now' },
    ])
    expect(leavePage()).toBe(false)
  })

  it('withdraws disconnect undo when a different revision arrives and keeps the draft local', async () => {
    const first = handoffSnapshot()
    const patch = first.patches[0]!
    const newer = { ...first, patches: [{ ...patch, revision: 'other-tab', cables: patch.cables.slice(1) }] }
    const { send, transport } = await mountListening(first, { current: newer })
    await startEditing(container)
    await press('pb-flow-chip-2')
    await press('pb-cable-unplug')
    expect(onRack('pb-undo-unplug')).not.toBeNull()
    await send(patchbayChanged())
    await waitFor(() => expect(onRack('pb-undo-unplug')).toBeNull())
    expect(leavePage()).toBe(true)
    expect(transport.savePatch).not.toHaveBeenCalled()
  })

  it('drops the save bar and the leave prompt when all edits have been undone', async () => {
    const transport = makeMockTransport([])
    await mountRack(handoffSnapshot(), { transport })
    await startEditing(container)
    await press('pb-flow-chip-1')
    await press('pb-wake-CARRY')
    await press('patchbay-toggle-enabled')
    await press('pb-wake-NOW')
    expect(onRack('pb-draft-bar')).not.toBeNull()
    expect(leavePage()).toBe(true)
    await press('patchbay-toggle-enabled')
    expect(onRack('pb-draft-bar')).toBeNull()
    expect(onRack('patchbay-save-btn')).toHaveProperty('disabled', true)
    expect(leavePage()).toBe(false)
    await choosePatch('blank-rack')
    expect(onRack('patchbay-unsaved-ask')).toBeNull()
    expect(onRack('patchbay-patch-select')).toHaveProperty('value', 'blank-rack')
    expect(transport.savePatch).not.toHaveBeenCalled()
  })

  it('restores both edits from review without writing, leaving a warning or losing keyboard focus', async () => {
    const transport = makeMockTransport([])
    await mountRack(handoffSnapshot(), { transport })
    await startEditing(container)
    await press('pb-flow-chip-1')
    await press('pb-wake-CARRY')
    await press('patchbay-toggle-enabled')
    const rack = within(container)
    const bar = within(onRack('pb-draft-bar')!)
    await act(async () => { fireEvent.click(bar.getByRole('button', { name: '변경 검토' })) })
    await act(async () => { fireEvent.click(bar.getByRole('button', { name: '저장본으로 되돌리기' })) })
    expect(document.activeElement).toBe(rack.getByRole('heading', { name: '배선 랙' }))
    expect(onRack('pb-draft-bar')).toBeNull()
    expect(onRack('patchbay-error')).toBeNull()
    expect(leavePage()).toBe(false)
    expect(onRack('patchbay-toggle-enabled')?.getAttribute('aria-checked')).toBe('true')
    await press('pb-flow-chip-1')
    expect(onRack('pb-wake-NOW')?.getAttribute('aria-pressed')).toBe('true')
    expect(transport.savePatch).not.toHaveBeenCalled()
  })

  it('keeps a reversal made during a save and sends it against the accepted revision', async () => {
    const snapshot = handoffSnapshot()
    const patch = snapshot.patches[0]!
    const transport = makeMockTransport([])
    let release!: () => void
    const held = new Promise<void>(resolve => { release = resolve })
    vi.mocked(transport.savePatch).mockImplementationOnce(async (_id, toml) => {
      await held
      return ok({ kind: 'saved', patch: {
        ...patch, toml, revision: 'accepted',
        cables: patch.cables.map(c => c.id === 'c1' ? { ...c, wake: 'CARRY' as const } : c),
      } })
    })
    await mountRack(snapshot, { transport })
    await startEditing(container)
    await press('pb-flow-chip-1')
    await press('pb-wake-CARRY')
    await press('patchbay-save-btn')
    expect(onRack('pb-cable-save-patch')).toHaveProperty('disabled', true)
    await press('pb-wake-NOW')
    expect(onRack('patchbay-save-btn')).toHaveProperty('disabled', true)
    expect(transport.savePatch).toHaveBeenCalledTimes(1)
    await act(async () => { release() })
    expect(within(onRack('pb-draft-bar')!).getByTestId('patchbay-save-btn')).toHaveProperty('disabled', false)
    await press('patchbay-save-btn')
    const writes = vi.mocked(transport.savePatch).mock.calls
    expect(writes.map(call => call[3])).toEqual([patch.revision, 'accepted'])
    expect(parseToml(writes[1]![1]).cables).toMatchObject([
      { id: 'c1', wake: 'now' }, { id: 'c2', wake: 'now' }, { id: 'c3', wake: 'now' },
    ])
  })

  it('withdraws the comparison after a concurrent save and retains the conditional write base', async () => {
    const first = handoffSnapshot()
    const patch = first.patches[0]!
    const newer = { ...first, patches: [{ ...patch, revision: 'other-tab', cables: patch.cables.slice(1) }] }
    const { send, transport } = await mountListening(first, { current: newer })
    await startEditing(container)
    await press('pb-flow-chip-1')
    await press('pb-wake-CARRY')
    const bar = within(onRack('pb-draft-bar')!)
    await act(async () => { fireEvent.click(bar.getByRole('button', { name: '변경 검토' })) })
    expect(bar.getByRole('button', { name: '저장본으로 되돌리기' })).toHaveProperty('disabled', false)
    await send(patchbayChanged())
    await waitFor(() => expect(bar.queryByRole('button', { name: /복원|되돌리기/ })).toBeNull())
    await act(async () => { fireEvent.click(bar.getByRole('button', { name: '닫기' })) })
    expect(bar.queryByRole('button', { name: '변경 검토' })).toBeNull()
    vi.mocked(transport.savePatch).mockResolvedValueOnce(ok({ kind: 'validation_failure', reason: 'revision changed' }))
    await press('patchbay-save-btn')
    expect(transport.savePatch).toHaveBeenCalledExactlyOnceWith(patch.id, expect.any(String), false, patch.revision)
    // A validation reason can mention a revision without being a conflict receipt.
    expect(onRack('pb-revision-conflict')).toBeNull()
    expect(onRack('patchbay-save-btn')).toHaveProperty('disabled', false)
    expect(leavePage()).toBe(true)
    expect(onRack('pb-wake-CARRY')?.getAttribute('aria-pressed')).toBe('true')
  })

  it('explains a rejected version on the inspector save button and prevents a second write', async () => {
    const initial = handoffSnapshot()
    const patch = initial.patches[0]!
    const transport = makeMockTransport([])
    vi.mocked(transport.savePatch).mockResolvedValueOnce(ok({ kind: 'revision_conflict', id: patch.id }))
    vi.mocked(transport.loadSnapshot).mockResolvedValueOnce(ok({
      ...initial, patches: [{ ...patch, revision: 'other-editor' }],
    }))
    await mountRack(initial, { transport })
    await startEditing(container)
    await press('pb-flow-chip-1')
    await press('pb-wake-CARRY')
    const settings = within(onRack('patchbay-cable-strip')!)
    const save = settings.getByRole('button', { name: '패치 저장', description: /패치 전체/ })
    expect(save).toHaveProperty('disabled', false)
    await act(async () => { fireEvent.click(save) })
    const blocked = await settings.findByRole('button', { name: '패치 저장', description: /버전이 달라.*패치 전체/ })
    expect(blocked).toHaveProperty('disabled', true)
    await act(async () => { fireEvent.click(blocked) })
    expect(transport.savePatch).toHaveBeenCalledExactlyOnceWith(patch.id, expect.any(String), false, patch.revision)
    expect(leavePage()).toBe(true)
  })

  it('keeps a saved goal outside the current list selected when editing just the timing', async () => {
    const snapshot = handoffSnapshot()
    const patch = snapshot.patches[0]!
    const cable = { ...patch.cables[0]!, whenFilter: 'goal:archived-goal' }
    const savedCalls: Array<{ id: string; toml: string }> = []
    await mountRack({ ...snapshot, patches: [{ ...patch, cables: [cable] }] }, { savedCalls })
    await press('pb-flow-chip-1')
    const panel = within(onRack('patchbay-cable-strip')!)
    expect(panel.getByRole('combobox', { name: '필터 조건' })).toHaveProperty('value', 'goal:archived-goal')
    await act(async () => { fireEvent.click(panel.getByRole('button', { name: '이 연결 편집' })) })
    await press('pb-wake-CARRY')
    expect(within(panel.getByLabelText('선택한 목표')).getByTitle('archived-goal')).toBeTruthy()
    await press('pb-cable-save-patch')
    await waitFor(() => expect(savedCalls).toHaveLength(1))
    expect(parseToml(savedCalls[0]!.toml).cables).toMatchObject([{ when: 'goal:archived-goal', wake: 'carry' }])
  })

  it('reveals a preview on request without scrolling when revisiting the same settings', async () => {
    await mountRack(handoffSnapshot())
    await startEditing(container)
    await press('pb-flow-chip-1')
    const settings = within(onRack('patchbay-cable-strip')!)
    const check = settings.getByTestId('pb-cable-pulse').closest<HTMLElement>('.pb-cable-check')!
    const reveal = vi.fn()
    check.scrollIntoView = reveal
    await press('pb-cable-pulse')
    expect(reveal).toHaveBeenCalledTimes(1)
    await press('pb-wake-CARRY')
    expect(settings.queryByRole('status')).toBeNull()
    await press('pb-wake-NOW')
    expect(settings.getByRole('status').dataset.result).toBe('open')
    expect(reveal).toHaveBeenCalledTimes(1)
    await press('pb-cable-pulse')
    expect(reveal).toHaveBeenCalledTimes(2)
  })

  it('leaves preview available without offering edits to a read-only visitor', async () => {
    const transport = makeMockTransport([])
    await mountRack(handoffSnapshot(), { canWrite: false, isAdmin: false, transport })
    await press('pb-flow-chip-1')
    const settings = within(onRack('patchbay-cable-strip')!)
    expect(settings.queryByRole('button', { name: '이 연결 편집' })).toBeNull()
    expect(settings.queryByTestId('pb-cable-save-patch')).toBeNull()
    expect(settings.getByTestId('pb-wake-NOW')).toHaveProperty('disabled', true)
    await press('pb-cable-pulse')
    expect(settings.getByRole('status').dataset.result).toBe('open')
    expect(transport.savePatch).not.toHaveBeenCalled()
  })

  it('closes the card of a Keeper in no group when its module is hidden, so showing it again leaves the card shut', async () => {
    await mountRack(handoffSnapshot())
    const chip = () => onRack('pb-direct-keeper-wkbl-front')
    await press('pb-direct-keeper-wkbl-front')
    expect(chip()?.getAttribute('aria-expanded')).toBe('true')
    await press('pb-modules-menu-btn')
    await press('pb-module-toggle-keeper:wkbl-front')
    expect(chip()).toBeNull()
    expect(container.querySelectorAll('.pb-keeper-card').length).toBe(0)
    await press('pb-module-toggle-keeper:wkbl-front')
    expect(chip()).not.toBeNull()
    expect(container.querySelectorAll('.pb-keeper-card').length).toBe(0)
  })

  it('spends Esc on a pinned flow chip, not on the card of a hidden Keeper', async () => {
    await mountRack(handoffSnapshot())
    await press('pb-direct-keeper-wkbl-front')
    await press('pb-modules-menu-btn')
    await press('pb-module-toggle-keeper:wkbl-front')
    await press('pb-modules-menu-btn')
    await press('pb-flow-chip-1')
    expect(onRack('patchbay-cable-strip')).not.toBeNull()
    await act(async () => {
      fireEvent.keyDown(window, { key: 'Escape' })
    })
    expect(onRack('patchbay-cable-strip')).toBeNull()
  })

  it('keeps the card of a Keeper in no group open across the stages, which seat it on its own Keeper card', async () => {
    await mountRack(handoffSnapshot())
    await press('pb-direct-keeper-wkbl-front')
    expect(container.querySelectorAll('.pb-keeper-card').length).toBe(1)
    await press('pb-view-stage')
    await press('pb-view-shelf')
    // The stages seat it as a Keeper card and its key stays; the shelf draws the same card again.
    expect(onRack('pb-direct-keeper-wkbl-front')?.getAttribute('aria-expanded')).toBe('true')
  })

  it('hides a module from this patch’s 보기, remembers it per patch, and draws it again in 편집', async () => {
    // Another patch's choice is its own: it hides nothing here.
    hiddenModulesByPatch.value = new Map([['blank-rack', ['keeper:wkbl-front']]])
    await mountRack(handoffSnapshot())
    const titles = () => [...container.querySelectorAll('[data-testid^="pb-module-toggle-"] .pb-pop-title')]
      .map((el) => el.textContent)
    const drawnCables = () => container.querySelectorAll('[data-cable-id]').length
    const statusLine = () => onRack('pb-status-line')?.textContent

    // The patch list says how the other patch is doing; the 상태 row beside it speaks for the open one.
    const options = [...container.querySelectorAll<HTMLOptionElement>('[data-testid="patchbay-patch-select"] option')]
      .map((option) => option.textContent?.replace(/\s+/g, ' ').trim())
    expect(options).toEqual(['WKBL 넘겨주기', 'blank-rack · 켜짐 · 마지막 통과 아직 없음'])

    expect(onRack('pb-jack-keeper:wkbl-front.in.inbox')).not.toBeNull()
    expect(onRack('pb-modules-menu-btn')?.getAttribute('aria-pressed')).toBe('false')
    await press('pb-modules-menu-btn')
    expect(titles()).toEqual(['기본 이벤트 · 검증', 'Keeper · wkbl-data', 'Keeper · wkbl-front', 'Keeper · wkbl-web-leader'])

    const cablesBefore = drawnCables()
    const statusBefore = statusLine()
    await press('pb-module-toggle-keeper:wkbl-front')
    expect(onRack('pb-jack-keeper:wkbl-front.in.inbox')).toBeNull()
    expect(onRack('pb-jack-keeper:wkbl-data.in.inbox')).not.toBeNull()
    // Its cable goes with it; the 상태 row still counts every cable.
    expect(drawnCables()).toBe(cablesBefore - 1)
    expect(statusLine()).toBe(statusBefore)
    expect(onRack('pb-module-toggle-keeper:wkbl-front')?.getAttribute('aria-checked')).toBe('false')
    expect(onRack('pb-modules-menu-btn')?.getAttribute('aria-pressed')).toBe('true')
    expect(hiddenModulesByPatch.peek()).toEqual(new Map([
      ['blank-rack', ['keeper:wkbl-front']],
      ['wkbl-handoff', ['keeper:wkbl-front']],
    ]))

    await press('pb-view-horizontal')
    expect(onRack('pb-jack-keeper:wkbl-front.in.inbox')).toBeNull()
    expect(onRack('patchbay-cable-c2')).toBeNull()
    expect(onRack('patchbay-cable-c3')).not.toBeNull()

    // A viewing preference never hides an endpoint in the editor.
    await press('pb-mode-toggle')
    expect(mode()).toBe('edit')
    expect(onRack('pb-jack-keeper:wkbl-front.in.inbox')).not.toBeNull()
    expect(onRack('pb-modules-menu-btn')).toBeNull()

    // Coming back to 보기 finds the module still hidden.
    await choosePatch('blank-rack')
    await choosePatch('wkbl-handoff')
    expect(mode()).toBe('view')
    expect(onRack('pb-jack-keeper:wkbl-front.in.inbox')).toBeNull()

    // Picking the wire temporarily reveals the hidden Keeper. Closing its settings
    // returns to the rack title because neither the Keeper nor its wire stays visible.
    await press('pb-flow-chip-2')
    expect(onRack('patchbay-cable-c2')).not.toBeNull()
    const rack = within(container)
    const close = rack.getByRole('button', { name: '설정 닫기' })
    await act(async () => {
      close.focus()
      fireEvent.click(close)
    })
    expect(onRack('patchbay-cable-c2')).toBeNull()
    await waitFor(() => expect(document.activeElement).toBe(rack.getByRole('heading', { name: '배선 랙' })))

    await press('pb-modules-menu-btn')
    await press('pb-modules-show-all')
    expect(onRack('pb-jack-keeper:wkbl-front.in.inbox')).not.toBeNull()
    expect(drawnCables()).toBe(cablesBefore)
    expect(onRack('pb-modules-menu-btn')?.getAttribute('aria-pressed')).toBe('false')
    expect(hiddenModulesByPatch.peek()).toEqual(new Map([['blank-rack', ['keeper:wkbl-front']]]))
  })

  it('opens a saved patch whose id is also a name every object has', async () => {
    const snap = handoffSnapshot()
    await mountRack({ ...snap, patches: [{ ...snap.patches[0]!, id: 'constructor' }] })
    expect(onRack('patchbay-rack-root')).not.toBeNull()
    expect(mode()).toBe('view')
    expect(onRack('pb-modules-menu-btn')?.getAttribute('aria-pressed')).toBe('false')
  })

  it('says the other patches’ state from the server’s groups while a preset is previewed', async () => {
    const snap = handoffSnapshot()
    const groups = snap.groups.map((g) =>
      g.id === 'reviewers' ? { ...g, members: g.members.map((m) => ({ ...m, status: 'BUSY' as const })) } : g)
    const gated: PatchbayPatch = {
      ...snap.patches[1]!,
      id: 'gated',
      name: 'gated',
      cables: [{
        id: 'g1',
        fromJack: 'domain:verifier.out.verdict_approved',
        toJack: 'keeper:wkbl-data.in.inbox',
        wake: 'NOW',
        whenFilter: 'any',
        excludeActor: false,
        gate: 'group_has_idle:reviewers',
      }],
    }
    await mountRack({ ...snap, groups, patches: [...snap.patches, gated] })
    const gatedLine = () =>
      [...container.querySelectorAll<HTMLOptionElement>('[data-testid="patchbay-patch-select"] option')]
        .find((o) => o.value === 'gated')?.textContent?.replace(/\s+/g, ' ').trim()
    expect(gatedLine()).toBe('gated · 켜짐 · 마지막 통과 아직 없음 · 차단 1')
    // The preview draws its own groups on the rack; the saved patch still runs on the server's.
    await press('pb-preset-menu-btn')
    await press('pb-preset-preset-tool-tapout-rescue')
    expect(gatedLine()).toBe('gated · 켜짐 · 마지막 통과 아직 없음 · 차단 1')
  })

  it('lets a pinned flow chip go when Esc puts it down, though the pointer never left it', async () => {
    await mountRack(handoffSnapshot())
    // Pressing the chip swaps the chip row for the cable strip under the pointer, so no mouseleave comes.
    await act(async () => {
      fireEvent.mouseEnter(onRack('pb-flow-chip-1')!)
    })
    await press('pb-flow-chip-1')
    expect(onRack('patchbay-cable-strip')).not.toBeNull()
    await act(async () => {
      fireEvent.keyDown(window, { key: 'Escape' })
    })
    expect(onRack('patchbay-cable-strip')).toBeNull()
    expect(onRack('pb-flow-chip-1')?.dataset.active).toBe('false')
    expect(container.querySelector('.pb-cable--focused')).toBeNull()
  })

  it('keeps the wiring layout across the two edit scopes and starts fresh on another patch', async () => {
    const snapshot = handoffSnapshot()
    const original = snapshot.patches[0]!
    const other = { ...original, id: 'other', name: '다른 패치' }
    await mountRack({ ...snapshot, patches: [original, other] })
    await startEditing(container)
    const rack = within(container)
    const adjust = async () => {
      await act(async () => { fireEvent.click(rack.getByRole('button', { name: '간격' })) })
    }
    const gap = () => rack.getByRole<HTMLInputElement>('slider', { name: /모듈 사이/ })
    await adjust()
    const initial = gap().value
    await act(async () => {
      fireEvent.input(gap(), { target: { value: '42' } })
      fireEvent.click(rack.getByRole('button', { name: '곡선' }))
    })
    await press('pb-all-modules')
    expect(onRack('pb-connected')).toBeNull()
    await press('pb-connected-only')
    expect(gap().value).toBe('42')
    expect(rack.getByRole('button', { name: '곡선', pressed: true })).toBeTruthy()
    expect(onRack('patchbay-save-btn')).toHaveProperty('disabled', true)

    await choosePatch(other.id)
    await startEditing(container)
    await adjust()
    expect(gap().value).toBe(initial)
    expect(rack.getByRole('button', { name: '직각', pressed: true })).toBeTruthy()
  })

  it('edits the three branches in place, then wires a new receiver from search without changing the others', async () => {
    const snapshot = handoffSnapshot()
    const patch = snapshot.patches[0]!
    const saved: Array<{ id: string; toml: string }> = []
    await mountRack(snapshot, { savedCalls: saved })
    await startEditing(container)
    const rack = within(container)
    const from = patch.cables[0]!.fromJack
    const extra = 'keeper:music-keeper.in.inbox'
    expect(onRack('pb-connected-only')?.getAttribute('aria-pressed')).toBe('true')
    // The same source really is one socket shared by the three paths.
    expect(rack.getByTestId(`pb-jack-${from}`)).toBeTruthy()
    for (const cable of patch.cables) {
      expect(onRack(`patchbay-cable-${cable.id}`)).not.toBeNull()
      expect(onRack(`pb-jack-${cable.toJack}`)).not.toBeNull()
    }
    expect(onRack(`pb-jack-${extra}`)).toBeNull()
    await press('pb-all-modules')
    expect(onRack(`pb-jack-${extra}`)).not.toBeNull()
    await press('pb-connected-only')
    expect(onRack(`pb-jack-${extra}`)).toBeNull()
    expect(onRack('patchbay-save-btn')).toHaveProperty('disabled', true)

    await press('pb-connect-search')
    expect(document.activeElement).toBe(rack.getByRole('searchbox', { name: '내보낼 잭 검색' }))
    await press(`pb-wire-option-${from}`)
    const alreadyWired = onRack(`pb-wire-option-${patch.cables[0]!.toJack}`)
    expect(alreadyWired).toHaveProperty('disabled', true)
    expect(alreadyWired?.textContent).toContain(patch.cables[0]!.toJack)
    const query = rack.getByRole('searchbox', { name: '받는 잭 검색' })
    expect(document.activeElement).toBe(query)
    await act(async () => { fireEvent.input(query, { target: { value: 'MUSIC' } }) })
    expect(onRack(`pb-wire-option-${patch.cables[0]!.toJack}`)).toBeNull()
    await press(`pb-wire-option-${extra}`)
    expect(document.activeElement).toBe(onRack('pb-connect-search'))
    expect(onRack('patchbay-armed-strip')).toBeNull()
    expect(onRack(`pb-jack-${extra}`)?.dataset.wired).toBe('true')
    expect(onRack('patchbay-cable-strip')).not.toBeNull()
    expect(saved).toEqual([])
    await press('patchbay-save-btn')
    await waitFor(() => expect(saved[0]?.id).toBe(patch.id))
    expect(parseToml(saved[0]!.toml).cables).toEqual([
      ...patch.cables.map(c => expect.objectContaining({ id: c.id, from: c.fromJack, to: c.toJack })),
      expect.objectContaining({ from, to: extra }),
    ])
  })

  it.each([
    ['utility:release-gate.out.fire', 'keeper:music-keeper.in.inbox'],
    ['keeper:wkbl-data.out.connector_message', 'keeper:wkbl-data.in.connector_turn'],
    ['keeper:wkbl-data.out.tool_input', 'keeper:wkbl-data.in.tool_run'],
    ['schedule:morning.out.tick', 'keeper:music-keeper.in.inbox'],
    ['tool:masc_transition.out.succeeded', 'keeper:music-keeper.in.inbox'],
  ])('wires an unused endpoint from connected-only search: %s', async (from, to) => {
    const snapshot = handoffSnapshot()
    const patch = snapshot.patches[0]!
    await mountRack({
      ...snapshot,
      outJacks: [...snapshot.outJacks, { jack: 'keeper:wkbl-data.out.connector_message', produced: true }],
      patches: [{
        ...patch,
        mounted: ['schedule:morning'],
        utilities: [{ id: 'release-gate', kind: 'GATE', gate: 'true', branches: [] }],
        cables: [...patch.cables, { ...patch.cables[0]!, id: 'gate-input', toJack: 'utility:release-gate.in.trigger' }],
      }, ...snapshot.patches.slice(1)],
    })
    await startEditing(container)
    const rack = within(container)
    expect(onRack('pb-connected-only')?.getAttribute('aria-pressed')).toBe('true')
    expect(onRack(`pb-jack-${to}`)).toBeNull()
    await press('pb-connect-search')
    const sourceSearch = rack.getByRole('searchbox', { name: '내보낼 잭 검색' })
    await act(async () => { fireEvent.input(sourceSearch, { target: { value: from } }) })
    expect(onRack(`pb-wire-option-${from}`)).toHaveProperty('disabled', false)
    await press(`pb-wire-option-${from}`)
    const targetSearch = rack.getByRole('searchbox', { name: '받는 잭 검색' })
    await act(async () => { fireEvent.input(targetSearch, { target: { value: to } }) })
    expect(onRack(`pb-wire-option-${to}`)).toHaveProperty('disabled', false)
    await press(`pb-wire-option-${to}`)
    expect(onRack(`pb-jack-${to}`)?.dataset.wired).toBe('true')
  })

  it.each([false, true])('limits Keeper ports in the catalog to those on the shelf for a member (owned: %s)', async (owned) => {
    const snapshot = handoffSnapshot()
    const access = { editable: true, deletable: true, owner: owned ? { id: 'me', mine: true } : null }
    const channel = 'keeper:wkbl-data.out.connector_message'
    const tool = 'keeper:wkbl-data.out.tool_input'
    await mountRack({
      ...snapshot, patches: [{ ...snapshot.patches[0]!, access }],
      outJacks: [channel, tool].map(jack => ({ jack, produced: true })),
    }, { isAdmin: false })
    await startEditing(container)
    const rack = within(container)
    await press('pb-connect-search')
    expect(onRack(`pb-wire-option-${tool}`)).toBeNull()
    expect(onRack(`pb-wire-option-${channel}`) !== null).toBe(owned)
    await press('pb-wire-option-domain:tasks.out.task_submitted')
    expect(onRack('pb-wire-option-keeper:wkbl-data.in.tool_run')).toBeNull()
    expect(onRack('pb-wire-option-keeper:wkbl-data.in.connector_turn') !== null).toBe(owned)
    await act(async () => { fireEvent.click(rack.getByRole('button', { name: '전체 모듈 펼치기' })) })
    expect(document.activeElement).toBe(rack.getByRole('heading', { name: '배선 랙' }))
    expect(onRack('pb-all-modules')?.getAttribute('aria-pressed')).toBe('true')
    expect(onRack('patchbay-armed-strip')).not.toBeNull()
    await press('pb-jack-keeper:music-keeper.in.inbox')
    expect(onRack('pb-jack-keeper:music-keeper.in.inbox')?.dataset.wired).toBe('true')
  })

  it('stays on the full shelves when rewiring after removing the last cable', async () => {
    const snapshot = handoffSnapshot()
    const patch = snapshot.patches[0]!
    const cable = patch.cables[0]!
    await mountRack({ ...snapshot, patches: [{ ...patch, cables: [cable] }] })
    await startEditing(container)
    await press('pb-flow-chip-1')
    await press('pb-cable-unplug')
    expect(onRack('pb-connected')).toBeNull()
    await press('pb-expand-domain')
    await press(`pb-jack-${cable.fromJack}`)
    await press('pb-jack-keeper:music-keeper.in.inbox')
    expect(onRack('pb-jack-keeper:music-keeper.in.inbox')?.dataset.wired).toBe('true')
    expect(onRack('pb-all-modules')?.getAttribute('aria-pressed')).toBe('true')
  })

  it('can clear focus after a group removes the last listed Goal without editing its cable', async () => {
    const base = storedWithCable()
    const patch = base.patches[0]!
    const route = { ...patch.cables[0]!, whenFilter: 'group_goals:builders' }
    const wire = () => onRack(`patchbay-cable-${route.id}`)
    const first = {
      ...base, groups: base.groups.filter(g => g.id === 'builders'),
      patches: [{ ...patch, cables: [route] }], goalThroughput: { linkedGoalIds: [] },
    }
    const empty = { ...first, groups: first.groups.map(g => ({ ...g, goals: [] })) }
    const { send, transport } = await mountListening(first, { current: empty })
    await startEditing(container)
    await press('pb-filter-menu-btn')
    await press('pb-goal-chip-g-alpha')
    await waitFor(() => expect(wire()).not.toBeNull())

    await send(patchbayChanged())
    await waitFor(() => expect(wire()).toBeNull())
    expect(onRack('pb-goal-chip-g-alpha')).toBeNull()
    const reset = within(container).getByRole('button', { name: '모든 목표', exact: true })
    await act(async () => { fireEvent.click(reset) })
    expect(document.activeElement).toBe(onRack('pb-filter-menu-btn'))
    await waitFor(() => expect(wire()).not.toBeNull())
    expect(leavePage()).toBe(false)
    expect(transport.savePatch).not.toHaveBeenCalled()
  })

  it('searches goals by title and ID, keeps both ends of matching wires and recovers an empty selection', async () => {
    await act(async () => {
      render(h(PatchbayRack, {
        isAdmin: true, canWrite: true, initialSnapshot: makeFixtureSnapshot(), transport: makeMockTransport([]),
        goals: [
          { id: 'g-alpha', title: '기능 검토와 회귀 확인', phase: 'Executing' },
          { id: 'outside', title: '다른 팀 작업', phase: 'Executing' },
        ],
      }), { container })
    })
    await startEditing(container)
    const rack = within(container)
    await press('pb-filter-menu-btn')
    const query = rack.getByRole('searchbox', { name: '목표 이름 또는 ID 검색' })
    const search = (value: string) => act(async () => { fireEvent.input(query, { target: { value } }) })
    await search('회귀')
    expect(onRack('pb-goal-chip-outside')).toBeNull()
    await press('pb-goal-chip-g-alpha')
    expect(onRack('patchbay-cable-submit-to-gate')).not.toBeNull()
    expect(onRack('patchbay-cable-tool-to-refresh')).toBeNull()
    await search('OUTSIDE')
    await press('pb-goal-chip-outside')
    expect(onRack('patchbay-cable-submit-to-gate')).toBeNull()
    await act(async () => { fireEvent.keyDown(query, { key: 'Escape' }) })
    await act(async () => { fireEvent.click(rack.getByRole('button', { name: '분류 해제' })) })
    await press('pb-filter-menu-btn')
    await press('pb-cat-tools')
    expect(onRack('pb-jack-tool:masc_transition.out.succeeded')).not.toBeNull()
    expect(onRack('pb-jack-addon:run1/wkbl.in.refresh')).not.toBeNull()
    expect(onRack('patchbay-cable-tool-to-refresh')).not.toBeNull()
    expect(onRack('patchbay-cable-submit-to-gate')).toBeNull()
    expect(onRack('patchbay-save-btn')).toHaveProperty('disabled', true)
  })

  it('offers the whole rack in 편집 and marks the modules the patch does not use', async () => {
    await mountRack(handoffSnapshot())
    await startEditing(container, 'all')
    expect(onRack('pb-mode-toggle')?.textContent?.trim()).toBe('보기로 돌아가기')

    expect(onRack('pb-mod-domain')?.dataset.unused).toBe('false')
    expect(onRack('pb-mod-keepers')?.dataset.unused).toBe('false')
    expect(onRack('pb-mod-addon-run1-wkbl')?.dataset.unused).toBe('true')
    expect(onRack('pb-mod-group-builders')?.dataset.unused).toBe('true')
    expect(onRack('pb-mod-tools')?.dataset.unused).toBe('true')
    expect(onRack('pb-mod-util-release-gate')).toBeNull()
    expect(onRack('pb-jack-keeper:music-keeper.in.inbox')).not.toBeNull()
    expect(onRack('pb-add-menu-btn')).not.toBeNull()
    expect(onRack('patchbay-delete-btn')).not.toBeNull()
    expect((onRack('patchbay-save-btn') as HTMLButtonElement).disabled).toBe(true)

    await press('pb-jack-domain:verifier.out.verdict_approved')
    expect(onRack('patchbay-armed-strip')).not.toBeNull()
    // Going back to 보기 puts the cable down.
    await press('pb-mode-toggle')
    expect(mode()).toBe('view')
    expect(onRack('patchbay-armed-strip')).toBeNull()
  })

  it('opens each patch in its own mode: a patch with no cable, a new patch, a preset and a walkthrough in 편집', async () => {
    const snap = handoffSnapshot()
    const handoff = snap.patches[0]!
    const template: PatchbayTemplate = {
      templateId: 'handoff-template',
      patch: { ...handoff, id: 'handoff-template', name: 'WKBL 넘겨주기 틀' },
      groups: [],
      card: null,
    }
    await mountRack({ ...snap, templates: [template, ...shippedPresetTemplates] })
    // Every step starts in 보기, so each 편집 below comes from the patch shown, not from the last mode.
    expect(mode()).toBe('view')
    await choosePatch('blank-rack')
    expect(mode()).toBe('edit')
    // The choice made on one patch is not carried to the next.
    await choosePatch('wkbl-handoff')
    expect(mode()).toBe('view')

    await press('pb-preset-menu-btn')
    await press(`pb-preset-${PATCHBAY_PRESETS[0]!.id}`)
    expect(mode()).toBe('edit')
    expect(onRack('pb-draft-bar')).toBeNull()
    await press('pb-preset-exit')
    expect(mode()).toBe('view')

    await press('pb-walkthrough-menu-btn')
    await press(`pb-walkthrough-${PATCHBAY_WALKTHROUGH_TRACKS[0]!.id}`)
    expect(mode()).toBe('edit')
    expect(onRack('pb-draft-bar')).toBeNull()
    expect((onRack('pb-mode-toggle') as HTMLButtonElement).disabled).toBe(true)
    await press('pb-walkthrough-exit')
    expect(mode()).toBe('view')

    // A template opened from 보기 is a new patch with cables: it opens in 편집, unsaved.
    await press('pb-preset-menu-btn')
    await press('pb-template-handoff-template')
    expect(within(onRack('pb-draft-bar')!).getByTestId('patchbay-save-btn')).toHaveProperty('disabled', false)
    expect((onRack('patchbay-patch-select') as HTMLSelectElement).value).toBe('handoff-template')
    expect(onRack('patchbay-unsaved-tag')).not.toBeNull()
    expect(mode()).toBe('edit')
  })

  // The handoff with a tool cable into the builders group and an empty group it reaches.
  const handoffWithGroups = (): PatchbaySnapshot => {
    const snap = handoffSnapshot()
    const handoff = snap.patches[0]!
    const extra = (id: string, fromJack: string, toJack: string): PatchbayCable => ({
      id,
      fromJack,
      toJack,
      wake: 'NOW',
      whenFilter: 'any',
      excludeActor: false,
      gate: null,
    })
    const emptyCrew: PatchbayGroup = { ...snap.groups[0]!, id: 'empty-crew', name: 'empty-crew', members: [] }
    return {
      ...snap,
      groups: [...snap.groups, emptyCrew],
      patches: [
        {
          ...handoff,
          operatorAuthority: true,
          cables: [
            ...handoff.cables,
            extra('c4', 'tool:masc_transition.out.succeeded', 'group:builders.in.dispatch_one'),
            extra('c5', 'domain:verifier.out.verdict_rejected', 'group:empty-crew.in.dispatch_one'),
          ],
        },
        snap.patches[1]!,
      ],
    }
  }

  it('changes neither the patch nor the server\'s groups in 보기: no member moves, no group delete', async () => {
    const assigned: Array<{ keeperName: string; groupId: string | null }> = []
    await mountRack(handoffWithGroups(), { transport: makeMockTransport([], assigned) })
    expect(mode()).toBe('view')
    expect(onRack('pb-mod-group-builders')).not.toBeNull()
    expect(onRack('pb-mod-group-empty-crew')).not.toBeNull()

    // Members stay where they are, and an empty group stays.
    expect(onRack('pb-group-keepers-builders')).toBeNull()
    expect(onRack('pb-mod-group-empty-crew')?.querySelector('button[title="그룹 삭제"]')).toBeNull()

    await startEditing(container, 'all')
    expect(onRack('pb-group-keepers-builders')).not.toBeNull()
    expect(onRack('pb-mod-group-empty-crew')?.querySelector('button[title="그룹 삭제"]')).not.toBeNull()
    await press('pb-mode-toggle')
    expect(mode()).toBe('view')
    expect(assigned).toEqual([])
  })

  const wiredTool = 'pb-jack-tool:masc_transition.out.succeeded'
  const searchTools = async (text: string) => {
    if (onRack('pb-tool-filter') === null) await press('pb-expand-tools')
    await act(async () => {
      fireEvent.input(onRack('pb-tool-filter')!, { target: { value: text } })
    })
  }

  it('keeps the tool search to 편집: 보기 draws every wired tool, and 편집 gets the search back', async () => {
    await mountRack(handoffWithGroups())
    expect(onRack(wiredTool)).not.toBeNull()

    await startEditing(container, 'all')
    await searchTools('zzz')
    expect(onRack(wiredTool)).toBeNull()
    await press('pb-mode-toggle')
    expect(mode()).toBe('view')
    expect(onRack(wiredTool)).not.toBeNull()
    expect(onRack('pb-tool-filter')).toBeNull()

    await startEditing(container, 'all')
    expect((onRack('pb-tool-filter') as HTMLInputElement).value).toBe('zzz')
    expect(onRack(wiredTool)).toBeNull()
  })

  it('draws the wired tool when a delete leaves the rack in 보기 on the next patch', async () => {
    const snap = handoffWithGroups()
    const handoff = snap.patches[0]!
    const oldRoute: PatchbayPatch = { ...handoff, id: 'old-route', name: '옛 길', cables: handoff.cables.slice(0, 1) }
    await mountRack({ ...snap, patches: [oldRoute, handoff] })
    expect((onRack('patchbay-patch-select') as HTMLSelectElement).value).toBe('old-route')

    await startEditing(container, 'all')
    await searchTools('zzz')
    await press('patchbay-delete-btn')
    await press('patchbay-delete-btn')
    await waitFor(() => {
      expect((onRack('patchbay-patch-select') as HTMLSelectElement).value).toBe('wkbl-handoff')
    })
    expect(mode()).toBe('view')
    expect(onRack(wiredTool)).not.toBeNull()
  })

  it('draws the wired tool when closing a preset preview brings the rack back to 보기', async () => {
    await mountRack(handoffWithGroups())
    await startEditing(container, 'all')
    await searchTools('zzz')
    await press('pb-preset-menu-btn')
    await press(`pb-preset-${PATCHBAY_PRESETS[0]!.id}`)
    expect(mode()).toBe('edit')
    await press('pb-preset-exit')
    expect(mode()).toBe('view')
    expect(onRack(wiredTool)).not.toBeNull()
  })

  it('hides 「이 프리셋 적용」 in 보기: applying makes groups and seats Keepers', async () => {
    await mountRack(handoffSnapshot())
    await press('pb-preset-menu-btn')
    await press(`pb-preset-${PATCHBAY_PRESETS[0]!.id}`)
    expect(mode()).toBe('edit')
    expect(onRack('pb-preset-apply')).not.toBeNull()
    await press('pb-mode-toggle')
    expect(mode()).toBe('view')
    expect(onRack('pb-preset-apply')).toBeNull()
  })

  it('keeps a failed save on the notice line when the mode changes', async () => {
    const transport: PatchbayTransport = {
      ...makeMockTransport([]),
      savePatch: vi.fn(async () =>
        err({ kind: 'server' as const, status: 500, code: null, message: 'write failed', retryable: true })),
    }
    await mountRack(handoffSnapshot(), { transport })
    expect(mode()).toBe('view')
    await press('patchbay-toggle-enabled')
    await press('patchbay-save-btn')
    await waitFor(() => {
      expect(onRack('patchbay-error')?.textContent).toContain('write failed')
    })
    await press('pb-mode-toggle')
    expect(mode()).toBe('edit')
    expect(onRack('patchbay-error')?.textContent).toContain('write failed')
  })

  it('opens the 분류 menu from its button\'s right edge, since the 보기 group sits at the right end', async () => {
    await mountRack(handoffSnapshot())
    await press('pb-filter-menu-btn')
    const filter = onRack('pb-group-view')?.querySelector('[role="dialog"]')
    expect(filter?.getAttribute('data-align')).toBe('right')
    expect(filter).toBe(document.activeElement)
    expect(onRack('pb-filter-menu-btn')?.getAttribute('aria-controls')).toBe(filter?.id)
    await act(async () => { fireEvent.keyDown(filter!, { key: 'Escape' }) })
    expect(onRack('pb-filter-menu-btn')).toBe(document.activeElement)
    expect(onRack('pb-filter-menu-btn')?.getAttribute('aria-expanded')).toBe('false')
  })

  it('traverses the module choices and returns to the trigger without dismissing on IME Escape', async () => {
    await mountRack(handoffSnapshot())
    const trigger = onRack('pb-modules-menu-btn')!
    const key = async (target: Element, key: string, isComposing = false) => {
      await act(async () => { fireEvent.keyDown(target, { key, isComposing }) })
    }
    await key(trigger, 'ArrowUp')
    const choices = onRack('pb-modules-menu')!.querySelectorAll('[role="menuitemcheckbox"]')
    expect(document.activeElement).toBe(choices[choices.length - 1])
    await key(document.activeElement!, 'ArrowDown')
    expect(document.activeElement).toBe(choices[0])
    await key(document.activeElement!, 'Escape', true)
    expect(trigger.getAttribute('aria-expanded')).toBe('true')
    await key(document.activeElement!, 'Escape')
    expect(document.activeElement).toBe(trigger)
    expect(onRack('pb-modules-menu')).toBeNull()
  })

  it('keeps unsaved edits and the save button in sight after leaving 편집', async () => {
    const savedCalls: Array<{ id: string; toml: string }> = []
    await mountRack(handoffSnapshot(), { savedCalls })
    await startEditing(container)
    await press('patchbay-toggle-enabled')
    expect(onRack('patchbay-unsaved-tag')?.textContent?.trim()).toBe('저장 안 한 변경')

    const bar = within(container).getByRole('region', { name: '패치 변경 사항' })
    const save = within(bar).getByTestId<HTMLButtonElement>('patchbay-save-btn')
    expect(save.disabled).toBe(false)

    await press('pb-mode-toggle')
    expect(mode()).toBe('view')
    expect(onRack('patchbay-unsaved-tag')).not.toBeNull()
    expect(onRack('patchbay-power-state')?.textContent?.trim()).toBe('꺼짐')
    expect(onRack('patchbay-save-btn')).toBe(save)
    expect(save.disabled).toBe(false)
    expect(save.textContent?.trim()).toBe('저장 *')

    await press('patchbay-save-btn')
    await waitFor(() => {
      expect(savedCalls.map((c) => c.id)).toEqual(['wkbl-handoff'])
    })
    expect(savedCalls[0]!.toml).toContain('enabled = false')
    await waitFor(() => {
      expect(onRack('patchbay-unsaved-tag')).toBeNull()
    })
    expect(onRack('pb-draft-bar')).toBeNull()
    expect(onRack('patchbay-save-btn')).toBeNull()
    expect(mode()).toBe('view')
  })

  it('says in words whether the handoff is working, and gives each chip its state', async () => {
    const nowSec = 1_700_000_000
    const snap = handoffSnapshot()
    const handoff = snap.patches[0]!
    const fired = {
      c1: { lastFiredAt: nowSec - 30, lastSubjectKey: 'task-7' },
      c2: { lastFiredAt: nowSec - 600 },
    } as const
    const withActivity: PatchbaySnapshot = {
      ...snap,
      patches: [
        { ...handoff, cables: handoff.cables.map((c) => (c.id === 'c1' || c.id === 'c2' ? { ...c, ...fired[c.id] } : c)) },
        snap.patches[1]!,
      ],
    }
    await act(async () => {
      render(
        h(PatchbayRack, { isAdmin: true, canWrite: true, initialSnapshot: withActivity, transport: makeMockTransport([]), nowSec }),
        { container },
      )
    })
    expect(mode()).toBe('view')
    const status = onRack('pb-status-line')
    expect(status?.textContent?.replace(/\s+/g, ' ').trim()).toBe('켜짐 · 마지막 통과 30초 전 · 최근 활동 1')
    expect(status?.dataset.blocked).toBe('false')
    expect(onRack('pb-bar-state')?.contains(status ?? null)).toBe(true)
    expect([...container.querySelectorAll<HTMLElement>('.pb-flow-btn')].map((chip) => [
      chip.querySelector('.pb-flow-text')?.textContent?.trim(),
      chip.dataset.state,
      chip.querySelector('.pb-flow-state')?.textContent?.trim(),
    ])).toEqual([
      ['검증 승인 → wkbl-data', 'live', '최근 활동'],
      ['검증 승인 → wkbl-front', 'warm', '통과 이력'],
      ['검증 승인 → wkbl-web-leader', 'standby', '첫 신호 대기'],
    ])
    // Each chip holds one cable here; the chip and the drawn cable give the same state.
    for (const [n, id] of [[1, 'c1'], [2, 'c2'], [3, 'c3']] as const) {
      expect(onRack(`pb-flow-chip-${n}`)?.dataset.state).toBe(onRack(`patchbay-cable-${id}`)?.getAttribute('data-flow-state'))
    }
    expect(container.querySelectorAll('.pb-cable[data-flow-state="live"]')).toHaveLength(1)

    // The old count row and its line legend are gone.
    expect(onRack('pb-flow-legend')).toBeNull()
    expect(onRack('pb-meter-groups')).toBeNull()
  })

  it('says 차단 for a cable behind a closed gate on the chip, in the sentence and in the drawing', async () => {
    const nowSec = 1_700_000_000
    const snap = handoffSnapshot()
    const handoff = snap.patches[0]!
    const gated: PatchbaySnapshot = {
      ...snap,
      patches: [
        { ...handoff, cables: handoff.cables.map((c) => (c.id === 'c2' ? { ...c, gate: 'false', lastFiredAt: nowSec - 20 } : c)) },
        snap.patches[1]!,
      ],
    }
    await act(async () => {
      render(
        h(PatchbayRack, { isAdmin: true, canWrite: true, initialSnapshot: gated, transport: makeMockTransport([]), nowSec }),
        { container },
      )
    })
    expect(onRack('patchbay-cable-c2')?.getAttribute('data-flow-state')).toBe('blocked')
    expect(onRack('pb-flow-chip-2')?.dataset.state).toBe('blocked')
    expect(onRack('pb-flow-chip-state-2')?.textContent?.trim()).toBe('차단됨')
    expect(onRack('pb-flow-chip-2')?.title).toContain('통과 조건 닫힘: 항상 차단')
    const status = onRack('pb-status-line')
    expect(status?.dataset.blocked).toBe('true')
    expect(status?.textContent?.replace(/\s+/g, ' ').trim())
      .toBe('켜짐 · 마지막 통과 20초 전 · 차단 1 (검증 승인 → wkbl-front · 받은함: 통과 조건 닫힘: 항상 차단)')
  })

  describe('module summary card', () => {
    const nowSec = 1_700_000_000
    const ADDON_CARD = 'pb-mod-addon-run1-wkbl'
    // One cable from the wkbl Add-on's 요약 output to wkbl-data, fired 30 seconds ago.
    const addonRoute = (): PatchbaySnapshot => {
      const snap = handoffSnapshot()
      const handoff = snap.patches[0]!
      const fromAddon: PatchbayCable = {
        ...handoff.cables[0]!,
        id: 'addon-to-data',
        fromJack: 'addon:run1/wkbl.out.summary',
        lastFiredAt: nowSec - 30,
        lastSubjectKey: 'task-9',
      }
      return { ...snap, patches: [{ ...handoff, id: 'addon-route', name: 'wkbl 요약 넘기기', cables: [fromAddon] }, snap.patches[1]!] }
    }
    const mountAt = async (snapshot: PatchbaySnapshot) => {
      await act(async () => {
        render(
          h(PatchbayRack, { isAdmin: true, canWrite: true, initialSnapshot: snapshot, transport: makeMockTransport([]), nowSec }),
          { container },
        )
      })
    }
    const rows = (testId: string) =>
      [...(onRack(testId)?.querySelectorAll('li') ?? [])].map((li) => li.textContent?.replace(/\s+/g, ' ').trim())

    it('opens on hover in 보기 with what the Add-on sends out, where it goes and what it takes', async () => {
      await mountAt(addonRoute())
      expect(mode()).toBe('view')
      const card = onRack(ADDON_CARD)!
      expect(card.getAttribute('title')).toBeNull()
      await act(async () => {
        fireEvent.mouseEnter(card)
      })
      expect(onRack('pb-module-summary')?.getAttribute('role')).toBe('tooltip')
      expect(onRack('pb-module-summary')?.querySelector('strong')?.textContent).toBe('wkbl (run1)')
      expect(card.getAttribute('aria-describedby')).toBe('pb-module-summary')
      // 내보내는 것: the card's 내보냄 jacks, whether the server rings each, and the state of its cable.
      expect(rows('pb-module-summary-emits')).toEqual([
        '요약 · 출력 발생 가능 · 최근 활동',
        '완료: publish_card · 출력 없음',
      ])
      // 가는 곳: the cable leaving 요약, named as the receiving end, in the state it is drawn in.
      expect(rows('pb-module-summary-destinations')).toEqual(['요약 → wkbl-data · 받은함 · 최근 활동'])
      expect(onRack('patchbay-cable-addon-to-data')?.getAttribute('data-flow-state')).toBe('live')
      expect(onRack('pb-flow-chip-state-1')?.textContent?.trim()).toBe('최근 활동')
      // 받는 것: the 받음 jacks, the Add-on's actions among them. No cable arrives at either.
      expect(rows('pb-module-summary-takes')).toEqual(['새로고침', '실행: publish_card'])
      // The server sends no Add-on description yet, so the line is not drawn.
      expect(onRack('pb-module-summary-description')).toBeNull()

      await act(async () => {
        fireEvent.mouseLeave(card)
      })
      expect(onRack('pb-module-summary')).toBeNull()
      expect(card.getAttribute('aria-describedby')).toBeNull()
    })

    it('says no cable leaves the Add-on when none does', async () => {
      await mountAt(addonRoute())
      await choosePatch('blank-rack')
      expect(mode()).toBe('edit')
      await act(async () => {
        fireEvent.mouseEnter(onRack(ADDON_CARD)!)
      })
      expect(rows('pb-module-summary-destinations')).toEqual(['여기서 나가는 케이블 없음'])
      expect(rows('pb-module-summary-emits')).toEqual(['요약 · 출력 발생 가능', '완료: publish_card · 출력 없음'])
    })

    it('names each cable that arrives at a 받음 jack, from its sending end, in the state it is drawn in', async () => {
      const snap = addonRoute()
      const route = snap.patches[0]!
      const intoRefresh: PatchbayCable = {
        ...route.cables[0]!,
        id: 'verdict-to-refresh',
        fromJack: 'domain:verifier.out.verdict_approved',
        toJack: 'addon:run1/wkbl.in.refresh',
        lastFiredAt: undefined,
        lastSubjectKey: undefined,
      }
      await mountAt({ ...snap, patches: [{ ...route, cables: [...route.cables, intoRefresh] }, snap.patches[1]!] })
      await act(async () => {
        fireEvent.mouseEnter(onRack(ADDON_CARD)!)
      })
      expect(rows('pb-module-summary-takes')).toEqual(['검증 승인 → 새로고침 · 첫 신호 대기', '실행: publish_card'])
      expect(onRack('patchbay-cable-verdict-to-refresh')?.getAttribute('data-flow-state')).toBe('standby')
      // A module that only receives is still in the patch; the empty line is about what leaves it.
      expect(rows('pb-module-summary-destinations')).toEqual(['요약 → wkbl-data · 받은함 · 최근 활동'])
    })

    it('lists the first lines under a heading and counts the rest, so a busy module stays inside the window', async () => {
      const snap = addonRoute()
      const route = snap.patches[0]!
      const keepers = Array.from({ length: SUMMARY_LINES_SHOWN + 2 }, (_, i) => `fan-${i + 1}`)
      const fanOut = keepers.map((keeper): PatchbayCable => ({
        ...route.cables[0]!,
        id: `to-${keeper}`,
        toJack: `keeper:${keeper}.in.inbox`,
      }))
      await mountAt({
        ...snap,
        configuredKeeperNames: [...(snap.configuredKeeperNames ?? []), ...keepers],
        patches: [{ ...route, cables: fanOut }, snap.patches[1]!],
      })
      await act(async () => {
        fireEvent.mouseEnter(onRack(ADDON_CARD)!)
      })
      const lines = rows('pb-module-summary-destinations')
      expect(lines).toHaveLength(SUMMARY_LINES_SHOWN + 1)
      expect(lines.at(-1)).toBe('외 2개')
    })

    it('opens on keyboard focus, stays open while focus moves inside the card, and closes on Esc and on leaving', async () => {
      await mountAt(addonRoute())
      const card = onRack(ADDON_CARD)!
      expect(card.tabIndex).toBe(0)
      await act(async () => {
        card.focus()
      })
      expect(onRack('pb-module-summary')).not.toBeNull()

      const jack = card.querySelector<HTMLButtonElement>('button')!
      await act(async () => {
        jack.focus()
      })
      expect(onRack('pb-module-summary')).not.toBeNull()

      await act(async () => {
        fireEvent.keyDown(jack, { key: 'Escape' })
      })
      expect(onRack('pb-module-summary')).toBeNull()

      await act(async () => {
        card.focus()
      })
      expect(onRack('pb-module-summary')).not.toBeNull()
      await act(async () => {
        onRack('pb-mode-toggle')!.focus()
      })
      expect(onRack('pb-module-summary')).toBeNull()
    })

    it('opens in 편집 too, and a group card gives its duty as the line under the title', async () => {
      await mountAt(addonRoute())
      await startEditing(container, 'all')
      await act(async () => {
        fireEvent.mouseEnter(onRack(ADDON_CARD)!)
      })
      expect(rows('pb-module-summary-destinations')).toEqual(['요약 → wkbl-data · 받은함 · 최근 활동'])
      await act(async () => {
        fireEvent.mouseLeave(onRack(ADDON_CARD)!)
      })

      await act(async () => {
        fireEvent.mouseEnter(onRack('pb-mod-group-builders')!)
      })
      expect(onRack('pb-module-summary-description')?.textContent?.trim()).toBe('Build pool')
      expect(rows('pb-module-summary-destinations')).toEqual(['여기서 나가는 케이블 없음'])
    })

    it('gives the card back to the focused module when the pointer leaves another one', async () => {
      await mountAt(addonRoute())
      // 편집 draws the groups this patch does not use.
      await startEditing(container, 'all')
      const addon = onRack(ADDON_CARD)!
      const group = onRack('pb-mod-group-builders')!
      await act(async () => {
        addon.focus()
      })
      await act(async () => {
        fireEvent.mouseEnter(group)
      })
      expect(group.getAttribute('aria-describedby')).toBe('pb-module-summary')
      expect(addon.getAttribute('aria-describedby')).toBeNull()
      await act(async () => {
        fireEvent.mouseLeave(group)
      })
      expect(onRack('pb-module-summary')?.querySelector('strong')?.textContent).toBe('wkbl (run1)')
      expect(addon.getAttribute('aria-describedby')).toBe('pb-module-summary')
      expect(group.getAttribute('aria-describedby')).toBeNull()
    })

    it('names the card in aria-describedby only while it is drawn, and a cable in hand hides it', async () => {
      await mountAt(addonRoute())
      await startEditing(container, 'all')
      await press('pb-jack-addon:run1/wkbl.out.summary')
      const addon = onRack(ADDON_CARD)!
      await act(async () => {
        fireEvent.mouseEnter(addon)
      })
      expect(onRack('pb-module-summary')).toBeNull()
      expect(addon.getAttribute('aria-describedby')).toBeNull()
      // Esc puts the cable down; the card, no longer in the way, opens over the module the pointer is on.
      await act(async () => {
        fireEvent.keyDown(document.body, { key: 'Escape' })
      })
      expect(onRack('pb-module-summary')).not.toBeNull()
      expect(addon.getAttribute('aria-describedby')).toBe('pb-module-summary')
    })

    it('places the card again when the page scrolls, inside the window', async () => {
      await mountAt(addonRoute())
      const addon = onRack(ADDON_CARD)!
      let moduleLeft = 100
      // This module is measured on its own; the suite's stub gives the card a 120 px wide box.
      const cardWidth = 120
      addon.getBoundingClientRect = () => new DOMRect(moduleLeft, 20, 160, 80)
      await act(async () => {
        fireEvent.mouseEnter(addon)
      })
      const card = () => onRack('pb-module-summary')!
      expect(card().style.left).toBe('100px')
      moduleLeft = window.innerWidth + 400
      await act(async () => {
        fireEvent.scroll(container)
      })
      // The module is now past the window's right edge; the card's right edge stops 8 px short of it.
      expect(card().style.left).toBe(`${window.innerWidth - 8 - cardWidth}px`)
    })

    it('leaves Esc to a text field and to an IME composition, and closes on the next plain Esc', async () => {
      await mountAt(addonRoute())
      await startEditing(container, 'all')
      if (onRack('pb-tool-filter') === null) await press('pb-expand-tools')
      await act(async () => {
        fireEvent.mouseEnter(onRack(ADDON_CARD)!)
      })
      expect(onRack('pb-module-summary')).not.toBeNull()
      const search = onRack('pb-tool-filter')!
      await act(async () => {
        search.focus()
        fireEvent.keyDown(search, { key: 'Escape' })
      })
      expect(onRack('pb-module-summary')).not.toBeNull()
      await act(async () => {
        fireEvent.keyDown(document.body, { key: 'Escape', isComposing: true })
      })
      expect(onRack('pb-module-summary')).not.toBeNull()
      await act(async () => {
        fireEvent.keyDown(document.body, { key: 'Escape' })
      })
      expect(onRack('pb-module-summary')).toBeNull()
    })

    it('closes when its module leaves the page', async () => {
      await mountAt(addonRoute())
      const addon = onRack(ADDON_CARD)!
      await act(async () => {
        fireEvent.mouseEnter(addon)
      })
      expect(onRack('pb-module-summary')).not.toBeNull()
      // The module goes without a mouseleave, as when a refresh drops it; the next placement finds it gone.
      addon.remove()
      await act(async () => {
        fireEvent.scroll(container)
      })
      expect(onRack('pb-module-summary')).toBeNull()
    })

    it('closes on Esc inside 따라해보기 and leaves the walkthrough running', async () => {
      await mountAt(addonRoute())
      await press('pb-walkthrough-menu-btn')
      await press(`pb-walkthrough-${PATCHBAY_WALKTHROUGH_TRACKS[0]!.id}`)
      expect(onRack('pb-walkthrough-exit')).not.toBeNull()
      await act(async () => {
        fireEvent.mouseEnter(onRack('pb-mod-group-builders')!)
      })
      expect(onRack('pb-module-summary')).not.toBeNull()
      await act(async () => {
        fireEvent.keyDown(document.body, { key: 'Escape' })
      })
      expect(onRack('pb-module-summary')).toBeNull()
      expect(onRack('pb-walkthrough-exit')).not.toBeNull()
      // The next Esc, with no card open, is the rack's again.
      await act(async () => {
        fireEvent.keyDown(document.body, { key: 'Escape' })
      })
      expect(onRack('pb-walkthrough-exit')).toBeNull()
    })

    it('closes on Esc inside 전체화면 and keeps the rack in fullscreen', async () => {
      await mountAt(addonRoute())
      await press('pb-fullscreen-toggle')
      const root = () => onRack('patchbay-rack-root')!.dataset.fullscreen
      expect(root()).toBe('true')
      const addon = onRack(ADDON_CARD)!
      await act(async () => {
        addon.focus()
      })
      expect(onRack('pb-module-summary')).not.toBeNull()
      await act(async () => {
        fireEvent.keyDown(addon, { key: 'Escape' })
      })
      expect(onRack('pb-module-summary')).toBeNull()
      expect(root()).toBe('true')
      await act(async () => {
        fireEvent.keyDown(addon, { key: 'Escape' })
      })
      expect(root()).toBe('false')
    })
  })
})
