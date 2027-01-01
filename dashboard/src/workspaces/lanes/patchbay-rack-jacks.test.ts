import { exampleSignals as events } from './patchbay-example-signals'
import { describe, expect, it, vi } from 'vitest'
import { act, fireEvent, waitFor, within } from '@testing-library/react'
import { parse as parseToml } from 'smol-toml'
import { shellToasts } from '../../shell/shell-state'
import { moduleAddrKey } from '../../lib/patchbay-address'
import { parseOutJack, type PatchbayCable } from '../../patchbay/patchbay-model'
import { JACK_DRAG_START_DISTANCE_PX } from './patchbay-jack-drag'
import {
  armedStrip,
  blankRackSnapshot,
  cableCount,
  chassisEl,
  connectByDrag,
  container,
  dragCableOutOf,
  IN_JACK,
  jackEl,
  makeMockTransport,
  mountRack,
  OUT_JACK,
  patchSelect,
  pointerAt,
  previewPreset,
  q,
  saveButton,
  setUpRack,
  startEditing,
  storedWithCable,
} from './patchbay-rack.test-fixture'
import { makeFixtureSnapshot } from './patchbay-snapshot.test-fixture'

describe('plugging cables on the rack', () => {
  setUpRack()

  it('filters by the event of the actual output, independently of a gate on a different goal', async () => {
    const savedCalls: Array<{ id: string; toml: string }> = []
    await mountRack(storedWithCable(), { savedCalls })
    const rack = within(container)
    await startEditing(container)
    await act(async () => { fireEvent.click(rack.getByTestId('pb-flow-chip-1')) })
    const choose = (id: string, value: string) => act(async () => {
      fireEvent.change(rack.getByTestId(id), { target: { value } })
    })
    await choose('pb-cable-when-kind', 'goal:g-beta')
    await choose('pb-cable-gate-kind', 'goal_phase:g-alpha')
    await choose('pb-cable-gate-phase', 'verifying')
    expect(savedCalls).toEqual([])
    await act(async () => { fireEvent.click(saveButton()) })
    await waitFor(() => expect(savedCalls).toHaveLength(1))
    expect(parseToml(savedCalls[0]!.toml).cables).toMatchObject([
      { from: OUT_JACK, when: 'goal:g-beta', gate: 'goal_phase:g-alpha=verifying' },
    ])
  })

  it('saves one group selector on the all-goals measurement output', async () => {
    const base = storedWithCable()
    const patch = base.patches[0]!
    const from = 'domain:goals.out.measured'
    const line = { ...patch.cables[0]!, fromJack: from, toJack: 'keeper:b-1.in.inbox' }
    const savedCalls: Array<{ id: string; toml: string }> = []
    await mountRack({ ...base,
      groups: base.groups.map(g => g.id === 'builders' ? { ...g, goals: ['g-alpha', 'g-beta'] } : g),
      outJacks: [...base.outJacks, { jack: from, produced: true, exampleInput: 'goal', signalCases: [events.goal] }],
      patches: [{ ...patch, cables: [line] }],
    }, { savedCalls })
    await startEditing(container)
    const rack = within(container)
    await act(async () => { fireEvent.click(rack.getByTestId('pb-flow-chip-1')) })
    const when = rack.getByTestId<HTMLSelectElement>('pb-cable-when-kind')
    await act(async () => { fireEvent.change(when, { target: { value: 'group_goals:builders' } }) })
    expect(when.value).toBe('group_goals:builders')
    expect(savedCalls).toEqual([])
    await act(async () => { fireEvent.click(saveButton()) })
    await waitFor(() => expect(savedCalls).toHaveLength(1))
    expect(parseToml(savedCalls[0]!.toml).cables).toMatchObject([
      { from, to: line.toJack, when: 'group_goals:builders' },
    ])
  })

  it('preserves the selector when the group disappears and a wake setting is edited', async () => {
    const base = storedWithCable()
    const patch = base.patches[0]!
    const whenFilter = 'group_goals:absent'
    const line = { ...patch.cables[0]!, whenFilter, toJack: 'keeper:b-1.in.inbox' }
    const savedCalls: Array<{ id: string; toml: string }> = []
    await mountRack({ ...base, patches: [{ ...patch, cables: [line] }] }, { savedCalls })
    await startEditing(container)
    const rack = within(container)
    await act(async () => { fireEvent.click(rack.getByTestId('pb-flow-chip-1')) })
    const field = rack.getByTestId<HTMLSelectElement>('pb-cable-when-kind')
    expect(field.value).toBe(whenFilter)
    expect(field.selectedOptions[0]?.disabled).toBe(true)
    await act(async () => { fireEvent.click(rack.getByTestId('pb-wake-CARRY')) })
    await act(async () => { fireEvent.click(saveButton()) })
    await waitFor(() => expect(savedCalls).toHaveLength(1))
    expect(parseToml(savedCalls[0]!.toml).cables).toMatchObject([{ when: whenFilter, wake: 'carry' }])
  })

  it('starts two wires to the same group with different author settings and saves those settings', async () => {
    const savedCalls: Array<{ id: string; toml: string }> = []
    await mountRack(blankRackSnapshot(), { savedCalls })
    const plug = async (from: string) => {
      await act(async () => { fireEvent.click(jackEl(from)!) })
      await act(async () => { fireEvent.click(jackEl(IN_JACK)!) })
    }
    const addon = 'addon:run1/wkbl.out.summary'
    await plug(addon)
    expect(cableCount()).toBe(1)
    expect(q('pb-cable-excl')).toBeNull()
    await plug(OUT_JACK)
    expect(cableCount()).toBe(2)
    expect(q('pb-cable-excl')?.getAttribute('aria-pressed')).toBe('true')
    expect(savedCalls).toEqual([])
    await act(async () => { fireEvent.click(saveButton()) })
    await waitFor(() => expect(savedCalls).toHaveLength(1))
    expect(parseToml(savedCalls[0]!.toml).cables).toMatchObject([
      { from: addon, to: IN_JACK, exclude_actor: false },
      { from: OUT_JACK, to: IN_JACK, exclude_actor: true },
    ])
  })

  it('offers actor exclusion according to the sent event and preserves an old exclusion until removed', async () => {
    const base = storedWithCable()
    const patch = base.patches[0]!
    const sources = ['group:builders.out.all_idle', 'group:builders.out.task_submitted', 'schedule:morning.out.tick']
    const cables = sources.map((fromJack, index) => ({
      ...patch.cables[0]!, id: 'event-' + index, fromJack, toJack: 'keeper:b-1.in.inbox',
      excludeActor: index === 2,
    }))
    const savedCalls: Array<{ id: string; toml: string }> = []
    await mountRack({ ...base, patches: [{ ...patch, mounted: ['schedule:morning'], cables }] }, { savedCalls })
    await startEditing(container)
    const rack = within(container)
    const click = (id: string) => act(async () => { fireEvent.click(rack.getByTestId(id)) })
    await click('pb-flow-chip-1')
    expect(rack.getByTestId('pb-wake-NOW')).toBeTruthy()
    expect(rack.queryByTestId('pb-cable-excl')).toBeNull()
    await click('pb-flow-chip-2')
    await click('pb-cable-excl')
    await click('pb-flow-chip-3')
    const legacy = rack.getByTestId('pb-cable-excl')
    expect(legacy.getAttribute('aria-pressed')).toBe('true')
    legacy.focus()
    await click('pb-cable-excl')
    expect(rack.queryByTestId('pb-cable-excl')).toBeNull()
    expect(document.activeElement).toBe(rack.getByTestId('pb-cable-pulse'))
    expect(savedCalls).toEqual([])
    await click('patchbay-save-btn')
    await waitFor(() => expect(savedCalls).toHaveLength(1))
    expect(parseToml(savedCalls[0]!.toml).cables).toMatchObject([
      { from: sources[0], exclude_actor: false }, { from: sources[1], exclude_actor: true },
      { from: sources[2], exclude_actor: false },
    ])
  })

  it('does not treat an Add-on output named after a task as a task event', async () => {
    const base = storedWithCable()
    const patch = base.patches[0]!
    const from = 'addon:run1/wkbl.out.task_submitted'
    const line = { ...patch.cables[0]!, fromJack: from, toJack: 'keeper:b-1.in.inbox' }
    const savedCalls: Array<{ id: string; toml: string }> = []
    await mountRack({ ...base, patches: [{ ...patch, cables: [line] }] }, { savedCalls })
    await startEditing(container)
    const rack = within(container)
    await act(async () => { fireEvent.click(rack.getByTestId('pb-flow-chip-1')) })
    const when = rack.getByTestId<HTMLSelectElement>('pb-cable-when-kind')
    expect(rack.queryByTestId('pb-cable-excl')).toBeNull()
    for (const value of ['goal:g-beta', 'group_goals:builders', 'has_ref:task', 'has_ref:goal', 'has_ref:verification',
      'tool:masc_transition', 'verdict:approved', 'verdict:rejected']) {
      await act(async () => { fireEvent.change(when, { target: { value } }) })
      expect(saveButton().disabled).toBe(true)
    }
    await act(async () => { fireEvent.change(when, { target: { value: 'has_ref:addon_output' } }) })
    await act(async () => { fireEvent.click(saveButton()) })
    await waitFor(() => expect(savedCalls).toHaveLength(1))
    expect(parseToml(savedCalls[0]!.toml).cables).toMatchObject([{ from, when: 'has_ref:addon_output' }])
  })

  it('identifies an impossible stored filter and waits for an explicit replacement', async () => {
    const base = storedWithCable()
    const patch = base.patches[0]!
    const line = { ...patch.cables[0]!, fromJack: 'addon:run1/wkbl.out.task_submitted',
      toJack: 'keeper:b-1.in.inbox', whenFilter: 'verdict:approved' }
    const savedCalls: Array<{ id: string; toml: string }> = []
    await mountRack({ ...base, patches: [{ ...patch, cables: [line] }] }, { savedCalls })
    await startEditing(container)
    const rack = within(container)
    await act(async () => { fireEvent.click(rack.getByTestId('pb-flow-chip-1')) })
    const filter = rack.getByTestId<HTMLSelectElement>('pb-cable-when-kind')
    expect(filter.value).toBe('verdict:approved')
    expect(rack.getByText(/현재 필터를 통과할 수 없습니다/)).toBeTruthy()
    expect(saveButton().disabled).toBe(true)
    await act(async () => { fireEvent.change(filter, { target: { value: 'any' } }) })
    expect(rack.queryByText(/현재 필터를 통과할 수 없습니다/)).toBeNull()
    await act(async () => { fireEvent.click(saveButton()) })
    await waitFor(() => expect(savedCalls).toHaveLength(1))
    expect(parseToml(savedCalls[0]!.toml).cables).toMatchObject([{ from: line.fromJack, when: 'any' }])
  })

  it('keeps only rejection fields across a mixed group output, a switch and a gate', async () => {
    const base = storedWithCable()
    const patch = base.patches[0]!
    const source = 'group:builders.out.all'
    const wire = (id: string, fromJack: string, toJack: string) => ({
      ...patch.cables[0]!, id, fromJack, toJack, excludeActor: false,
    })
    const savedCalls: Array<{ id: string; toml: string }> = []
    await mountRack({
      ...base,
      outJacks: [{ jack: source, produced: true, signalCases: [events.submission, events.check, events.rejected, events.accepted] }],
      patches: [{
        ...patch,
        utilities: [
          { kind: 'SWITCH', id: 'intake', gate: null, branches: ['revise=verdict:rejected', 'audit=has_ref:check'] },
          { kind: 'GATE', id: 'office', gate: 'approval_clear', branches: [] },
        ],
        cables: [
          wire('incoming', source, 'utility:intake.in.trigger'),
          wire('rejected', 'utility:intake.out.branch:revise', 'utility:office.in.trigger'),
          wire('notify', 'utility:office.out.fire', 'keeper:b-1.in.inbox'),
          wire('evidence', 'utility:intake.out.branch:audit', 'group:reviewers.in.dispatch_one'),
        ],
      }],
    }, { savedCalls })
    await startEditing(container)
    const rack = within(container)
    const open = async (id: string) => {
      const wire = within(rack.getByTestId('patchbay-cable-' + id))
      await act(async () => { fireEvent.click(wire.getByRole('button')) })
      return rack.getByTestId<HTMLSelectElement>('pb-cable-when-kind')
    }
    const offers = (el: HTMLSelectElement, value: string) => [...el.options].some(o => !o.disabled && o.value === value)
    const revision = await open('notify')
    expect(offers(revision, 'verdict:rejected')).toBe(true)
    expect(offers(revision, 'verdict:approved')).toBe(false)
    expect(offers(revision, 'has_ref:check')).toBe(false)
    expect(rack.queryByTestId('pb-cable-excl')).toBeNull()
    await act(async () => { fireEvent.change(revision, { target: { value: 'has_ref:verification' } }) })
    const evidence = await open('evidence')
    expect(offers(evidence, 'has_ref:check')).toBe(true)
    expect(offers(evidence, 'has_ref:verification')).toBe(false)
    await act(async () => { fireEvent.change(evidence, { target: { value: 'has_ref:check' } }) })
    await act(async () => { fireEvent.click(rack.getByTestId('pb-cable-excl')) })
    expect(savedCalls).toHaveLength(0)
    await act(async () => { fireEvent.click(saveButton()) })
    await waitFor(() => expect(savedCalls).toHaveLength(1))
    expect(parseToml(savedCalls[0]!.toml).cables).toMatchObject([
      { id: 'incoming', when: 'any' }, { id: 'rejected', when: 'any' },
      { id: 'notify', when: 'has_ref:verification', exclude_actor: false },
      { id: 'evidence', when: 'has_ref:check', exclude_actor: true },
    ])
  })

  it('uses the server fields even when the output name and ring status stay the same', async () => {
    const base = storedWithCable()
    const patch = base.patches[0]!
    const cable = { ...patch.cables[0]!, whenFilter: 'has_ref:verification' }
    const savedCalls: Array<{ id: string; toml: string }> = []
    await mountRack({ ...base, patches: [{ ...patch, cables: [cable] }],
      outJacks: [{ jack: OUT_JACK, produced: true, signalCases: [{ canNameActor: false, filters: ['has_ref_task'] }] }],
    }, { savedCalls })
    await startEditing(container)
    const rack = within(container)
    await act(async () => { fireEvent.click(rack.getByTestId('pb-flow-chip-1')) })
    const filter = rack.getByTestId<HTMLSelectElement>('pb-cable-when-kind')
    expect(filter.value).toBe('has_ref:verification')
    expect(filter.selectedOptions[0]?.disabled).toBe(true)
    expect(rack.queryByTestId('pb-cable-excl')).toBeNull()
    expect([...filter.options].some(o => o.value === 'goal:g-beta')).toBe(false)
    await act(async () => { fireEvent.click(rack.getByTestId('pb-wake-CARRY')) })
    await act(async () => { fireEvent.click(saveButton()) })
    await waitFor(() => expect(savedCalls).toHaveLength(1))
    expect(parseToml(savedCalls[0]!.toml).cables).toMatchObject([
      { when: 'has_ref:verification', wake: 'carry', exclude_actor: false },
    ])
  })

  it('preserves a stored goal unavailable in the picker when another option changes', async () => {
    const base = storedWithCable()
    const patch = base.patches[0]!
    const line = { ...patch.cables[0]!, toJack: 'keeper:b-1.in.inbox', whenFilter: 'goal:missing', gate: 'goal_phase:missing=verifying' }
    const savedCalls: Array<{ id: string; toml: string }> = []
    await mountRack({ ...base, groups: base.groups.map(group => ({ ...group, goals: [] })), goalThroughput: { linkedGoalIds: [] },
      patches: [{ ...patch, cables: [line] }] }, { savedCalls })
    await startEditing(container)
    const rack = within(container)
    await act(async () => { fireEvent.click(rack.getByTestId('pb-flow-chip-1')) })
    expect(rack.queryByText(/현재 필터를 통과할 수 없습니다/)).toBeNull()
    await act(async () => { fireEvent.click(rack.getByTestId('pb-wake-CARRY')) })
    await act(async () => { fireEvent.click(saveButton()) })
    await waitFor(() => expect(savedCalls).toHaveLength(1))
    expect(parseToml(savedCalls[0]!.toml).cables).toMatchObject([
      { when: 'goal:missing', gate: 'goal_phase:missing=verifying', wake: 'carry' },
    ])
  })

  it('keeps a guided first connection in its draft and previews a gate without saving', async () => {
    const transport = makeMockTransport([])
    await mountRack({ ...blankRackSnapshot(), patches: [] }, { transport })
    const rack = within(container)
    const click = async (element: Element) => { await act(async () => { fireEvent.click(element) }) }
    await click(rack.getByRole('button', { name: '한 가닥 잇기' }))
    await click(jackEl(OUT_JACK)!)
    await click(rack.getByRole('button', { name: '케이블 내려놓기' }))
    expect(chassisEl().dataset.patching).toBe('false')
    await click(jackEl(OUT_JACK)!)
    await click(jackEl(IN_JACK)!)
    const guide = rack.getByRole('region', { name: '한 가닥 잇기' })
    const wire = chassisEl().querySelector<SVGElement>('[data-pb-wire]')!
    const opener = within(guide).getByRole('button', { name: '조건과 미리보기 열기' })
    await act(async () => {
      opener.focus()
      fireEvent.keyDown(opener, { key: 'Escape' })
    })
    await waitFor(() => expect(document.activeElement).toBe(wire))
    await act(async () => { fireEvent.keyDown(wire, { key: 'Enter' }) })
    await click(within(guide).getByRole('button', { name: '조건과 미리보기 열기' }))
    const inspector = rack.getByRole('complementary', { name: '선택한 연결' })
    expect(document.activeElement).toBe(inspector)
    const settings = within(inspector)
    const gate = settings.getByTestId('pb-cable-gate-kind')
    const preview = settings.getByTestId('pb-cable-pulse')
    const configure = (value: string) => act(async () => { fireEvent.change(gate, { target: { value } }) })
    await configure('always_closed')
    await click(preview)
    expect(settings.getByRole('status').dataset.result).toBe('blocked')
    await configure('approval_clear')
    await click(settings.getByTestId('pb-cable-gate-neg'))
    await click(preview)
    expect(settings.getByRole('status').dataset.result).toBe('dynamic')
    expect(jackEl(IN_JACK)?.dataset.flashing).toBe('false')
    await configure('always_open')
    await click(preview)
    expect(settings.getByRole('status').dataset.result).toBe('open')

    await click(jackEl(OUT_JACK)!)
    const repeatedReceiver = jackEl(IN_JACK)!
    await act(async () => { repeatedReceiver.focus() })
    expect(repeatedReceiver.dataset.compat).toBe('no')
    expect(within(guide).getByRole('status').dataset.compat).toBe('no')
    await act(async () => { repeatedReceiver.blur() })
    await click(repeatedReceiver)
    await act(async () => { fireEvent.pointerLeave(repeatedReceiver, { pointerType: 'touch' }) })
    expect(document.activeElement).toBe(repeatedReceiver)
    expect(within(guide).getByRole('status').dataset.compat).toBe('no')

    const alternateReceiver = jackEl('group:reviewers.in.dispatch_one')!
    await act(async () => {
      fireEvent.pointerMove(alternateReceiver, pointerAt(160, 280))
      fireEvent.pointerEnter(alternateReceiver, { pointerType: 'mouse' })
    })
    expect(within(guide).getByRole('status').dataset.compat).toBe('yes')
    await act(async () => {
      fireEvent.pointerLeave(alternateReceiver, { pointerType: 'mouse' })
      fireEvent.pointerMove(chassisEl(), pointerAt(170, 250))
    })
    expect(document.activeElement).toBe(repeatedReceiver)
    expect(within(guide).getByRole('status').dataset.compat).toBe('no')
    expect(rack.getByTestId('patchbay-ghost-wire').classList.contains('pb-ghost--bad')).toBe(false)
    await act(async () => { fireEvent.pointerEnter(alternateReceiver, { pointerType: 'mouse' }) })
    expect(within(guide).getByRole('status').dataset.compat).toBe('yes')
    await click(repeatedReceiver)
    expect(within(guide).getByRole('status').dataset.compat).toBe('no')
    expect(rack.getByTestId('patchbay-ghost-wire').classList.contains('pb-ghost--bad')).toBe(false)
    expect(cableCount()).toBe(1)
    expect(chassisEl().dataset.patching).toBe('true')
    await click(within(guide).getByRole('button', { name: '케이블 내려놓기' }))
    expect(transport.savePatch).not.toHaveBeenCalled()
    await click(saveButton())
    const [, toml, createOnly] = vi.mocked(transport.savePatch).mock.calls[0]!
    expect(createOnly).toBe(true)
    expect(parseToml(toml)).toMatchObject({
      patch: { enabled: false }, cables: [{ from: OUT_JACK, to: IN_JACK }],
    })
  })

  it('holds a downstream preview stop on the wire and keeps selection in the rack', async () => {
    const snapshot = makeFixtureSnapshot()
    const patch = snapshot.patches[0]!
    await mountRack({
      ...snapshot,
      patches: [{ ...patch, cables: patch.cables.map(cable =>
        cable.id === 'gate-to-review' ? { ...cable, gate: 'approval_clear' } : cable) }],
    })
    await startEditing(container)
    const rack = within(container)
    const stopped = rack.getByTestId('patchbay-cable-gate-to-review')
    const upstream = rack.getByTestId('patchbay-cable-submit-to-gate')
    const receivingJack = () => jackEl('group:reviewers.in.dispatch_one')!
    const previewFromSource = () => act(async () => {
      fireEvent.click(jackEl('group:builders.out.task_submitted')!, { shiftKey: true })
    })
    vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
    try {
      await previewFromSource()
      expect(upstream.getAttribute('data-preview-stop')).toBeNull()
      expect(stopped.dataset.previewStop).toBe('dynamic')
      expect(within(stopped).getByTestId('pb-shelf-preview-gate-to-review').dataset.previewStop).toBe('dynamic')
      expect(receivingJack().dataset.flashing).toBe('false')
      await act(async () => { await vi.runOnlyPendingTimersAsync() })
      expect(stopped.dataset.pulsing).toBe('false')
      expect(stopped.dataset.previewStop).toBe('dynamic')

      const hit = within(stopped).getByRole('button')
      hit.focus()
      await act(async () => { fireEvent.keyDown(hit, { key: 'Enter' }) })
      expect(hit.getAttribute('aria-pressed')).toBe('true')
      expect(document.activeElement).toBe(hit)
      // Both sides of the Gate belong to the first route. Selecting its
      // downstream cable shows that association without pinning the route.
      const summary = rack.getByTestId('pb-flow-chip-1')
      expect(summary.getAttribute('aria-current')).toBe('true')
      expect(summary.getAttribute('aria-pressed')).toBe('false')

      await act(async () => { fireEvent.click(rack.getByRole('button', { name: '선택한 연결 보기' })) })
      const inspector = rack.getByRole('complementary', { name: '선택한 연결' })
      expect(document.activeElement).toBe(inspector)
      await act(async () => {
        fireEvent.change(within(inspector).getByTestId('pb-cable-gate-kind'), { target: { value: 'always_open' } })
      })
      expect(stopped.getAttribute('data-preview-stop')).toBeNull()
      await previewFromSource()
      expect(receivingJack().dataset.flashing).toBe('true')
    } finally {
      vi.useRealTimers()
    }
  })
  it('selects either stopped branch and removes stale reasons when its condition changes', async () => {
    const snapshot = makeFixtureSnapshot()
    const patch = snapshot.patches[0]!
    const line = { ...patch.cables[0]!, fromJack: OUT_JACK, whenFilter: 'any' }
    const other = 'domain:verifier.out.verdict_approved'
    await mountRack({ ...snapshot, patches: [{ ...patch, utilities: [], cables: [
      { ...line, id: 'held', toJack: IN_JACK, gate: 'false' },
      { ...line, id: 'review', toJack: 'group:reviewers.in.dispatch_one', gate: 'approval_clear' },
      { ...line, id: 'approved-held', fromJack: other, toJack: IN_JACK, gate: 'false' },
      { ...line, id: 'approved-review', fromJack: other, toJack: 'group:reviewers.in.dispatch_one', gate: 'approval_clear' },
    ] }] })
    await startEditing(container)
    const rack = within(container)
    const preview = (jack = OUT_JACK) => act(async () => { fireEvent.click(jackEl(jack)!, { shiftKey: true }) })
    const notice = rack.getByRole('status', { name: '신호 미리보기 알림' })
    expect(notice.textContent?.trim()).toBe('')
    // Switching sources must update the live region even with the same count.
    await preview(other)
    expect(notice.textContent).toMatch(/검증 승인.*연결 2개/)
    expect(rack.getByTestId('patchbay-cable-approved-held').dataset.previewStop).toBe('closed')
    await preview()
    expect(notice.textContent).toMatch(/작업 제출.*연결 2개/)
    expect(rack.getByTestId('patchbay-cable-approved-held').dataset.previewStop).toBeUndefined()
    const group = rack.getByRole('group', { name: '미리보기에서 멈춘 연결' })
    const choose = (name: RegExp) => act(async () => { fireEvent.click(within(group).getByRole('button', { name })) })
    const current = (id: string) => within(rack.getByTestId('patchbay-cable-' + id)).getByRole('button').getAttribute('aria-pressed')
    await choose(/사건 확인 필요/)
    expect(current('review')).toBe('true')
    await choose(/조건 차단/)
    expect(current('review')).toBe('false')
    expect(current('held')).toBe('true')
    await act(async () => {
      fireEvent.change(rack.getByTestId('pb-cable-gate-kind'), { target: { value: 'always_open' } })
    })
    expect(group.isConnected).toBe(false)
    expect(notice.textContent?.trim()).toBe('')
    await preview()
    expect(rack.getByTestId('patchbay-cable-held').dataset.previewStop).toBeUndefined()
    expect(rack.getByTestId('patchbay-cable-review').dataset.previewStop).toBe('dynamic')
    expect(rack.queryByRole('group', { name: '미리보기에서 멈춘 연결' })).toBeNull()
  })

  it('marks where the live rack preview stops for an approval-dependent Gate', async () => {
    const snapshot = makeFixtureSnapshot()
    const patch = snapshot.patches[0]!
    await mountRack({ ...snapshot, patches: [{ ...patch, utilities: patch.utilities.map(util =>
      util.id === 'review-gate' ? { ...util, gate: 'approval_clear' } : util) }] })
    const rack = within(container)
    const gate = rack.getByTestId('pb-mod-util-review-gate')
    await act(async () => {
      fireEvent.click(jackEl('group:builders.out.task_submitted')!, { shiftKey: true })
    })
    expect(gate.dataset.blocked).toBe('true')
    expect(gate.textContent).toContain('실제 사건에서 확인')
    expect(rack.getByTestId('patchbay-cable-submit-to-gate').dataset.pulsing).toBe('true')
    expect(rack.getByTestId('patchbay-cable-gate-to-review').dataset.pulsing).toBe('false')
  })

  it('connects two jacks when a cable is dragged out of 내보냄 and released over 받음', async () => {
    await mountRack(blankRackSnapshot())
    expect(cableCount()).toBe(0)

    await dragCableOutOf(OUT_JACK)
    expect(armedStrip()).not.toBeNull()

    // The release renders before the click the browser sends after it, and
    // that click goes to the rack around both jacks. No timer runs in between.
    act(() => {
      fireEvent.pointerUp(jackEl(IN_JACK)!, pointerAt(320, 350))
    })
    expect(cableCount()).toBe(1)
    expect(armedStrip()).toBeNull()
    act(() => {
      fireEvent.click(chassisEl())
    })
    // That click belonged to the drag: the new cable is still the selected one.
    expect(container.querySelector('[data-testid="patchbay-cable-strip"]')).not.toBeNull()

    // A later click on the empty rack is a click again.
    await act(async () => {
      await new Promise((resolve) => setTimeout(resolve, 0))
    })
    await act(async () => {
      fireEvent.click(chassisEl())
    })
    expect(container.querySelector('[data-testid="patchbay-cable-strip"]')).toBeNull()
    expect(cableCount()).toBe(1)
  })

  it('leaves a press that does not move as the click that picks the cable up', async () => {
    await mountRack(blankRackSnapshot())
    const out = jackEl(OUT_JACK)!
    await act(async () => {
      fireEvent.pointerDown(out, pointerAt(100, 200))
      fireEvent.pointerMove(chassisEl(), pointerAt(100, 200 + JACK_DRAG_START_DISTANCE_PX - 1))
      fireEvent.pointerUp(out, pointerAt(100, 200))
      fireEvent.click(out)
    })
    expect(armedStrip()).not.toBeNull()
    await act(async () => {
      fireEvent.click(jackEl(IN_JACK)!)
    })
    expect(cableCount()).toBe(1)
  })

  it('puts the cable down when the drag is released over nothing or cancelled', async () => {
    await mountRack(blankRackSnapshot())

    await dragCableOutOf(OUT_JACK)
    await act(async () => {
      fireEvent.pointerUp(chassisEl(), pointerAt(500, 280))
    })
    expect(armedStrip()).toBeNull()
    expect(cableCount()).toBe(0)

    await dragCableOutOf(OUT_JACK)
    expect(armedStrip()).not.toBeNull()
    await act(async () => {
      fireEvent.pointerCancel(chassisEl(), pointerAt(500, 280))
    })
    expect(armedStrip()).toBeNull()

    // Escape ends the drag; the release that follows plugs nothing in.
    await dragCableOutOf(OUT_JACK)
    const target = jackEl(IN_JACK)!
    await act(async () => {
      fireEvent.keyDown(window, { key: 'Escape' })
    })
    expect(armedStrip()).toBeNull()
    // The button is still down. Where the pointer goes now is not the cable's end.
    await act(async () => {
      fireEvent.pointerMove(chassisEl(), pointerAt(480, 300))
    })
    await act(async () => {
      fireEvent.pointerUp(target, pointerAt(320, 350))
    })
    expect(cableCount()).toBe(0)
    // Picked up again without a pointer move, the cable has no loose end to draw.
    await act(async () => {
      await new Promise((resolve) => setTimeout(resolve, 0))
    })
    await act(async () => {
      fireEvent.click(jackEl(OUT_JACK)!)
    })
    expect(armedStrip()).not.toBeNull()
    expect(container.querySelector('[data-testid="patchbay-ghost-wire"]')).toBeNull()
  })

  it('says why a jack refuses the cable and puts the cable down', async () => {
    await mountRack(blankRackSnapshot())
    await dragCableOutOf(OUT_JACK)
    await act(async () => {
      fireEvent.pointerUp(jackEl(IN_JACK)!, pointerAt(320, 350))
    })
    expect(cableCount()).toBe(1)

    // The same pair again is a duplicate.
    await dragCableOutOf(OUT_JACK)
    await act(async () => {
      fireEvent.pointerUp(jackEl(IN_JACK)!, pointerAt(320, 350))
    })
    expect(cableCount()).toBe(1)
    expect(armedStrip()).toBeNull()
    expect(container.querySelector('[data-testid="patchbay-error"]')?.textContent).toContain('→')
  })

  it('names the loop the server found on the patch, step by step', async () => {
    const base = makeFixtureSnapshot()
    const first = base.patches[0]!
    await mountRack({
      ...base,
      patches: [{
        ...first,
        selfRunningLoop: [
          { patchId: first.id, cableId: first.cables[0]!.id, keeperName: 'lead' },
          { patchId: 'night-watch', cableId: 'c9', keeperName: null },
        ],
      }],
    })
    const steps = [...container.querySelectorAll('[data-testid="patchbay-loop-notice"] li')]
      .map((step) => step.textContent?.trim() ?? '')
    expect(steps).toHaveLength(2)
    // A cable of the patch on the rack is named as the rack names it, with the Keeper whose turn it opens.
    expect(steps[0]).toMatch(/ → .+lead/)
    // A cable of another patch is named by its ids.
    expect(steps[1]).toBe('패치 night-watch의 케이블 c9')
  })

  it.each(['diagram', 'stage'] as const)('restores first-cable editing after closing a %s preset preview without a saved patch', async view => {
    await mountRack({ ...makeFixtureSnapshot(), patches: [] })
    expect(jackEl(OUT_JACK)).not.toBeNull()
    await previewPreset()
    await act(async () => {
      fireEvent.click(q(`pb-view-${view}`)!)
    })
    expect(q(`pb-view-${view}`)?.getAttribute('aria-pressed')).toBe('true')
    await act(async () => {
      fireEvent.click(q('pb-preset-exit')!)
    })
    expect(q('pb-view-toggle')).toBeNull()
    expect(jackEl(OUT_JACK)).not.toBeNull()
    await connectByDrag()
    expect(patchSelect().value).toBe('patch-1')
    expect(q('pb-view-shelf')?.getAttribute('aria-pressed')).toBe('true')
    expect(cableCount()).toBe(1)
  })

  it('returns focus from inline preset settings to the selected wire on Escape', async () => {
    await mountRack(makeFixtureSnapshot())
    await previewPreset()
    const wire = chassisEl().querySelector<SVGElement>('[data-pb-wire]')!
    await act(async () => { fireEvent.click(wire) })
    const rack = within(container)
    const settings = rack.getByRole('region', { name: '선택한 연결 설정' })
    const close = within(settings).getByRole('button', { name: '설정 닫기' })
    await act(async () => {
      close.focus()
      fireEvent.keyDown(close, { key: 'Escape' })
    })
    expect(rack.queryByRole('region', { name: '선택한 연결 설정' })).toBeNull()
    expect(q('pb-preset-exit')).not.toBeNull()
    await waitFor(() => expect(document.activeElement).toBe(wire))
  })

  it('starts an unsaved patch for the first cable when the workspace has none', async () => {
    const savedCalls: Array<{ id: string; toml: string }> = []
    await mountRack({ ...makeFixtureSnapshot(), patches: [] }, { savedCalls })
    const select = () => container.querySelector('[data-testid="patchbay-patch-select"]') as HTMLSelectElement
    expect(select().value).toBe('')
    expect(container.querySelector('[data-testid="pb-corridor-hint"]')?.textContent).toContain('끌어다 놓거나')
    expect(jackEl(OUT_JACK)!.getAttribute('aria-disabled')).toBeNull()

    // Holding the cable changes nothing yet.
    await dragCableOutOf(OUT_JACK)
    expect(armedStrip()).not.toBeNull()
    expect(select().value).toBe('')
    await act(async () => {
      fireEvent.pointerUp(jackEl(IN_JACK)!, pointerAt(320, 350))
    })
    expect(select().value).toBe('patch-1')
    expect(cableCount()).toBe(1)

    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="patchbay-save-btn"]') as HTMLButtonElement)
    })
    await waitFor(() => {
      expect(savedCalls).toHaveLength(1)
    })
    expect(savedCalls[0]!.id).toBe('patch-1')
    expect(savedCalls[0]!.toml).toContain(`from = "${OUT_JACK}"`)
    expect(savedCalls[0]!.toml).toContain(`to = "${IN_JACK}"`)
  })

  it('tells a reader why no cable can be picked up', async () => {
    await mountRack(blankRackSnapshot(), { canWrite: false })
    expect(container.querySelector('[data-testid="pb-corridor-hint"]')?.textContent).toContain('읽기 전용')
    expect(container.querySelector('[data-testid="patchbay-new-patch-btn"]')).toBeNull()
    expect(jackEl(OUT_JACK)!.getAttribute('aria-disabled')).toBe('true')

    // Both clicks of a double-click say why, in one toast. No line is added
    // above the rack, so the jack stays where the second click expects it.
    const reasons = () => shellToasts.peek().filter((t) => t.message.includes('읽기 전용')).length
    const before = reasons()
    await act(async () => {
      fireEvent.click(jackEl(OUT_JACK)!)
    })
    await act(async () => {
      fireEvent.click(jackEl(OUT_JACK)!)
    })
    expect(armedStrip()).toBeNull()
    expect(reasons()).toBe(before + 1)
    expect(container.querySelector('[data-testid="patchbay-error"]')).toBeNull()

    await dragCableOutOf(OUT_JACK)
    expect(armedStrip()).toBeNull()
  })

  it('makes no patch for a cable that is only held', async () => {
    await mountRack({ ...makeFixtureSnapshot(), patches: [] })
    const select = () => container.querySelector('[data-testid="patchbay-patch-select"]') as HTMLSelectElement
    const canSave = () => {
      const button = container.querySelector('[data-testid="patchbay-save-btn"]')
      return button instanceof HTMLButtonElement && !button.disabled
    }
    expect(canSave()).toBe(false)

    // A double-click sends a test signal. Its two clicks pick the cable up and
    // put it down again.
    const out = jackEl(OUT_JACK)!
    await act(async () => {
      fireEvent.click(out)
    })
    expect(armedStrip()).not.toBeNull()
    await act(async () => {
      fireEvent.click(out)
    })
    await act(async () => {
      fireEvent.dblClick(out)
    })
    expect(armedStrip()).toBeNull()
    expect(select().value).toBe('')
    expect(canSave()).toBe(false)

    // Picked up and put down with Escape: still nothing to save.
    await act(async () => {
      fireEvent.click(out)
    })
    await act(async () => {
      fireEvent.keyDown(window, { key: 'Escape' })
    })
    expect(select().value).toBe('')
    expect(canSave()).toBe(false)

    // The click that plugs it in is what starts the patch.
    await act(async () => {
      fireEvent.click(out)
    })
    await act(async () => {
      fireEvent.click(jackEl(IN_JACK)!)
    })
    expect(select().value).toBe('patch-1')
    expect(cableCount()).toBe(1)
    expect(canSave()).toBe(true)
  })

  it('keeps a press that shakes on the jack as the click that picks the cable up', async () => {
    await mountRack(blankRackSnapshot())
    const out = jackEl(OUT_JACK)!
    // In browser order: the pointer travels past the drag distance without
    // leaving the jack, the release renders, then the click arrives.
    act(() => {
      fireEvent.pointerDown(out, pointerAt(100, 200))
      fireEvent.pointerMove(out, pointerAt(100, 200 + JACK_DRAG_START_DISTANCE_PX + 1))
      fireEvent.pointerUp(out, pointerAt(100, 200 + JACK_DRAG_START_DISTANCE_PX + 1))
    })
    act(() => {
      fireEvent.click(out)
    })
    expect(armedStrip()).not.toBeNull()
  })

  it('finishes a drag that is released before the rack has redrawn', async () => {
    await mountRack(blankRackSnapshot())
    // Press, leave the jack and release inside one frame: the release is
    // handled by the render that had not yet seen the cable picked up.
    act(() => {
      fireEvent.pointerDown(jackEl(OUT_JACK)!, pointerAt(100, 200))
      fireEvent.pointerMove(chassisEl(), pointerAt(100, 200 + JACK_DRAG_START_DISTANCE_PX))
      fireEvent.pointerUp(chassisEl(), pointerAt(500, 280))
    })
    expect(armedStrip()).toBeNull()
    expect(cableCount()).toBe(0)

    await act(async () => {
      await new Promise((resolve) => setTimeout(resolve, 0))
    })
    act(() => {
      fireEvent.pointerDown(jackEl(OUT_JACK)!, pointerAt(100, 200))
      fireEvent.pointerMove(chassisEl(), pointerAt(100, 200 + JACK_DRAG_START_DISTANCE_PX))
      fireEvent.pointerUp(jackEl(IN_JACK)!, pointerAt(320, 350))
    })
    expect(armedStrip()).toBeNull()
    expect(cableCount()).toBe(1)
  })

  it('shows every Keeper 받은함 jack before a cable is picked up', async () => {
    await mountRack(blankRackSnapshot())
    expect(container.querySelector('[data-testid="pb-mod-keepers"]')).not.toBeNull()
    for (const keeper of ['b-1', 'b-2', 'r-1', 'r-2']) {
      expect(jackEl(`keeper:${keeper}.in.inbox`)).not.toBeNull()
    }
  })

  // One card holds the jacks of every Keeper; a long name cut short must not take the event with it.
  it('names a Keeper card jack by its Keeper and its event on lines of their own, never by its address', async () => {
    const snap = blankRackSnapshot()
    const cable: PatchbayCable = {
      id: 'b1-done-to-r1',
      fromJack: 'keeper:b-1.out.turn_closed',
      toJack: 'keeper:r-1.in.inbox',
      wake: 'NOW',
      whenFilter: 'any',
      excludeActor: false,
      gate: null,
    }
    await mountRack({ ...snap, patches: [{ ...snap.patches[0]!, cables: [cable] }] })
    const socket = jackEl('keeper:b-1.out.turn_closed')!
    const port = socket.closest('.pb-port')!
    expect(port.querySelector('.pb-port-owner')?.textContent).toBe('b-1')
    expect(port.querySelector('.pb-port-event')?.textContent).toBe('턴 종료')
    expect(socket.getAttribute('aria-label')).toBe('내보냄 b-1 턴 종료')
    const tips = [...port.querySelectorAll('[title]')].map((el) => el.getAttribute('title') ?? '')
    expect(tips.length).toBeGreaterThan(0)
    expect(tips.filter((tip) => tip.includes('keeper:'))).toEqual([])
  })

  it('lists the endings of a check on a group that has one and on its members, and on no other card', async () => {
    const snap = blankRackSnapshot()
    const check = { name: 'page', runner: 'web-checker', harnessSha256: 'a'.repeat(64), timeoutSec: 600, argv: ['sh', 'check.sh'], steps: ['render'] }
    const endings = ['check_passed', 'check_failed', 'check_stopped', 'check_invalid']
    const withCheck = ['group:builders', 'keeper:b-1', 'keeper:b-2']
    const withoutCheck = ['group:reviewers', 'keeper:r-1']
    await mountRack({
      ...snap,
      groups: snap.groups.map((group) => (group.id === 'builders' ? { ...group, checks: [check] } : group)),
      outJacks: [...withCheck, ...withoutCheck].flatMap(module =>
        endings.map(port => ({ jack: `${module}.out.${port}`, produced: true }))),
    })
    for (const button of [...container.querySelectorAll<HTMLButtonElement>('[data-testid^="pb-expand-"]')]) {
      await act(async () => {
        fireEvent.click(button)
      })
    }
    for (const port of endings) {
      for (const module of withCheck) {
        expect(jackEl(`${module}.out.${port}`), `${module} ${port}`).not.toBeNull()
      }
      for (const module of withoutCheck) {
        expect(jackEl(`${module}.out.${port}`), `${module} ${port}`).toBeNull()
      }
    }
    expect(jackEl('group:reviewers.out.task_submitted')).not.toBeNull()
    expect(jackEl('keeper:r-1.out.turn_closed')).not.toBeNull()
    await connectByDrag()
    await act(async () => { fireEvent.click(q('pb-connected-only')!) })
    await act(async () => { fireEvent.click(q('pb-connect-search')!) })
    for (const port of endings) {
      for (const module of withCheck) expect(q(`pb-wire-option-${module}.out.${port}`)).toHaveProperty('disabled', false)
      for (const module of withoutCheck) expect(q(`pb-wire-option-${module}.out.${port}`)).toBeNull()
    }
  })

  it('gives every jack on the rack its own spoken name, so two group cards never share one', async () => {
    await mountRack(makeFixtureSnapshot())
    await startEditing(container, 'all')
    for (const button of [...container.querySelectorAll<HTMLButtonElement>('[data-testid^="pb-expand-"]')]) {
      await act(async () => {
        fireEvent.click(button)
      })
    }
    const names = [...container.querySelectorAll('.pb-sock')].map((el) => el.getAttribute('aria-label') ?? '')
    expect(names).toContain('받음 builders 구성원 1명')
    expect(names).toContain('받음 reviewers 구성원 1명')
    expect(names.filter((name, i) => names.indexOf(name) !== i)).toEqual([])
  })

  it('offers tool results without proposing an unproduced call, and honors a server that produces it', async () => {
    const snap = makeFixtureSnapshot()
    const live = 'tool:masc_lane_act.out.called'
    await mountRack({ ...snap, outJacks: [{ jack: live, produced: true }] })
    await startEditing(container, 'all')
    await act(async () => { fireEvent.click(container.querySelector('[data-testid="pb-expand-tools"]')!) })
    expect(jackEl('tool:masc_transition.out.called')).toBeNull()
    expect(jackEl('tool:masc_transition.out.succeeded')).not.toBeNull()
    expect(jackEl('tool:masc_transition.out.failed')).not.toBeNull()
    expect(jackEl(live)).not.toBeNull()
  })

  it('preserves a saved tool call wire without offering a second silent wire', async () => {
    const fromJack = 'tool:masc_transition.out.called'
    const snap = makeFixtureSnapshot()
    const patch = snap.patches[0]!
    const cable = { ...patch.cables.find((wire) => wire.id === 'tool-to-refresh')!, fromJack }
    await mountRack({
      ...snap, outJacks: [{ jack: fromJack, produced: false }],
      patches: [{ ...patch, cables: [cable] }],
    })
    expect(jackEl(fromJack)?.getAttribute('data-silent')).toBe('true')
    expect(moduleAddrKey(parseOutJack(fromJack)!.owner)).toBe(fromJack.split('.out.')[0])
    expect(container.querySelector('[data-testid="patchbay-cable-tool-to-refresh"]')?.getAttribute('data-flow-state')).toBe('silent')
    await startEditing(container)
    const jack = jackEl(fromJack)!
    expect(jack.getAttribute('aria-disabled')).toBe('true')
    await act(async () => { fireEvent.click(jack) })
    expect(armedStrip()).toBeNull()
    await dragCableOutOf(fromJack)
    expect(armedStrip()).toBeNull()
  })

  it('marks a jack the server says nothing rings, and draws its cable 울리지 않음 instead of waiting for a first signal', async () => {
    const snap = blankRackSnapshot()
    const cable: PatchbayCable = {
      id: 'b1-submits-to-r1',
      fromJack: 'keeper:b-1.out.task_submitted',
      toJack: 'keeper:r-1.in.inbox',
      wake: 'NOW',
      whenFilter: 'any',
      excludeActor: false,
      gate: null,
    }
    await mountRack({
      ...snap,
      outJacks: [{ jack: 'keeper:b-1.out.task_submitted', produced: false }, { jack: 'keeper:b-1.out.turn_closed', produced: true }],
      patches: [{ ...snap.patches[0]!, cables: [cable] }],
    })
    const socket = jackEl('keeper:b-1.out.task_submitted')!
    expect(socket.getAttribute('data-silent')).toBe('true')
    expect(socket.getAttribute('aria-label')).toContain('출력 없음')
    expect(container.querySelector('[data-testid="patchbay-cable-b1-submits-to-r1"]')?.getAttribute('data-flow-state')).toBe('silent')
    expect(container.querySelector('[data-testid="pb-status-line"]')?.textContent).toContain('출력 없음 1')
 
    // A preview from it would draw a signal that cannot happen, so the rack says why and draws none.
    const toastMark = Math.max(0, ...shellToasts.peek().map((t) => t.id))
    await act(async () => {
      fireEvent.click(socket, { shiftKey: true })
    })
    expect(shellToasts.peek().filter((t) => t.id > toastMark)).toHaveLength(1)
    expect(container.querySelector('[data-testid="patchbay-cable-b1-submits-to-r1"]')?.getAttribute('data-pulsing')).not.toBe('true')
    expect(socket.getAttribute('title')).not.toContain('통과 미리보기')
  })
})
