import { parse as parseToml } from 'smol-toml'
import { describe, expect, it, vi } from 'vitest'
import { act, fireEvent, render, within } from '@testing-library/react'
import { h } from '../../lib/html'
import { ok } from '../../lib/result'
import type { PatchbaySnapshot } from '../../patchbay/patchbay-model'
import { PatchbayRack } from './patchbay-rack'
import { findPatchbayPreset, shippedPresetTemplates } from './patchbay-server-presets.test-fixture'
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
  cableCount,
  connectByDrag,
  container,
  leaveRack,
  makeMockTransport,
  mountListening,
  mountRack,
  mountWithSpareKeepers,
  patchbayChanged,
  patchSelect,
  q,
  saveButton,
  setUpRack,
  toggleSeat,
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

describe('the preset sheet of the rack', () => {
  setUpRack()

  it('binds both visual review routes to one chosen Goal before allowing any writes', async () => {
    const saved: { id: string; toml: string }[] = []
    const transport = makeMockTransport(saved)
    const initialSnapshot = blankRackSnapshot()
    const rack = (ids: string[]) => h(PatchbayRack, {
      isAdmin: true, canWrite: true, initialSnapshot, transport,
      goals: ids.map(id => ({ id, title: '화면 검수', phase: 'Executing' as const })),
    })
    const root = render(rack(['scope-one', 'scope-two']), { container })
    for (const id of ['pb-preset-menu-btn', 'pb-preset-preset-visual-review', 'pb-preset-apply']) {
      await act(async () => { fireEvent.click(q(id)!) })
    }
    const chooser = () => within(container).getByRole('combobox', { name: '목표 · visual-review' })
    const submit = () => q('pb-preset-sheet-submit') as HTMLButtonElement
    expect(submit().disabled).toBe(true)
    await act(async () => { fireEvent.change(chooser(), { target: { value: 'scope-two' } }) })
    expect(submit().disabled).toBe(false)
    await act(async () => { root.rerender(rack(['scope-one'])) })
    expect(submit().disabled).toBe(true)
    expect(transport.saveGroup).not.toHaveBeenCalled()
    expect(transport.setKeeperGroup).not.toHaveBeenCalled()
    expect(saved).toEqual([])
    await act(async () => { fireEvent.change(chooser(), { target: { value: 'scope-one' } }) })
    await act(async () => { fireEvent.click(submit()) })
    expect(saved).toHaveLength(1)
    const written = parseToml(saved[0]!.toml)
    expect(written.patch).toMatchObject({ enabled: false, operator_authority: false })
    expect(written.cables).toMatchObject([
      { from: 'domain:tasks.out.task_created', when: 'goal:scope-one', exclude_actor: true },
      { from: 'group:visual-reviewers.out.verdict_approved', when: 'goal:scope-one', exclude_actor: false },
    ])
  })

  it('lists the Keepers a preset step can seat by the services its group asks for, without picking any', async () => {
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
          ['r-2', [on('cloudflare')]],
          ['spare', [on('cloudflare')]],
        ]),
      },
    }
    const reading = vi.mocked(readKeeperIdentityConnections)
    const realRead = reading.getMockImplementation()
    reading.mockImplementation(() => read)
    try {
      // The stored `app-builders` is used as it is, so its step asks for what the stored group names.
      await mountWithSpareKeepers(makeMockTransport([]), {
        moreGroups: [{
          id: 'app-builders',
          name: 'App Builders Live',
          description: '',
          instructions: '',
          goals: [],
          members: [],
          requiredIdentities: ['cloudflare'],
          outJacks: [],
          checks: [],
          checkRuns: null,
        }],
      })
      for (const id of ['pb-preset-menu-btn', 'pb-preset-preset-it-studio', 'pb-preset-apply']) {
        await act(async () => {
          fireEvent.click(container.querySelector<HTMLElement>(`[data-testid="${id}"]`)!)
        })
      }
      const seats = () => [...container.querySelectorAll<HTMLInputElement>('.pb-sheet-seats input[type="checkbox"]')]
      const prefix = 'pb-preset-seat-app-builders-'
      // Holders first and, among them, the Keeper in no group; then the short ones. `acct` has no profile, so
      // it cannot be seated and comes last.
      expect(seats().map((seat) => seat.dataset.testid!.slice(prefix.length)))
        .toEqual(['spare', 'b-1', 'r-2', 'b-2', 'r-1', 'acct'])
      expect(seats().every((seat) => !seat.checked)).toBe(true)
      const label = (name: string) =>
        container.querySelector(`[data-testid="${prefix}${name}"]`)!.closest('label')!.textContent
      expect(label('b-2')).toContain('자격 모자람 · cloudflare(꺼짐)')
      expect(label('b-2')).toContain('지금 · builders')
      expect(label('acct')).toContain('자격 읽지 못함')
      // A group that names nothing orders by who is free and writes no qualification note.
      await act(async () => {
        fireEvent.click(container.querySelector<HTMLElement>('[data-testid="pb-preset-step-code-review"]')!)
      })
      expect(seats().map((seat) => seat.dataset.testid!.slice('pb-preset-seat-code-review-'.length)))
        .toEqual(['spare', 'b-1', 'b-2', 'r-1', 'r-2', 'acct'])
      // Checking a Keeper leaves the rows where they are.
      await act(async () => {
        fireEvent.click(container.querySelector<HTMLElement>('[data-testid="pb-preset-seat-code-review-r-1"]')!)
      })
      expect(seats().map((seat) => seat.dataset.testid!.slice('pb-preset-seat-code-review-'.length)))
        .toEqual(['spare', 'b-1', 'b-2', 'r-1', 'r-2', 'acct'])
      expect(container.querySelector('.pb-sheet-seats')!.textContent).not.toContain('자격')
    } finally {
      if (realRead !== undefined) reading.mockImplementation(realRead)
    }
  })

  it('keeps keyboard focus in the preset sheet and closes one layer at a time', async () => {
    await mountRack(makeFixtureSnapshot())
    const click = async (name: string) => {
      await act(async () => { fireEvent.click(q(name)!) })
    }
    await click('pb-preset-menu-btn')
    await click('pb-preset-preset-it-studio')
    const apply = q('pb-preset-apply')!
    apply.focus()
    await click('pb-preset-apply')
    const sheet = q('pb-preset-sheet')!
    expect(sheet.contains(document.activeElement)).toBe(true)
    const first = within(sheet).getByRole('button', { name: '닫기' })
    const last = q('pb-preset-sheet-submit')!
    first.focus()
    fireEvent.keyDown(first, { key: 'Tab', shiftKey: true })
    expect(document.activeElement).toBe(last)
    fireEvent.keyDown(last, { key: 'Tab' })
    expect(document.activeElement).toBe(first)
    for (const marks of [{ repeat: true }, { isComposing: true }, { keyCode: 229 }]) {
      await act(async () => { fireEvent.keyDown(first, { key: 'Escape', ...marks }) })
      expect(q('pb-preset-sheet')).toBe(sheet)
    }
    await act(async () => { fireEvent.keyDown(first, { key: 'Escape' }) })
    expect(q('pb-preset-sheet')).toBeNull()
    expect(document.activeElement).toBe(apply)
    expect(fireEvent.keyDown(apply, { key: 'Enter', repeat: true })).toBe(false)
    expect(fireEvent.keyDown(apply, { key: 'Enter' })).toBe(true)
    await act(async () => { fireEvent.keyDown(apply, { key: 'Escape', repeat: true }) })
    expect(q('pb-preset-apply')).toBe(apply)
    await act(async () => { fireEvent.keyDown(apply, { key: 'Escape' }) })
    expect(q('pb-preset-apply')).toBeNull()
  })

  it.each(['read first', 'save first'])('holds a preset across a delayed refresh (%s)', async (order) => {
    const snapshot = makeFixtureSnapshot()
    let finish!: () => void
    const pending = new Promise<void>(resolve => { finish = resolve })
    let releaseRead!: () => void
    const staleRead = new Promise<void>(resolve => { releaseRead = resolve })
    let settled = false
    const transport: PatchbayTransport = {
      ...makeMockTransport([]),
      loadSnapshot: vi.fn(async () => {
        if (settled) return ok(snapshot)
        await staleRead
        return ok({ ...snapshot, templates: [] })
      }),
      savePatch: async () => {
        await pending
        settled = true
        return ok({ kind: 'storage_failure', reason: 'disk_full' })
      },
    }
    const rack = (refreshToken: number) => h(PatchbayRack, {
      initialSnapshot: snapshot, canWrite: true, isAdmin: false, transport, refreshToken,
    })
    const { rerender } = render(rack(0), { container })
    for (const id of ['pb-preset-menu-btn', 'pb-preset-preset-it-studio', 'pb-preset-apply', 'pb-preset-sheet-submit']) {
      await act(async () => { fireEvent.click(q(id)!) })
    }
    const sheet = q('pb-preset-sheet')!
    await act(async () => { rerender(rack(1)) })
    if (order === 'read first') await act(async () => { releaseRead() })
    expect(sheet.isConnected).toBe(true)
    await act(async () => { finish() })
    if (order === 'save first') await act(async () => { releaseRead() })
    expect(sheet.contains(q('pb-preset-sheet-error'))).toBe(true)
    expect(transport.loadSnapshot).toHaveBeenCalledTimes(2)
  })

  it.each(['', 'stored role'])('keeps the reused group role %j across preview and apply', async (description) => {
    const base = makeFixtureSnapshot()
    const stored = { ...base.groups[0]!, id: 'app-builders', name: 'Local builders', description, instructions: '' }
    const transport = makeMockTransport([])
    await mountRack({ ...base, groups: [...base.groups, stored] }, { transport })
    for (const id of ['pb-preset-menu-btn', 'pb-preset-preset-it-studio']) {
      await act(async () => { fireEvent.click(q(id)!) })
    }
    const role = q('pb-mod-group-app-builders')!.querySelector('.pb-role-sub')
    expect.soft(role?.textContent ?? '').toBe(description)
    expect.soft(role?.getAttribute('title') ?? '').toBe(description)
    await act(async () => { fireEvent.click(q('pb-preset-apply')!) })
    const row = within(q('pb-preset-sheet')!).getByText('기존 그룹 사용').closest('li')!
    expect.soft(row.querySelector('.pb-sheet-role-desc')!.textContent).toBe(description)
    await act(async () => { fireEvent.click(q('pb-preset-sheet-submit')!) })
    expect(transport.saveGroup).not.toHaveBeenCalledWith(expect.objectContaining({ id: stored.id }))
    expect(transport.saveGroup).toHaveBeenCalledTimes(2)
    expect(transport.savePatch).toHaveBeenCalledTimes(1)
  })

  it('does not repeat an accepted move on retry after an external group change', async () => {
    const first = makeFixtureSnapshot()
    const next = { current: first }
    const { transport, send } = await mountListening(first, next)
    vi.mocked(transport.savePatch).mockResolvedValueOnce(ok({ kind: 'storage_failure', reason: 'disk_full' }))
    for (const id of ['pb-preset-menu-btn', 'pb-preset-preset-it-studio', 'pb-preset-apply']) {
      await act(async () => { fireEvent.click(q(id)!) })
    }
    await toggleSeat(container, 'code-review', 'b-1')
    const apply = async () => {
      await act(async () => { fireEvent.click(q('pb-preset-sheet-submit')!) })
    }
    await apply()
    expect(q('pb-preset-sheet-error')).not.toBeNull()
    expect(transport.setKeeperGroup).toHaveBeenCalledTimes(1)
    // Another administrator moved b-1 back to builders before the retry.
    await send(patchbayChanged())
    expect(q('pb-preset-sheet-skip')).toBeNull()
    await apply()
    expect(transport.savePatch).toHaveBeenCalledTimes(2)
    expect(transport.setKeeperGroup).toHaveBeenCalledTimes(1)
  })

  it.each([
    ['app-builders', 'invalid_toml', 'pb-preset-sheet-submit'],
    ['app-builders', 'io_error', 'pb-preset-sheet-skip'],
    ['groups', 'dir_error', 'pb-preset-sheet-skip'],
  ])('does not replace an unread preset group (%s, %s) via %s', async (idOrFile, reason, action) => {
    const transport = makeMockTransport([])
    await mountRack({
      ...makeFixtureSnapshot(),
      refusedGroups: [{ idOrFile, reason, detail: 'unreadable' }],
    }, { transport })
    for (const id of ['pb-preset-menu-btn', 'pb-preset-preset-it-studio', 'pb-preset-apply']) {
      await act(async () => { fireEvent.click(q(id)!) })
    }
    await toggleSeat(container, 'code-review', 'b-1')
    await act(async () => { fireEvent.click(q(action)!) })
    expect(transport.saveGroup).not.toHaveBeenCalled()
    expect(transport.setKeeperGroup).not.toHaveBeenCalled()
    expect(transport.savePatch).not.toHaveBeenCalled()
    expect(within(q('pb-preset-sheet')!).getByRole('alert')).toBeTruthy()
  })

  it('can still apply a preset when an unrelated group is unreadable', async () => {
    const transport = makeMockTransport([])
    await mountRack({
      ...makeFixtureSnapshot(),
      refusedGroups: [{ idOrFile: 'unrelated', reason: 'invalid_toml', detail: null }],
    }, { transport })
    for (const id of ['pb-preset-menu-btn', 'pb-preset-preset-it-studio', 'pb-preset-apply', 'pb-preset-sheet-submit']) {
      await act(async () => { fireEvent.click(q(id)!) })
    }
    expect(transport.saveGroup).toHaveBeenCalledWith(expect.objectContaining({ id: 'app-builders' }))
    expect(transport.savePatch).toHaveBeenCalledTimes(1)
  })

  it('rechecks group availability after the assignment sheet opens', async () => {
    const first = makeFixtureSnapshot()
    const next: { current: PatchbaySnapshot } = {
      current: { ...first, refusedGroups: [{ idOrFile: 'code-review', reason: 'io_error', detail: null }] },
    }
    const { send, transport } = await mountListening(first, next)
    for (const id of ['pb-preset-menu-btn', 'pb-preset-preset-it-studio', 'pb-preset-apply']) {
      await act(async () => { fireEvent.click(q(id)!) })
    }
    await send(patchbayChanged())
    const apply = async () => {
      await act(async () => { fireEvent.click(q('pb-preset-sheet-submit')!) })
    }
    await apply()
    expect(transport.saveGroup).not.toHaveBeenCalled()
    next.current = { ...first, groups: [...first.groups, { ...first.groups[0]!, id: 'code-review', members: [] }] }
    await send(patchbayChanged())
    await apply()
    expect(transport.saveGroup).not.toHaveBeenCalledWith(expect.objectContaining({ id: 'code-review' }))
    expect(transport.savePatch).toHaveBeenCalledTimes(1)
  })

  it('blocks a stale role assignment after its Keeper loses the profile', async () => {
    const first = { ...makeFixtureSnapshot(), configuredKeeperNames: ['b-1', 'r-1'] }
    const next = { current: { ...first, configuredKeeperNames: ['r-1'] } }
    const { transport, send } = await mountListening(first, next)
    for (const id of ['pb-preset-menu-btn', 'pb-preset-preset-it-studio', 'pb-preset-apply']) {
      await act(async () => { fireEvent.click(q(id)!) })
    }
    await toggleSeat(container, 'code-review', 'b-1')
    const field = q('pb-preset-seat-code-review-b-1') as HTMLInputElement
    expect(field.checked).toBe(true)
    await send(patchbayChanged())
    const submit = q('pb-preset-sheet-submit') as HTMLButtonElement
    expect(submit.disabled).toBe(true)
    expect(field.disabled).toBe(true)
    const warning = within(q('pb-preset-sheet')!).getByRole('alert')
    expect(within(warning).queryByRole('button')).toBeNull()
    await act(async () => {
      fireEvent.click(within(warning.parentElement!).getByRole('button', { name: '해당 선택 지우기' }))
    })
    expect(submit.disabled).toBe(false)
    await act(async () => { fireEvent.click(submit) })
    expect(transport.setKeeperGroup).not.toHaveBeenCalled()
    expect(transport.savePatch).toHaveBeenCalledTimes(1)
  })

  it('explains an empty assignment list and applies the preset without moving anyone', async () => {
    const transport = makeMockTransport([])
    await mountRack({ ...makeFixtureSnapshot(), groups: [], configuredKeeperNames: [], unresolvedKeepers: [] }, { transport })
    for (const id of ['pb-preset-menu-btn', 'pb-preset-preset-it-studio', 'pb-preset-apply']) {
      await act(async () => { fireEvent.click(q(id)!) })
    }
    const sheet = within(q('pb-preset-sheet')!)
    expect(sheet.getByRole('status').textContent).toContain('배정할 Keeper')
    expect(sheet.queryByRole('searchbox')).toBeNull()
    expect(q('pb-preset-sheet-skip')).toBeNull()
    await act(async () => { fireEvent.click(q('pb-preset-sheet-submit')!) })
    expect(transport.setKeeperGroup).not.toHaveBeenCalled()
    expect(transport.savePatch).toHaveBeenCalledTimes(1)
  })

  it('clears the Keeper search before dismissing the sheet from a filtered seat', async () => {
    const transport = makeMockTransport([])
    await mountRack(makeFixtureSnapshot(), { transport })
    for (const id of ['pb-preset-menu-btn', 'pb-preset-preset-it-studio', 'pb-preset-apply']) {
      await act(async () => { fireEvent.click(q(id)!) })
    }
    const sheet = q('pb-preset-sheet')!
    const search = within(sheet).getByRole('searchbox') as HTMLInputElement
    await act(async () => { fireEvent.input(search, { target: { value: 'b-1' } }) })
    const seat = q('pb-preset-seat-app-builders-b-1') as HTMLInputElement
    seat.focus()
    await act(async () => { fireEvent.click(seat) })
    expect(seat.checked).toBe(true)
    expect(q('pb-preset-seat-app-builders-b-2')).toBeNull()
    await act(async () => { fireEvent.keyDown(seat, { key: 'Escape' }) })
    expect(sheet.isConnected).toBe(true)
    expect(search.value).toBe('')
    expect(document.activeElement).toBe(search)
    expect(q('pb-preset-seat-app-builders-b-2')).not.toBeNull()
    expect(seat.checked).toBe(true)
    await act(async () => { fireEvent.keyDown(search, { key: 'Escape', repeat: true }) })
    expect(sheet.isConnected).toBe(true)
    await act(async () => { fireEvent.click(q('pb-preset-sheet-submit')!) })
    expect(transport.setKeeperGroup).toHaveBeenCalledTimes(1)
  })

  it('keeps the entered query on a repeated escape and stops a held Enter skipping steps', async () => {
    await mountRack(makeFixtureSnapshot())
    for (const id of ['pb-preset-menu-btn', 'pb-preset-preset-it-studio', 'pb-preset-apply']) {
      await act(async () => { fireEvent.click(q(id)!) })
    }
    const sheet = q('pb-preset-sheet')!
    const next = q('pb-preset-step-next')!
    next.focus()
    await act(async () => { fireEvent.click(next) })
    expect(q('pb-preset-step-code-review')!.getAttribute('aria-current')).toBe('step')
    const held = fireEvent.keyDown(next, { key: 'Enter', repeat: true })
    expect.soft(held).toBe(false)
    const search = within(sheet).getByRole('searchbox') as HTMLInputElement
    search.focus()
    await act(async () => { fireEvent.input(search, { target: { value: 'b-1' } }) })
    await act(async () => { fireEvent.keyDown(search, { key: 'Escape', repeat: true }) })
    expect(search.value).toBe('b-1')
    expect(sheet.isConnected).toBe(true)
  })

  it('seats Keepers group by group and separates applying a patch from moving people', async () => {
    const saved: Array<{ id: string; toml: string }> = []
    const transport = makeMockTransport(saved)
    await mountRack(makeFixtureSnapshot(), { transport })
    for (const id of ['pb-preset-menu-btn', 'pb-preset-preset-it-studio', 'pb-preset-apply']) {
      await act(async () => { fireEvent.click(q(id)!) })
    }
    const sheet = q('pb-preset-sheet')!
    expect(q('pb-preset-sheet-skip')).toBeNull()
    // The steps are the template's groups in its order, and the first one is open.
    expect([...sheet.querySelectorAll('.pb-sheet-step')].map((step) => step.getAttribute('data-testid')))
      .toEqual(['pb-preset-step-app-builders', 'pb-preset-step-code-review', 'pb-preset-step-sre-release'])
    expect(q('pb-preset-step-app-builders')!.getAttribute('aria-current')).toBe('step')
    expect(q('pb-preset-step-prev')!.getAttribute('aria-disabled')).toBe('true')
    await act(async () => { fireEvent.click(q('pb-preset-step-next')!) })
    expect(q('pb-preset-step-code-review')!.getAttribute('aria-current')).toBe('step')
    const seat = q('pb-preset-seat-code-review-b-1') as HTMLInputElement
    expect(seat.closest('label')!.textContent).toContain('지금 · builders')
    await act(async () => { fireEvent.click(seat) })
    expect(seat.checked).toBe(true)
    expect(q('pb-preset-step-code-review')!.textContent).toContain('1명')
    // A Keeper sits in one group: the next step shows where b-1 was chosen instead of a second box.
    await act(async () => { fireEvent.click(q('pb-preset-step-next')!) })
    const elsewhere = q('pb-preset-seat-sre-release-b-1') as HTMLInputElement
    expect(elsewhere.checked).toBe(false)
    const codeReview = findPatchbayPreset('preset-it-studio')!.groups.find((group) => group.id === 'code-review')!
    expect(elsewhere.closest('label')!.textContent).toContain(`${codeReview.name}에 고름`)
    // The last step's 다음 button keeps the focus and does nothing.
    const last = q('pb-preset-step-next')!
    expect(last.getAttribute('aria-disabled')).toBe('true')
    await act(async () => { fireEvent.click(last) })
    expect(q('pb-preset-step-sre-release')!.getAttribute('aria-current')).toBe('step')
    const search = within(sheet).getByRole('searchbox') as HTMLInputElement
    await act(async () => { fireEvent.input(search, { target: { value: 'R-1' } }) })
    expect(q('pb-preset-seat-sre-release-b-1')).toBeNull()
    expect(q('pb-preset-seat-sre-release-r-1')).not.toBeNull()
    await act(async () => { fireEvent.keyDown(search, { key: 'Escape' }) })
    expect(search.value).toBe('')
    expect(sheet.isConnected).toBe(true)
    await toggleSeat(container, 'code-review', 'b-1')
    expect((q('pb-preset-seat-code-review-b-1') as HTMLInputElement).checked).toBe(false)
    expect(q('pb-preset-sheet-skip')).toBeNull()
    await toggleSeat(container, 'app-builders', 'r-1')
    await act(async () => { fireEvent.click(q('pb-preset-sheet-skip')!) })
    expect(transport.setKeeperGroup).not.toHaveBeenCalled()
    expect(saved.map(p => p.id)).toEqual(['preset-it-studio'])
  })

  it('reads which services Keepers hold once the open preset has a group that asks for one', async () => {
    const templates = shippedPresetTemplates.map((template) => template.templateId !== 'preset-it-studio'
      ? template
      : {
          ...template,
          groups: template.groups.map((group) =>
            group.id === 'code-review' ? { ...group, requiredIdentities: ['github'] } : group),
        })
    await mountRack({ ...makeFixtureSnapshot(), templates }, { transport: makeMockTransport([]) })
    expect(vi.mocked(useKeeperIdentityConnections)).toHaveBeenLastCalledWith(false)
    for (const id of ['pb-preset-menu-btn', 'pb-preset-preset-it-studio', 'pb-preset-apply']) {
      await act(async () => { fireEvent.click(q(id)!) })
    }
    expect(vi.mocked(useKeeperIdentityConnections)).toHaveBeenLastCalledWith(true)
  })

  it('does not write a preset preview through the save button', async () => {
    const savedCalls: Array<{ id: string; toml: string }> = []
    await mountRack({ ...makeFixtureSnapshot(), patches: [] }, { savedCalls })
    await act(async () => {
      fireEvent.click(q('pb-preset-menu-btn')!)
    })
    await act(async () => {
      fireEvent.click(q('pb-preset-preset-it-studio')!)
    })
    expect(q('pb-preset-apply')).not.toBeNull()
    expect(saveButton().disabled).toBe(true)
    expect(saveButton().title).toContain('이 프리셋 적용')
    await act(async () => {
      fireEvent.click(saveButton())
    })
    expect(savedCalls).toEqual([])
  })

  it('keeps the unsaved patch when another preset is applied successfully', async () => {
    const savedCalls: Array<{ id: string; toml: string }> = []
    const transport = makeMockTransport(savedCalls)
    await mountRack(blankRackSnapshot(), { transport })
    await connectByDrag()
    for (const id of ['pb-preset-menu-btn', 'pb-preset-preset-it-studio', 'pb-preset-apply', 'pb-preset-sheet-submit']) {
      await act(async () => { fireEvent.click(q(id)!) })
    }
    expect(savedCalls.map(patch => patch.id)).toEqual(['preset-it-studio'])
    expect(transport.loadSnapshot).not.toHaveBeenCalled()
    expect(patchSelect().value).toBe('blank-rack')
    expect(cableCount()).toBe(1)
    expect(saveButton().disabled).toBe(false)
    await leaveRack()
    await mountRack(blankRackSnapshot())
    expect(cableCount()).toBe(1)
  })

  it('does not offer to overwrite a saved patch with an open draft of that ID', async () => {
    const base = blankRackSnapshot()
    const savedCalls: Array<{ id: string; toml: string }> = []
    await mountRack({ ...base, patches: [{ ...base.patches[0]!, id: 'preset-it-studio' }] }, { savedCalls })
    await connectByDrag()
    for (const id of ['pb-preset-menu-btn', 'pb-preset-preset-it-studio', 'pb-preset-apply']) {
      await act(async () => { fireEvent.click(q(id)!) })
    }
    expect(q('pb-preset-mode-overwrite')).toBeNull()
    await act(async () => { fireEvent.click(q('pb-preset-sheet-submit')!) })
    expect(savedCalls.map(patch => patch.id)).toEqual(['preset-it-studio-1'])
    expect(patchSelect().value).toBe('preset-it-studio')
    expect(cableCount()).toBe(1)
  })

  it('keeps the patch that a preset preview set aside, not the preview', async () => {
    await mountRack(blankRackSnapshot())
    await connectByDrag()
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-menu-btn"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-preset-it-studio"]') as HTMLButtonElement)
    })
    expect(container.querySelector('[data-testid="pb-preset-exit"]')).not.toBeNull()

    await leaveRack()
    await mountRack(blankRackSnapshot())
    expect(container.querySelector('[data-testid="pb-preset-exit"]')).toBeNull()
    expect(patchSelect().value).toBe('blank-rack')
    expect(cableCount()).toBe(1)
  })
})
