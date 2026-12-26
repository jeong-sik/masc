// @vitest-environment jsdom

import { useState } from 'react'
import { act, cleanup, fireEvent, render, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { observedValue } from '../../core/resource-cache'
import { html } from '../../lib/html'
import { resetPortraitCacheForTests } from '../../lib/portrait-cache'
import { ok } from '../../lib/result'
import { resetShellStateForTests, shellToasts, viewportWidth } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import { letGo } from '../models/dragging'
import type { GroupMoveTransport, KeeperGroupChange } from './keeper-group-moves'
import { KeeperRoster } from './keeper-roster'
import { closedRosterGroups } from './keeper-roster-groups'
import type { KeeperRosterItem } from './types'

type SetGroup = GroupMoveTransport['setKeeperGroup']

const keeper = (name: string, group: string | null, owner: string | null): KeeperRosterItem => ({
  name, ownership: owner === null ? { kind: 'operator' } : { kind: 'person', ownerAccountId: owner }, status: 'running', phase: 'running', health: 'healthy', paused: false, keepalive_running: true,
  activation_mode: 'autonomous', runtime_id: 'main', sandbox_profile: 'microvm', group,
  context_ratio: 0.4, context_tokens: 1, context_max: 2, context_unavailable_reason: null, attention: { state: 'clear' },
  runtime_blocker_summary: null, last_failure: null, directory_issue: null, turns_24h: 3,
  candle_balance_milli: '0', portrait_equipment: null, chat_control_token: null, active_turn: null,
})

/** The list with a server behind it: a move that is saved is in the next read. `personal` names the Keepers of a person. */
function open(setKeeperGroup?: SetGroup, personal: readonly string[] = []) {
  const groups = new Map<string, string | null>([['ada', 'art'], ['bo', 'art'], ['cy', 'ops'], ['di', null]])
  const read = () => [...groups].map(([name, group]) => keeper(name, group, personal.includes(name) ? 'acct-alice' : null))
  const save = vi.fn<SetGroup>(setKeeperGroup ?? (async (name, group) => {
    groups.set(name, group)
    return ok({ kind: 'updated' as const, keeperName: name, groupId: group })
  }))
  const onSelect = vi.fn()
  const create = vi.fn<GroupMoveTransport['createKeeperGroup']>(async groupId => ok({ kind: 'created' as const, groupId }))
  const changed = vi.fn<(change: KeeperGroupChange) => Promise<void>>(async () => {})
  function Screen() {
    const [roster, setRoster] = useState(read)
    const [selected, setSelected] = useState('ada')
    return html`<${KeeperRoster}
      roster=${observedValue(roster, Date.now())}
      turnsObservation=${null}
      selectedKeeper=${selected}
      onSelectKeeper=${(name: string) => { onSelect(name); setSelected(name) }}
      onCreatedKeeper=${vi.fn()}
      onGroupsChanged=${async (change: KeeperGroupChange) => { await changed(change); setRoster(read()) }}
      moveTransport=${{ setKeeperGroup: save, createKeeperGroup: create }}
    />`
  }
  const view = render(html`<${Screen} />`)
  const row = (name: string) => view.container.querySelector<HTMLElement>(`.kp-roster-row[data-keeper="${name}"]`)
  /** The Keepers under each heading, from top to bottom. */
  const shown = () => {
    const under: Record<string, string[]> = {}
    let last = ''
    for (const line of view.container.querySelectorAll<HTMLElement>('.kp-roster-group, .kp-roster-row')) {
      if (line.matches('.kp-roster-group')) under[last = line.querySelector('.kp-roster-group-name')!.textContent!] = []
      else under[last]!.push(line.dataset.keeper!)
    }
    return under
  }
  return { view, row, shown, save, create, changed, onSelect }
}

const carry = () => ({ setData: vi.fn(), setDragImage: vi.fn(), effectAllowed: 'none', dropEffect: 'none' })

describe('moving a Keeper to another group from the list', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    resetPortraitCacheForTests()
    resetShellStateForTests()
    closedRosterGroups.value = []
    authSession.value = makeSignedInSession({ role: 'admin' })
    // jsdom lays nothing out: the virtual list needs a height to keep its rows.
    vi.spyOn(HTMLElement.prototype, 'clientHeight', 'get').mockReturnValue(480)
    vi.spyOn(HTMLElement.prototype, 'offsetHeight', 'get').mockReturnValue(480)
    vi.spyOn(HTMLElement.prototype, 'offsetWidth', 'get').mockReturnValue(260)
  })

  afterEach(() => {
    cleanup()
    letGo()
    resetShellStateForTests()
    resetPortraitCacheForTests()
    closedRosterGroups.value = []
    vi.unstubAllGlobals()
    vi.restoreAllMocks()
  })

  it('keeps a closed group reachable on a phone and preserves its desktop setting', () => {
    closedRosterGroups.value = [':ops']
    const { row, onSelect, save } = open()
    expect(row('cy')).toBeNull()
    act(() => { viewportWidth.value = 390 })
    expect(row('cy')!.textContent).toContain('ops')
    expect(row('di')!.textContent).toContain('그룹 없음')
    expect(row('cy')!.draggable).toBe(false)
    fireEvent.click(row('cy')!)
    expect(onSelect).toHaveBeenCalledWith('cy')
    expect(save).not.toHaveBeenCalled()
    expect(closedRosterGroups.value).toEqual([':ops'])
  })

  it('drops one on any line of the other group, and shows it there before the server has answered', async () => {
    let answer!: () => void
    const waits = new Promise<void>((resolve) => { answer = resolve })
    const { row, shown, save, onSelect } = open(async (keeperName, groupId) => {
      await waits
      return ok({ kind: 'updated' as const, keeperName, groupId })
    })
    const dataTransfer = carry()
    fireEvent.dragStart(row('bo')!, { dataTransfer })
    // Its own group takes nothing.
    expect(fireEvent.dragOver(row('ada')!, { dataTransfer })).toBe(true)
    // A line that takes the drop says so to the browser, and its whole group lights up.
    expect(fireEvent.dragOver(row('cy')!, { dataTransfer })).toBe(false)
    expect(row('cy')!.dataset.drop).toBe('true')
    expect(row('ada')!.dataset.drop).toBeUndefined()
    fireEvent.drop(row('cy')!, { dataTransfer })

    expect(save).toHaveBeenCalledExactlyOnceWith('bo', 'ops')
    expect(shown().ops).toEqual(['bo', 'cy'])
    expect(row('bo')!.draggable).toBe(false)
    await act(async () => { answer() })
    expect(onSelect).not.toHaveBeenCalled()
  })

  it.each(['grip', 'settings'])('accepts a drop from the grip onto the other group’s %s', async (where) => {
    const { row, view, shown, save } = open()
    const dataTransfer = carry()
    const grip = (name: string) => row(name)!.closest('.vlist-row')!.querySelector('.kp-roster-grip')!
    fireEvent.dragStart(grip('bo'), { dataTransfer })
    const target = where === 'grip' ? grip('cy') : view.getByRole('button', { name: 'ops 그룹 설정' })
    expect(fireEvent.dragOver(target, { dataTransfer })).toBe(false)
    expect(row('cy')!.dataset.drop).toBe('true')
    fireEvent.drop(target, { dataTransfer })
    await waitFor(() => expect(row('bo')!.draggable).toBe(true))
    expect(save).toHaveBeenCalledExactlyOnceWith('bo', 'ops')
    expect(shown().ops).toEqual(['bo', 'cy'])
  })

  it('does not turn a stale drop target into a request to leave a group', () => {
    const { row, save } = open()
    const dataTransfer = carry()
    fireEvent.dragStart(row('bo')!, { dataTransfer })
    const target = row('cy')!
    target.dataset.groupKey = ':disappeared'
    fireEvent.drop(target, { dataTransfer })
    expect(save).not.toHaveBeenCalled()
  })

  it('goes there from the menu too, without a drag', async () => {
    const { view, shown, save } = open()
    fireEvent.click(view.getByRole('button', { name: 'cy 그룹 옮기기' }))
    fireEvent.click(await view.findByRole('menuitemradio', { name: 'art' }))
    await waitFor(() => expect(save).toHaveBeenCalledExactlyOnceWith('cy', 'art'))
    await waitFor(() => expect(shown()).toEqual({ art: ['ada', 'bo', 'cy'], '그룹 없음': ['di'] }))
  })

  it('puts one back when the server refuses, and says why', async () => {
    const { row, shown, save } = open(async () => ok({ kind: 'keeper_not_found' as const, reason: 'cy was removed' }))
    const dataTransfer = carry()
    fireEvent.dragStart(row('cy')!, { dataTransfer })
    fireEvent.dragOver(row('ada')!, { dataTransfer })
    fireEvent.drop(row('ada')!, { dataTransfer })
    await waitFor(() => expect(shellToasts.value.at(-1)?.message).toContain('cy was removed'))
    expect(save).toHaveBeenCalledTimes(1)
    expect(shown().ops).toEqual(['cy'])
  })

  it.each([false, true])('rolls back the move after creation and only refreshes the same session (changed=%s)', async switched => {
    const { view, shown, row, save, create, changed } = open()
    save.mockResolvedValueOnce(ok({ kind: 'group_not_found' as const, reason: 'missing' }))
    save.mockImplementationOnce(async () => {
      if (switched) bumpSessionEpoch()
      return ok({ kind: 'validation_failure' as const, reason: 'assignment refused' })
    })
    let finish!: () => void
    const pending = new Promise<void>(resolve => { finish = resolve })
    changed.mockReturnValueOnce(pending)
    const dataTransfer = carry()
    fireEvent.dragStart(row('bo')!, { dataTransfer })
    fireEvent.drop(view.container.querySelector('[data-group-key="::new"]')!, { dataTransfer })
    const form = within(view.getByTestId('keeper-new-group'))
    fireEvent.input(form.getByRole('textbox'), { target: { value: 'Night Shift' } })
    fireEvent.click(form.getByRole('button', { name: '만들기' }))
    await waitFor(() => expect(save).toHaveBeenCalledTimes(2))
    await waitFor(() => expect(shown().art).toEqual(['ada', 'bo']))
    expect(shown()['night-shift']).toBeUndefined()
    expect(create).toHaveBeenCalledExactlyOnceWith('night-shift')
    if (switched) {
      expect(changed).not.toHaveBeenCalled()
      expect(shellToasts.value).toHaveLength(0)
    } else {
      expect(changed).toHaveBeenCalledExactlyOnceWith({ kind: 'created', groupId: 'night-shift' })
      expect(shellToasts.value.at(-1)?.message).toContain('night-shift')
      expect(shellToasts.value.at(-1)?.message).toContain('assignment refused')
    }
    await act(async () => { finish() })
    expect(shown().art).toEqual(['ada', 'bo'])
  })

  it('keeps the form open when the name already denotes the current group', () => {
    const { view, row, save } = open()
    const dataTransfer = carry()
    fireEvent.dragStart(row('bo')!, { dataTransfer })
    fireEvent.drop(view.container.querySelector('[data-group-key="::new"]')!, { dataTransfer })
    const form = within(view.getByTestId('keeper-new-group'))
    fireEvent.input(form.getByRole('textbox'), { target: { value: 'Art' } })
    fireEvent.click(form.getByRole('button', { name: '만들기' }))
    expect(view.getByRole('alert')).toBeTruthy()
    expect(save).not.toHaveBeenCalled()
  })

  it('retries the assignment from the same new-group form without a second creation', async () => {
    const { view, shown, save, create, changed } = open()
    save.mockResolvedValueOnce(ok({ kind: 'group_not_found' as const, reason: 'missing' }))
      .mockResolvedValueOnce(ok({ kind: 'validation_failure' as const, reason: 'temporarily locked' }))
    const move = async (text: string) => {
      fireEvent.click(view.getByRole('button', { name: 'bo 그룹 옮기기' }))
      fireEvent.click(await view.findByRole('menuitem', { name: '새 그룹…' }))
      const form = within(view.getByTestId('keeper-new-group'))
      fireEvent.input(form.getByRole('textbox'), { target: { value: text } })
      fireEvent.click(form.getByRole('button', { name: '만들기' }))
    }
    await move('Night Shift')
    await waitFor(() => expect(changed).toHaveBeenCalledExactlyOnceWith({ kind: 'created', groupId: 'night-shift' }))
    expect(shown().art).toEqual(['ada', 'bo'])
    await move('night-shift')
    await waitFor(() => expect(changed).toHaveBeenLastCalledWith({ kind: 'updated', keeperName: 'bo', groupId: 'night-shift' }))
    expect(shown()['night-shift']).toEqual(['bo'])
    expect(create).toHaveBeenCalledExactlyOnceWith('night-shift')
    expect(save).toHaveBeenCalledTimes(3)
  })

  it('asks the name of a new group, and sends only a name that can be one', async () => {
    const { view, row, save } = open()
    const dataTransfer = carry()
    fireEvent.dragStart(row('di')!, { dataTransfer })
    const place = view.container.querySelector<HTMLElement>('[data-group-key="::new"]')!
    fireEvent.dragOver(place, { dataTransfer })
    fireEvent.drop(place, { dataTransfer })
    const form = within(view.getByTestId('keeper-new-group'))
    fireEvent.input(form.getByRole('textbox'), { target: { value: '야간 근무' } })
    fireEvent.click(form.getByRole('button', { name: '만들기' }))
    expect(form.getByRole('alert')).toBeTruthy()
    expect(save).not.toHaveBeenCalled()
    fireEvent.input(form.getByRole('textbox'), { target: { value: 'Night Shift' } })
    fireEvent.click(form.getByRole('button', { name: '만들기' }))
    await waitFor(() => expect(save).toHaveBeenCalledExactlyOnceWith('di', 'night-shift'))
    expect(view.queryByTestId('keeper-new-group')).toBeNull()
  })

  it('gives neither way to a person who does not manage the Keepers', () => {
    authSession.value = makeSignedInSession({ role: 'worker' })
    const { view, row } = open()
    expect(row('bo')!.draggable).toBe(false)
    expect(view.queryByRole('button', { name: 'bo 그룹 옮기기' })).toBeNull()
  })

  it("leaves a person's own Keeper where it is, for an Admin too", () => {
    const { view, row } = open(undefined, ['bo'])
    expect(row('bo')!.draggable).toBe(false)
    expect(view.queryByRole('button', { name: 'bo 그룹 옮기기' })).toBeNull()
    expect(row('cy')!.draggable).toBe(true)
  })

  it('opens the settings of a group from its heading, and closes them again', async () => {
    const asked: string[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      asked.push(decodeURIComponent(String(input)))
      return Response.json({}, { status: 404 })
    }))
    const { view } = open()
    fireEvent.click(view.getByRole('button', { name: 'ops 그룹 설정' }))
    const dialog = within(await view.findByRole('dialog', { name: 'ops 그룹 설정' }))
    await waitFor(() => expect(asked).toContain('/api/v1/config/schema?target=group:ops'))
    fireEvent.click(dialog.getByRole('button', { name: '닫기' }))
    expect(view.queryByRole('dialog')).toBeNull()
  })

  it('chooses with a click or by keys, and not with a press that can begin a drag', () => {
    const { row, onSelect } = open()
    act(() => row('ada')!.focus())
    fireEvent.pointerDown(row('cy')!)
    act(() => row('cy')!.focus())
    expect(onSelect).not.toHaveBeenCalled()
    fireEvent.click(row('cy')!)
    expect(onSelect).toHaveBeenLastCalledWith('cy')
    // The heading of the next group is on the way to its first Keeper.
    fireEvent.keyDown(row('cy')!, { key: 'ArrowDown' })
    fireEvent.keyDown(document.activeElement!, { key: 'ArrowDown' })
    expect(onSelect.mock.calls).toEqual([['cy'], ['di']])
  })

  it('closes a group on its heading, keeps the Keeper on display in sight, and searches closed groups too', () => {
    const { view, shown } = open()
    fireEvent.click(view.container.querySelector('.kp-roster-group')!)
    expect(shown()).toEqual({ art: ['ada'], ops: ['cy'], '그룹 없음': ['di'] })
    fireEvent.input(view.getByRole('searchbox'), { target: { value: 'bo' } })
    expect(shown()).toEqual({ art: ['bo'] })
  })
})
