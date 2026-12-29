import { describe, expect, it, vi } from 'vitest'
import { act, fireEvent, render, waitFor, within } from '@testing-library/react'
import { h } from '../../lib/html'
import { ok } from '../../lib/result'
import type { PatchbayCheckRun, PatchbaySnapshot } from '../../patchbay/patchbay-model'
import { PatchbayRack } from './patchbay-rack'
import type { PatchbayTransport } from '../../patchbay/patchbay-relay'
import {
  readKeeperIdentityConnections,
  useKeeperIdentityConnections,
  type IdentityConnection,
  type KeeperIdentityConnections,
} from '../keepers/keeper-identity-connections'
import type { Observed } from '../../core/resource-cache'
import {
  blankRackSnapshot,
  choosePatch,
  container,
  makeMockTransport,
  mountRack,
  mountWithSpareKeepers,
  patchSelect,
  q,
  setUpRack,
  startEditing,
  twoPatches,
} from './patchbay-rack.test-fixture'
import { makeFixtureSnapshot } from './patchbay-snapshot.test-fixture'

// The rack reads Keeper attachments only for a group that names a service. Both calls keep their real
// behaviour unless a test stands in a read.
vi.mock('../keepers/keeper-identity-connections', async (importOriginal) => {
  const actual = await importOriginal<typeof import('../keepers/keeper-identity-connections')>()
  return {
    ...actual,
    readKeeperIdentityConnections: vi.fn(actual.readKeeperIdentityConnections),
    useKeeperIdentityConnections: vi.fn(actual.useKeeperIdentityConnections),
  }
})

describe('groups on the rack', () => {
  setUpRack()

  const keeperMoves = (groupId: string) =>
    container.querySelector<HTMLSelectElement>(`[data-testid="pb-group-keepers-${groupId}"]`)
  const memberNames = (groupId: string) =>
    [...container.querySelectorAll(`[data-testid="pb-mod-group-${groupId}"] .pb-member-name`)].map((el) => el.textContent)
  const moveOptions = (groupId: string) =>
    [...keeperMoves(groupId)!.querySelectorAll('optgroup')].map((og) => [
      og.label,
      [...og.querySelectorAll('option')].map((o) => `${o.textContent?.trim()}${o.disabled ? ' [off]' : ''}`),
    ])
  const chooseMove = async (groupId: string, value: string) => {
    await act(async () => {
      fireEvent.change(keeperMoves(groupId)!, { target: { value } })
    })
  }

  describe('a group card with checks', () => {
    const live: PatchbayCheckRun = {
      id: 'run-live',
      check: 'page',
      keeper: 'b-1',
      task: 'task-7',
      runner: 'web-checker',
      artifacts: ['index.html'],
      startedAt: 1_700_000_000,
      timeoutSec: 600,
      status: { kind: 'running', stopRequestedBy: null },
    }
    const mountWithChecks = async (isAdmin: boolean, cancelCheckRun: PatchbayTransport['cancelCheckRun']) => {
      const base = makeFixtureSnapshot()
      const snapshot: PatchbaySnapshot = {
        ...base,
        groups: base.groups.map((g) => g.id === 'builders'
          ? {
              ...g,
              checks: [{
                name: 'page',
                runner: 'web-checker',
                harnessSha256: 'a'.repeat(64),
                timeoutSec: 600,
                argv: ['sh', 'harness/check.sh'],
                steps: ['render'],
              }],
              checkRuns: { kind: 'listing', runs: [live], unreadableRows: 0, endVerified: true },
            }
          : g),
      }
      await act(async () => {
        render(
          h(PatchbayRack, {
            isAdmin,
            canWrite: true,
            initialSnapshot: snapshot,
            transport: { ...makeMockTransport([]), cancelCheckRun },
          }),
          { container },
        )
      })
    }
    const stopButton = () => container.querySelector('[data-testid="pb-mod-group-builders"] [data-testid="pb-group-check-run-stop-run-live"]')

    it('shows the checks of a group that defines one, and lets the operator stop a running run while editing', async () => {
      const cancelCheckRun = vi.fn(async (_runId: string) => ok('stop_requested' as const))
      await mountWithChecks(true, cancelCheckRun)
      expect(container.querySelector('[data-testid="pb-mod-group-builders"] [data-testid="pb-group-check-page"]')).not.toBeNull()
      expect(container.querySelector('[data-testid="pb-mod-group-builders"] [data-testid="pb-group-check-run-run-live"]')).not.toBeNull()
      // A group that defines no check and has no run on record shows no checks.
      expect(container.querySelector('[data-testid="pb-mod-group-reviewers"] [data-testid="pb-group-checks"]')).toBeNull()
      // Stopping a run is a 편집 step, like moving members.
      expect(stopButton()).toBeNull()
      await startEditing(container, 'all')
      await act(async () => {
        fireEvent.click(stopButton()!)
      })
      expect(cancelCheckRun).toHaveBeenCalledWith('run-live')
    })

    it('offers no stop to a reader who is not the operator', async () => {
      const cancelCheckRun = vi.fn(async (_runId: string) => ok('stop_requested' as const))
      await mountWithChecks(false, cancelCheckRun)
      await startEditing(container, 'all')
      expect(container.querySelector('[data-testid="pb-mod-group-builders"] [data-testid="pb-group-check-run-run-live"]')).not.toBeNull()
      expect(stopButton()).toBeNull()
    })
  })

  it('lists who can join a group and who can leave it, and says why a Keeper cannot join', async () => {
    await mountWithSpareKeepers(makeMockTransport([]))
    expect(moveOptions('builders')).toEqual([
      ['이 그룹에 넣기', [
        'acct · 설정 파일이 없어 그룹에 넣을 수 없음 [off]',
        'r-1 (지금 reviewers)',
        'r-2 (지금 reviewers)',
        'spare',
      ]],
      ['이 그룹에서 빼기', ['b-1', 'b-2']],
    ])
    // No group names a service, so the rack does not ask which Keepers hold one.
    expect(vi.mocked(useKeeperIdentityConnections)).toHaveBeenLastCalledWith(false)
  })

  it('says which members lack a service the group names, and offers the Keepers that hold it first', async () => {
    const on = (providerId: string): IdentityConnection => ({ providerId, providerLabel: providerId, state: { kind: 'on' } })
    const off = (providerId: string): IdentityConnection => ({ providerId, providerLabel: providerId, state: { kind: 'off' } })
    // `acct` is not in the read, so whether it holds the service is not known.
    const read: Observed<KeeperIdentityConnections> = {
      kind: 'value',
      stale: false,
      updatedAt: 0,
      data: {
        byKeeper: new Map([
          ['b-1', [on('cloudflare')]],
          ['b-2', [off('cloudflare')]],
          ['r-1', []],
          ['r-2', [on('cloudflare'), on('github')]],
          ['spare', [on('cloudflare')]],
        ]),
      },
    }
    const reading = vi.mocked(readKeeperIdentityConnections)
    const realRead = reading.getMockImplementation()
    reading.mockImplementation(() => read)
    try {
      await mountWithSpareKeepers(makeMockTransport([]), { buildersRequire: ['cloudflare'] })
      expect(vi.mocked(useKeeperIdentityConnections)).toHaveBeenLastCalledWith(true)

      const noteOf = (member: string) =>
        container.querySelector(`[data-testid="pb-member-qualification-builders:${member}"]`)
      expect(noteOf('b-1')).toBeNull()
      expect(noteOf('b-2')?.textContent).toBe('자격 모자람 · cloudflare(꺼짐)')
      // The note is read with the chip it belongs to.
      const chip = container.querySelector('[data-testid="pb-member-builders:b-2"]')!
      expect(chip.getAttribute('aria-describedby')).toBe(noteOf('b-2')?.id)
      expect(container.querySelector('[data-testid="pb-member-builders:b-1"]')?.hasAttribute('aria-describedby')).toBe(false)
      // A group that names nothing writes nothing beside its members.
      expect(container.querySelector('[data-testid^="pb-member-qualification-reviewers:"]')).toBeNull()

      // Holders first, then the one not read, then the one short of the service. Each can still be picked.
      expect(moveOptions('builders')).toEqual([
        ['이 그룹에 넣기', [
          'r-2 (지금 reviewers)',
          'spare',
          'acct · 설정 파일이 없어 그룹에 넣을 수 없음 [off]',
          'r-1 (지금 reviewers) · 자격 모자람 · cloudflare',
        ]],
        ['이 그룹에서 빼기', ['b-1', 'b-2']],
      ])
    } finally {
      if (realRead !== undefined) reading.mockImplementation(realRead)
    }
  })

  it('puts a Keeper in a group, moves one from another group, and takes one out', async () => {
    const assigned: Array<{ keeperName: string; groupId: string | null }> = []
    await mountWithSpareKeepers(makeMockTransport([], assigned))

    await chooseMove('builders', 'join:spare')
    await waitFor(() => {
      expect(memberNames('builders')).toEqual(['b-1', 'b-2', 'spare'])
    })
    // A Keeper is in one group: joining here leaves the other.
    await chooseMove('builders', 'join:r-1')
    await waitFor(() => {
      expect(memberNames('builders')).toEqual(['b-1', 'b-2', 'spare', 'r-1'])
    })
    expect(memberNames('reviewers')).toEqual(['r-2'])

    await chooseMove('builders', 'leave:b-1')
    await waitFor(() => {
      expect(memberNames('builders')).toEqual(['b-2', 'spare', 'r-1'])
    })
    expect(assigned).toEqual([
      { keeperName: 'spare', groupId: 'builders' },
      { keeperName: 'r-1', groupId: 'builders' },
      { keeperName: 'b-1', groupId: null },
    ])
    // The list is an action menu: it shows no choice as taken.
    expect(keeperMoves('builders')!.value).toBe('')
  })

  it('leaves the group as it is when the server refuses the move, and does not send a blocked one', async () => {
    const base = makeMockTransport([])
    const setKeeperGroup = vi.fn(async () =>
      ok({ kind: 'keeper_not_found' as const, reason: 'Keeper를 찾을 수 없습니다: spare' }))
    await mountWithSpareKeepers({ ...base, setKeeperGroup })

    await chooseMove('builders', 'join:spare')
    await waitFor(() => {
      expect(container.querySelector('[data-testid="patchbay-error"]')?.textContent).toContain('spare')
    })
    expect(memberNames('builders')).toEqual(['b-1', 'b-2'])

    await chooseMove('builders', 'join:acct')
    expect(setKeeperGroup).toHaveBeenCalledTimes(1)
  })

  it('offers the member list to admins only, and not on a preset preview', async () => {
    await mountWithSpareKeepers(makeMockTransport([]), { isAdmin: false })
    expect(keeperMoves('builders')).toBeNull()

    await act(async () => {
      render(null, { container })
    })
    // `app-builders` is stored, and the preset below previews a group with the same id.
    await mountWithSpareKeepers(makeMockTransport([]), {
      moreGroups: [{
        id: 'app-builders',
        name: 'App Builders Live',
        description: '',
        instructions: '',
        goals: [],
        members: [],
        requiredIdentities: [],
        outJacks: [],
        checks: [],
        checkRuns: null,
      }],
    })
    // No cable reaches app-builders: its card is drawn because the rack is in 편집.
    expect(keeperMoves('builders')).not.toBeNull()
    expect(keeperMoves('app-builders')).not.toBeNull()
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-menu-btn"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-preset-it-studio"]') as HTMLButtonElement)
    })
    // The preview is a sandbox: even the card of the stored group takes no members there.
    expect(container.querySelector('[data-testid="pb-mod-group-app-builders"]')).not.toBeNull()
    expect(container.querySelector('[data-testid^="pb-group-keepers-"]')).toBeNull()

    // The role sheet of the preset does not let a Keeper without a profile be picked either.
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-apply"]') as HTMLButtonElement)
    })
    const blockedPick = container.querySelector<HTMLInputElement>('[data-testid="pb-preset-seat-app-builders-acct"]')
    const openPick = container.querySelector<HTMLInputElement>('[data-testid="pb-preset-seat-app-builders-spare"]')
    expect(blockedPick?.disabled).toBe(true)
    expect(blockedPick?.closest('label')?.textContent).toContain('설정 파일이 없어')
    expect(openPick?.disabled).toBe(false)
  })

  it('keeps a held menu Enter from submitting the group it refocused', async () => {
    const transport = makeMockTransport([])
    await mountRack(blankRackSnapshot(), { transport })
    const openGroup = async () => {
      await act(async () => { fireEvent.click(q('pb-add-menu-btn')!) })
      await act(async () => { fireEvent.click(q('pb-add-group')!) })
    }
    await openGroup()
    const field = within(q('pb-group-form')!).getByLabelText('그룹 ID')
    await act(async () => { fireEvent.input(field, { target: { value: 'release-team' } }) })
    await openGroup()
    expect(document.activeElement).toBe(field)
    // A browser submits the form by default on Enter. The DOM fixture only
    // dispatches the keydown, so check which events retain their default.
    expect(fireEvent.keyDown(field, { key: 'Enter', repeat: true })).toBe(false)
    expect(fireEvent.keyDown(field, { key: 'Enter', repeat: true, isComposing: true })).toBe(true)
    expect(transport.saveGroup).not.toHaveBeenCalled()
    expect(fireEvent.keyDown(field, { key: 'Enter' })).toBe(true)
    await act(async () => { fireEvent.submit(q('pb-group-form')!) })
    expect(vi.mocked(transport.saveGroup).mock.calls.map(([row]) => [row.id, row.createOnly]))
      .toEqual([['release-team', true]])
  })

  it('dismisses only the menu while Escape is held over a group draft', async () => {
    await mountRack(blankRackSnapshot())
    const add = q('pb-add-menu-btn')!
    await act(async () => { fireEvent.click(add) })
    await act(async () => { fireEvent.click(q('pb-add-group')!) })
    const field = within(q('pb-group-form')!).getByLabelText('그룹 이름')
    await act(async () => { fireEvent.input(field, { target: { value: 'release team' } }) })
    await act(async () => { fireEvent.click(add) })
    await act(async () => { fireEvent.keyDown(q('pb-add-group')!, { key: 'Escape' }) })
    expect(q('pb-add-group')).toBeNull()
    await act(async () => { fireEvent.keyDown(add, { key: 'Escape', repeat: true }) })
    expect(q('pb-group-form')?.contains(field)).toBe(true)
    expect((field as HTMLInputElement).value).toBe('release team')
    await act(async () => { fireEvent.keyDown(add, { key: 'Escape' }) })
    expect(q('pb-group-form')).toBeNull()
  })

  it('protects typed group fields and releases that form on loss of admin access', async () => {
    const input = twoPatches()
    const transport = makeMockTransport([])
    await mountRack(input, { transport })
    await act(async () => { fireEvent.click(q('pb-add-menu-btn')!) })
    await act(async () => { fireEvent.click(q('pb-add-group')!) })
    const controls = () => within(q('pb-group-form')!).getAllByRole('textbox') as HTMLInputElement[]
    await act(async () => { fireEvent.input(controls()[1]!, { target: { value: 'release team' } }) })
    await choosePatch('triage')
    expect(controls()[1]!.value).toBe('release team')
    expect(document.activeElement).toBe(controls()[0])
    expect(patchSelect().value).toBe('blank-rack')
    await mountRack(input, { transport, isAdmin: false })
    expect(q('pb-group-form')).toBeNull()
    await choosePatch('triage')
    expect(patchSelect().value).toBe('triage')
    await mountRack(input, { transport, isAdmin: true })
    expect(q('pb-group-form')).toBeNull()
  })

  it.each(['view', 'delete', 'delete in flight'] as const)(
    'resumes a group draft after the rack closes the form on %s',
    async (path) => {
      let release!: () => void
      const held = new Promise<void>((resolve) => { release = resolve })
      const base = makeMockTransport([])
      const transport: PatchbayTransport = {
        ...base,
        deletePatch: async (...args) => { await held; return base.deletePatch(...args) },
      }
      await mountRack(twoPatches(), { transport })
      const click = async (id: string) => { await act(async () => { fireEvent.click(q(id)!) }) }
      const open = async () => {
        await click('pb-add-menu-btn')
        await click('pb-add-group')
      }
      const remove = async () => {
        await click('patchbay-delete-btn')
        await click('patchbay-delete-btn')
      }
      const values = ['qa-team', 'QA', 'review-1, review-2']
      const fields = () => within(q('pb-group-form')!).getAllByRole('textbox') as HTMLInputElement[]
      if (path === 'delete in flight') await remove()
      await open()
      for (const [index, value] of values.entries()) {
        await act(async () => { fireEvent.input(fields()[index]!, { target: { value } }) })
      }
      if (path === 'view') {
        await click('pb-mode-toggle')
      } else {
        if (path === 'delete') await remove()
        await act(async () => { release() })
        expect(patchSelect().value).toBe('triage')
      }
      expect(q('pb-group-form')).toBeNull()
      await startEditing(container)
      await click('pb-add-menu-btn')
      expect(q('pb-add-group')!.textContent).toContain('그룹 초안 계속')
      await click('pb-add-group')
      expect(fields().map((field) => field.value)).toEqual(values)
      await act(async () => { fireEvent.click(within(q('pb-group-form')!).getByText('취소')) })
      await open()
      expect(fields().map((field) => field.value)).toEqual(['', '', ''])
    },
  )

  it('drops a hidden group draft when admin access is lost', async () => {
    const input = twoPatches()
    const transport = makeMockTransport([])
    await mountRack(input, { transport })
    await act(async () => { fireEvent.click(q('pb-add-menu-btn')!) })
    await act(async () => { fireEvent.click(q('pb-add-group')!) })
    const field = () => within(q('pb-group-form')!).getByLabelText('그룹 ID') as HTMLInputElement
    await act(async () => { fireEvent.input(field(), { target: { value: 'qa-team' } }) })
    await act(async () => { fireEvent.click(q('pb-mode-toggle')!) })
    await mountRack(input, { transport, isAdmin: false })
    await mountRack(input, { transport, isAdmin: true })
    await startEditing(container)
    await act(async () => { fireEvent.click(q('pb-add-menu-btn')!) })
    expect(q('pb-add-group')!.textContent).toContain('새 그룹')
    await act(async () => { fireEvent.click(q('pb-add-group')!) })
    expect(field().value).toBe('')
  })

  it.each([false, true])('matches a group save to the hidden group draft (edited %s)', async (edited) => {
    let release!: () => void
    const held = new Promise<void>((resolve) => { release = resolve })
    const base = makeMockTransport([])
    const transport: PatchbayTransport = {
      ...base,
      saveGroup: async (row) => { await held; return base.saveGroup(row) },
    }
    await mountRack(twoPatches(), { transport })
    const click = async (id: string) => { await act(async () => { fireEvent.click(q(id)!) }) }
    await click('pb-add-menu-btn')
    await click('pb-add-group')
    const field = () => within(q('pb-group-form')!).getByLabelText('그룹 ID') as HTMLInputElement
    await act(async () => { fireEvent.input(field(), { target: { value: 'qa-team' } }) })
    await act(async () => { fireEvent.submit(q('pb-group-form')!) })
    if (edited) await act(async () => { fireEvent.input(field(), { target: { value: 'release-team' } }) })
    await click('pb-mode-toggle')
    expect(q('pb-group-form')).toBeNull()
    await act(async () => { release() })
    await startEditing(container)
    await click('pb-add-menu-btn')
    await click('pb-add-group')
    expect(field().value).toBe(edited ? 'release-team' : '')
    expect(vi.mocked(base.saveGroup).mock.calls.map(([row]) => row.id)).toEqual(['qa-team'])
  })

  it('acknowledges the submitted group without erasing new input in the form', async () => {
    let release!: () => void
    const held = new Promise<void>((resolve) => { release = resolve })
    const base = makeMockTransport([])
    const transport: PatchbayTransport = {
      ...base,
      saveGroup: async (row) => { await held; return base.saveGroup(row) },
    }
    await mountRack(twoPatches(), { transport })
    await act(async () => { fireEvent.click(q('pb-add-menu-btn')!) })
    await act(async () => { fireEvent.click(q('pb-add-group')!) })
    const field = (label: string) => within(q('pb-group-form')!).getByLabelText(label) as HTMLInputElement
    await act(async () => { fireEvent.input(field('그룹 ID'), { target: { value: 'delivery-team' } }) })
    await act(async () => { fireEvent.submit(q('pb-group-form')!) })
    await act(async () => { fireEvent.input(field('그룹 이름'), { target: { value: 'new name' } }) })
    await act(async () => { release() })
    expect(field('그룹 이름').value).toBe('new name')
    expect(field('그룹 ID').value).toBe('delivery-team')
    vi.mocked(base.saveGroup).mockResolvedValueOnce(ok({
      kind: 'validation_failure', reason: 'Group delivery-team already exists',
    }))
    await act(async () => { fireEvent.submit(q('pb-group-form')!) })
    expect(field('그룹 이름').value).toBe('new name')
    await act(async () => { fireEvent.input(field('그룹 ID'), { target: { value: 'delivery-team-2' } }) })
    await act(async () => { fireEvent.submit(q('pb-group-form')!) })
    expect(q('pb-group-form')).toBeNull()
    expect(vi.mocked(base.saveGroup).mock.calls.map(([row]) => [row.id, row.name, row.createOnly])).toEqual([
      ['delivery-team', 'delivery-team', true],
      ['delivery-team', 'new name', true],
      ['delivery-team-2', 'new name', true],
    ])
  })
})
