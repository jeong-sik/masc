import { parse as parseToml } from 'smol-toml'
import { describe, expect, it, vi } from 'vitest'
import { act, fireEvent, render, waitFor, within } from '@testing-library/react'
import { h } from '../../lib/html'
import { err, ok } from '../../lib/result'
import * as clipboard from '../../components/common/copyable-code'
import type { PatchbaySnapshot } from '../../patchbay/patchbay-model'
import { keepUnsavedPatch } from '../../patchbay/patchbay-drafts'
import { PatchbayRack } from './patchbay-rack'
import { shippedPresetTemplates } from './patchbay-server-presets.test-fixture'
import {
  blankRackSnapshot,
  chassisEl,
  choosePatch,
  container,
  leavePage,
  makeMockTransport,
  mountListening,
  mountRack,
  patchbayChanged,
  patchSelect,
  powerButton,
  q,
  saveButton,
  setUpRack,
} from './patchbay-rack.test-fixture'
import { makeFixtureSnapshot } from './patchbay-snapshot.test-fixture'

describe('who may change a patch on the rack', () => {
  setUpRack()

  it('lets a member change their own patch but only copy a preset over another person’s id', async () => {
    const starter = shippedPresetTemplates.find(t => t.templateId === 'preset-starter-handoff')!
    const other = { ...starter.patch, revision: 'theirs',
      access: { editable: false, deletable: false, owner: { id: 'user-2', mine: false } } }
    const mine = { ...blankRackSnapshot().patches[0]!,
      access: { editable: true, deletable: true, owner: { id: 'user-1', mine: true } } }
    const transport = makeMockTransport([])
    await mountRack({ ...makeFixtureSnapshot(), patches: [other, mine] }, { transport, isAdmin: false })
    const click = (id: string) => act(async () => { fireEvent.click(q(id)!) })
    expect(patchSelect().value).toBe(other.id)
    expect(q('pb-mode-toggle')).toBeNull()
    expect(q('patchbay-delete-btn')).toBeNull()
    expect((q('patchbay-toggle-enabled') as HTMLButtonElement).disabled).toBe(true)
    await act(async () => { fireEvent.change(patchSelect(), { target: { value: mine.id } }) })
    await click('patchbay-toggle-enabled')
    await click('patchbay-save-btn')
    expect(transport.savePatch).toHaveBeenCalledWith(mine.id, expect.any(String), false, mine.revision)
    await click('pb-preset-menu-btn')
    await click(`pb-preset-${starter.templateId}`)
    await click('pb-preset-apply')
    expect(q('pb-preset-mode-overwrite')).toBeNull()
    await click('pb-preset-sheet-submit')
    const [copyId, copy, creating, revision] = vi.mocked(transport.savePatch).mock.calls[1]!
    expect(vi.mocked(transport.savePatch).mock.calls.some(([id]) => id === other.id)).toBe(false)
    expect(copyId).not.toBe(other.id)
    expect(creating).toBe(true)
    expect(revision).toBeUndefined()
    expect(parseToml(copy)).toMatchObject({ patch: { enabled: false } })
    expect(transport.deletePatch).not.toHaveBeenCalled()
  })

  it('allows an operator to delete a read-only patch only after confirmation, with its revision', async () => {
    const patch = { ...blankRackSnapshot().patches[0]!,
      access: { editable: false, deletable: true, owner: { id: 'user-2', mine: false } } }
    const transport = makeMockTransport([])
    await mountRack({ ...blankRackSnapshot(), patches: [patch] }, { transport })
    expect(q('pb-mode-toggle')).toBeNull()
    expect((q('patchbay-toggle-enabled') as HTMLButtonElement).disabled).toBe(true)
    const remove = () => act(async () => { fireEvent.click(q('patchbay-delete-btn')!) })
    await remove()
    expect(transport.deletePatch).not.toHaveBeenCalled()
    await remove()
    expect(transport.deletePatch).toHaveBeenCalledWith(patch.id, patch.revision)
    expect(transport.savePatch).not.toHaveBeenCalled()
  })

  it('keeps the draft but withdraws its save when the server withdraws edit access', async () => {
    const snapshot = blankRackSnapshot()
    const initial = snapshot.patches[0]!
    const withAccess = (editable: boolean) => ({
      ...snapshot, patches: [{ ...initial, access: { editable, deletable: false, owner: null } }],
    })
    const next = { current: withAccess(false) }
    const { send, transport } = await mountListening(withAccess(true), next)
    await act(async () => { fireEvent.click(q('patchbay-toggle-enabled')!) })
    expect(saveButton().disabled).toBe(false)
    await send(patchbayChanged())
    await waitFor(() => expect(saveButton().disabled).toBe(true))
    await act(async () => { fireEvent.click(saveButton()) })
    expect(transport.savePatch).not.toHaveBeenCalled()
    next.current = withAccess(true)
    await send(patchbayChanged())
    await waitFor(() => expect(saveButton().disabled).toBe(false))
    await act(async () => { fireEvent.click(saveButton()) })
    const [id, toml, create, revision] = vi.mocked(transport.savePatch).mock.calls[0]!
    expect([id, create, revision]).toEqual([initial.id, false, initial.revision])
    expect(parseToml(toml)).toMatchObject({ patch: { enabled: false } })
  })

  it('copies a refused edit, compares the fresh version and only drops the draft after a confirmed successful read', async () => {
    const first = blankRackSnapshot()
    const patch = first.patches[0]!
    const latest = { ...patch, name: '서버 쪽 이름', revision: 'new' }
    const other = { ...patch, name: '다른 패치', id: 'other' }
    const current = { ...first, patches: [latest, other] }
    const transport = makeMockTransport([])
    const copy = vi.spyOn(clipboard, 'copyToClipboard').mockResolvedValue(true)
    const offline = err({ kind: 'server' as const, status: 503, code: null, message: 'offline', retryable: true })
    vi.mocked(transport.savePatch).mockResolvedValueOnce(ok({ kind: 'revision_conflict', id: patch.id }))
    vi.mocked(transport.loadSnapshot).mockResolvedValueOnce(offline).mockResolvedValueOnce(ok(current))
      .mockResolvedValueOnce(offline).mockResolvedValueOnce(ok(current))
    await mountRack({ ...first, patches: [patch, other] }, { transport })
    const click = (button: Element) => act(async () => { fireEvent.click(button) })
    const bar = () => within(q('pb-draft-bar')!)
    await click(powerButton())
    await choosePatch(other.id)
    await click(q('patchbay-unsaved-save')!)
    await waitFor(() => expect(q('pb-revision-conflict')?.textContent).toContain('읽지 못했습니다'))
    expect(patchSelect().value).toBe(patch.id)
    expect(leavePage()).toBe(true)
    expect(q('patchbay-unsaved-ask')).toBeNull()
    expect(q('patchbay-save-btn')).toBeNull()
    expect(q('patchbay-delete-btn')).toBeNull()
    await click(bar().getByTestId('patchbay-unsaved-copy'))
    expect(parseToml(copy.mock.calls[0]![0])).toMatchObject({ patch: { enabled: false, name: patch.name } })
    await click(bar().getByRole('button', { name: '다시 확인' }))
    await click(await bar().findByRole('button', { name: '저장본 비교' }))
    const sheet = within(container).getByRole('dialog', { name: '패치 버전 비교' })
    expect(sheet.textContent).toContain(latest.name)
    expect(within(sheet).queryByRole('button', { name: /복원|되돌리기|시험/ })).toBeNull()
    await click(within(sheet).getByRole('button', { name: '현재 내용 유지' }))
    await choosePatch(other.id)
    expect(q('patchbay-unsaved-save')).toBeNull()
    await click(q('patchbay-unsaved-cancel')!)
    await click(bar().getByRole('button', { name: '초안 버리기…' }))
    await act(async () => { fireEvent.keyDown(bar().getByTestId('patchbay-unsaved-cancel'), { key: 'Escape' }) })
    expect(transport.loadSnapshot).toHaveBeenCalledTimes(2)
    expect(q('patchbay-unsaved-ask')).toBeNull()
    expect(document.activeElement).toBe(bar().getByRole('button', { name: '초안 버리기…' }))
    const discard = async () => {
      await click(bar().getByRole('button', { name: '초안 버리기…' }))
      expect(document.activeElement).toBe(bar().getByTestId('patchbay-unsaved-cancel'))
      await click(bar().getByTestId('patchbay-unsaved-discard'))
    }
    await discard()
    await waitFor(() => expect(q('pb-revision-conflict')?.textContent).toContain('읽지 못했습니다'))
    expect(leavePage()).toBe(true)
    await discard()
    await waitFor(() => expect(q('pb-draft-bar')).toBeNull())
    expect(leavePage()).toBe(false)
    expect(powerButton().getAttribute('aria-checked')).toBe('true')
    expect(transport.savePatch).toHaveBeenCalledExactlyOnceWith(patch.id, expect.any(String), false, patch.revision)
    expect(transport.deletePatch).not.toHaveBeenCalled()
    await click(powerButton())
    await click(saveButton())
    expect(transport.savePatch).toHaveBeenLastCalledWith(patch.id, expect.any(String), false, latest.revision)
  })

  it('never exposes a different owner’s document to the conflict comparison', async () => {
    const first = blankRackSnapshot()
    const patch = first.patches[0]!
    const next = { ...patch, revision: 'new-owner',
      access: { editable: true, deletable: true, owner: { id: 'different', mine: false } } }
    const transport = makeMockTransport([])
    vi.mocked(transport.savePatch).mockResolvedValueOnce(ok({ kind: 'revision_conflict', id: patch.id }))
    vi.mocked(transport.loadSnapshot).mockResolvedValueOnce(ok({ ...first, patches: [next] }))
    await mountRack(first, { transport })
    await act(async () => { fireEvent.click(powerButton()) })
    await act(async () => { fireEvent.click(saveButton()) })
    await waitFor(() => expect(q('pb-revision-conflict')?.textContent).toContain('비교할 수 없습니다'))
    expect(within(container).queryByRole('button', { name: '저장본 비교' })).toBeNull()
    expect(leavePage()).toBe(true)
  })

  it.each([true, false])('lets an operator retry the listing after a refused deletion with no local edits (editable %s)', async editable => {
    const first = blankRackSnapshot()
    const patch = { ...first.patches[0]!,
      access: { editable, deletable: true, owner: { id: 'user-2', mine: false } } }
    const next = { ...patch, enabled: false, revision: 'newer' }
    const transport = makeMockTransport([])
    vi.mocked(transport.deletePatch).mockResolvedValueOnce(ok({ kind: 'revision_conflict', id: patch.id }))
    vi.mocked(transport.loadSnapshot)
      .mockResolvedValueOnce(err({ kind: 'server', status: 503, code: null, message: 'offline', retryable: true }))
      .mockResolvedValueOnce(ok({ ...first, patches: [next] }))
    await mountRack({ ...first, patches: [patch] }, { transport })
    const remove = () => act(async () => { fireEvent.click(q('patchbay-delete-btn')!) })
    await remove()
    await remove()
    await waitFor(() => expect(q('pb-revision-conflict')?.textContent).toContain('읽지 못했습니다'))
    const recovery = within(q('pb-revision-conflict')!)
    expect(recovery.getByRole('alert').textContent).toContain('삭제하지 않았습니다')
    expect(recovery.getAllByRole('button')).toHaveLength(1)
    expect(q('patchbay-delete-btn')).toBeNull()
    expect(leavePage()).toBe(false)
    await act(async () => { fireEvent.click(recovery.getByRole('button', { name: '다시 확인' })) })
    await waitFor(() => expect(powerButton().getAttribute('aria-checked')).toBe('false'))
    expect(q('pb-revision-conflict')).toBeNull()
    await remove()
    expect(transport.deletePatch).toHaveBeenCalledExactlyOnceWith(patch.id, patch.revision)
    expect(q('patchbay-delete-btn')?.dataset.confirm).toBe('true')
    await remove()
    expect(transport.deletePatch).toHaveBeenLastCalledWith(patch.id, next.revision)
  })

  it('keeps a missing original selected and its edits copyable, without borrowing its old rights', async () => {
    const snapshot = blankRackSnapshot()
    const original = { ...snapshot.patches[0]!, access: { editable: true, deletable: true, owner: null } }
    const other = { ...original, id: 'other', name: 'other' }
    const next: { current: PatchbaySnapshot } = { current: { ...snapshot, patches: [other] } }
    const shown = vi.fn()
    const copy = vi.spyOn(clipboard, 'copyToClipboard').mockResolvedValue(true)
    const { send, transport } = await mountListening({ ...snapshot, patches: [original, other] }, next, shown)
    const click = (button: Element) => act(async () => { fireEvent.click(button) })
    await click(powerButton())
    await click(q('patchbay-delete-btn')!)
    expect(saveButton().disabled).toBe(false)
    await send(patchbayChanged())
    await waitFor(() => expect(shown).toHaveBeenLastCalledWith(null))
    expect(patchSelect().value).toBe(original.id)
    expect(powerButton().disabled).toBe(true)
    expect(saveButton().disabled).toBe(true)
    expect(q('patchbay-delete-btn')).toBeNull()
    await click(saveButton())
    await click(q('pb-bar-state')!.querySelector('[data-testid="patchbay-unsaved-copy"]')!)
    expect(parseToml(copy.mock.calls[0]![0])).toMatchObject({ patch: { name: original.name, enabled: false } })
    await choosePatch(other.id)
    expect(q('patchbay-unsaved-save')).toBeNull()
    expect(q('pb-bar-state')!.contains(q('patchbay-unsaved-copy'))).toBe(false)
    await click(q('patchbay-unsaved-ask')!.querySelector('[data-testid="patchbay-unsaved-copy"]')!)
    expect(copy.mock.calls[1]![0]).toBe(copy.mock.calls[0]![0])
    await click(q('patchbay-unsaved-cancel')!)
    expect(leavePage()).toBe(true)
    expect(transport.savePatch).not.toHaveBeenCalled()
    expect(transport.deletePatch).not.toHaveBeenCalled()

    next.current = { ...snapshot, patches: [other, { ...original, revision: 'newer' }] }
    await send(patchbayChanged())
    await waitFor(() => expect(saveButton().disabled).toBe(false))
    expect(patchSelect().value).toBe(original.id)
    expect(q('patchbay-unsaved-copy')).toBeNull()
    expect(powerButton().getAttribute('aria-checked')).toBe('false')
    expect(q('patchbay-delete-btn')?.dataset.confirm).toBe('false')
    await click(saveButton())
    expect(transport.savePatch).toHaveBeenCalledWith(original.id, copy.mock.calls[0]![0], false, original.revision)
  })

  it('keeps an open name field copyable without applying the edit after a withdrawal', async () => {
    const snapshot = blankRackSnapshot()
    const withAccess = (editable: boolean) => ({
      ...snapshot, patches: [{ ...snapshot.patches[0]!, access: { editable, deletable: false, owner: null } }],
    })
    const next = { current: withAccess(false) }
    const { send, transport } = await mountListening(withAccess(true), next)
    await act(async () => { fireEvent.click(q('patchbay-rename-btn')!) })
    const field = q('patchbay-rename-name') as HTMLInputElement
    await act(async () => { fireEvent.input(field, { target: { value: 'proposed name' } }) })
    await send(patchbayChanged())
    await waitFor(() => expect(field.readOnly).toBe(true))
    const form = q('patchbay-rename-form')!
    expect(form.querySelector<HTMLButtonElement>('[type=submit]')!.disabled).toBe(true)
    await act(async () => { fireEvent.submit(form) })
    expect(field.isConnected).toBe(true)
    expect(field.value).toBe('proposed name')
    expect(leavePage()).toBe(false)
    expect(transport.savePatch).not.toHaveBeenCalled()
    next.current = withAccess(true)
    await send(patchbayChanged())
    await waitFor(() => expect(field.readOnly).toBe(false))
    await act(async () => { fireEvent.submit(form) })
    await act(async () => { fireEvent.click(saveButton()) })
    const [, toml] = vi.mocked(transport.savePatch).mock.calls[0]!
    expect(parseToml(toml)).toMatchObject({ patch: { name: 'proposed name' } })
  })

  it('uses the current owner to decide whether a dirty patch can take approval rules', async () => {
    const snapshot = blankRackSnapshot()
    const withOwner = (owner: { id: string; mine: boolean } | null): PatchbaySnapshot => ({
      ...snapshot, configuredKeeperNames: ['b-1'],
      outsideTextPolicy: { readable: true, problems: [], writers: ['guest'], effects: ['runs_code'] },
      patches: [{ ...snapshot.patches[0]!, access: { editable: true, deletable: true, owner } }],
    })
    const next = { current: withOwner({ id: 'user-1', mine: true }) }
    const { send } = await mountListening(withOwner(null), next)
    const add = () => within(container).queryByRole<HTMLButtonElement>('button', { name: '승인 규칙 추가' })
    await act(async () => { fireEvent.click(powerButton()) })
    expect(add()?.disabled).toBe(false)
    await send(patchbayChanged())
    await waitFor(() => expect(add()).toBeNull())
    expect(saveButton().disabled).toBe(false)
    next.current = withOwner(null)
    await send(patchbayChanged())
    await waitFor(() => expect(add()?.disabled).toBe(false))
    expect(powerButton().getAttribute('aria-checked')).toBe('false')
  })

  it('waits for the first listing before a restored draft can write its original', async () => {
    const snapshot = blankRackSnapshot()
    const original = { ...snapshot.patches[0]!, access: { editable: true, deletable: true, owner: null } }
    keepUnsavedPatch({ ...original, enabled: false }, false)
    const transport = makeMockTransport([])
    let finish!: () => void
    const pending = new Promise<void>((resolve) => { finish = resolve })
    vi.mocked(transport.loadSnapshot).mockImplementationOnce(async () => {
      await pending
      return ok({ ...snapshot, patches: [original] })
    })
    await act(async () => {
      render(h(PatchbayRack, { isAdmin: true, canWrite: true, transport }), { container })
    })
    expect(patchSelect().value).toBe(original.id)
    expect(saveButton().disabled).toBe(true)
    expect(q('patchbay-delete-btn')).toBeNull()
    await act(async () => { fireEvent.click(saveButton()) })
    expect(transport.savePatch).not.toHaveBeenCalled()
    await act(async () => { finish() })
    await waitFor(() => expect(saveButton().disabled).toBe(false))
    await act(async () => { fireEvent.click(saveButton()) })
    expect(transport.savePatch).toHaveBeenCalledWith(original.id, expect.any(String), false, original.revision)
  })

  it.each(['empty', 'failed'])('can copy a restored draft without a second patch (%s listing)', async outcome => {
    const original = blankRackSnapshot().patches[0]!
    keepUnsavedPatch({ ...original, enabled: false, access: { editable: true, deletable: true, owner: null } }, false)
    const empty = { ...blankRackSnapshot(), patches: [] }
    const transport = makeMockTransport([])
    vi.mocked(transport.loadSnapshot).mockResolvedValueOnce(outcome === 'empty' ? ok(empty)
      : err({ kind: 'network', status: 0, code: 'network', message: 'offline', retryable: true }))
    const copy = vi.spyOn(clipboard, 'copyToClipboard').mockResolvedValue(true)
    await act(async () => {
      render(h(PatchbayRack, { isAdmin: true, canWrite: true, transport }), { container })
    })
    await waitFor(() => expect(chassisEl().getAttribute('data-loading')).toBe('false'))
    expect(patchSelect().value).toBe(original.id)
    expect(patchSelect().disabled).toBe(true)
    expect(q('pb-bar-state')?.textContent).toContain(outcome === 'empty' ? '목록에 원본이 없습니다' : '목록을 읽지 못했습니다')
    expect(saveButton().disabled).toBe(true)
    expect(q('patchbay-unsaved-ask')).toBeNull()
    await act(async () => { fireEvent.click(q('patchbay-unsaved-copy')!) })
    expect(parseToml(copy.mock.calls[0]![0])).toMatchObject({ patch: { name: original.name, enabled: false } })
    expect(leavePage()).toBe(true)
    expect(transport.savePatch).not.toHaveBeenCalled()
    expect(transport.deletePatch).not.toHaveBeenCalled()
  })

  it('withdraws a refused preset overwrite and rereads without writing twice', async () => {
    const snapshot = blankRackSnapshot()
    const starter = shippedPresetTemplates.find(t => t.templateId === 'preset-starter-handoff')!
    const original = { ...starter.patch, revision: 'seen', access: { editable: true, deletable: true, owner: null } }
    const { transport } = await mountListening({ ...snapshot, patches: [original] },
      { current: { ...snapshot, patches: [{ ...original, revision: 'other' }] } })
    vi.mocked(transport.savePatch).mockResolvedValueOnce(ok({ kind: 'revision_conflict', id: original.id }))
    const click = (id: string) => act(async () => { fireEvent.click(q(id)!) })
    for (const id of ['pb-preset-menu-btn', 'pb-preset-' + starter.templateId, 'pb-preset-apply',
      'pb-preset-mode-overwrite', 'pb-preset-sheet-submit']) await click(id)
    await waitFor(() => expect(transport.loadSnapshot).toHaveBeenCalledTimes(2))
    expect(transport.savePatch).toHaveBeenCalledExactlyOnceWith(original.id, expect.any(String), false, 'seen')
    expect(q('pb-preset-mode-overwrite')).toHaveProperty('checked', false)
    expect(q('pb-revision-conflict')).toBeNull()
  })

  it('withdraws a selected preset overwrite when its original leaves the listing', async () => {
    const snapshot = blankRackSnapshot()
    const starter = shippedPresetTemplates.find(t => t.templateId === 'preset-starter-handoff')!
    const original = { ...starter.patch, revision: 'seen', access: { editable: true, deletable: true, owner: null } }
    const { send, transport } = await mountListening({ ...snapshot, patches: [original] }, { current: snapshot })
    const click = (id: string) => act(async () => { fireEvent.click(q(id)!) })
    await click('pb-preset-menu-btn')
    await click(`pb-preset-${starter.templateId}`)
    await click('pb-preset-apply')
    await click('pb-preset-mode-overwrite')
    expect((q('pb-preset-mode-overwrite') as HTMLInputElement).checked).toBe(true)
    await send(patchbayChanged())
    await waitFor(() => expect(q('pb-preset-mode-overwrite')).toBeNull())
    await click('pb-preset-sheet-submit')
    expect(transport.savePatch).toHaveBeenCalledTimes(1)
    const [id, toml, creating, revision] = vi.mocked(transport.savePatch).mock.calls[0]!
    expect(id).not.toBe(original.id)
    expect([creating, revision]).toEqual([true, undefined])
    expect(parseToml(toml)).toMatchObject({ patch: { enabled: false } })
  })

  it.each(['missing', 'denied', 'replaced', 'unreadable', 'unchanged'] as const)(
    'rechecks a preset overwrite between group writes when the original is %s',
    async (change) => {
      const snapshot = blankRackSnapshot()
      const original = { ...snapshot.patches[0]!, id: 'preset-it-studio',
        access: { editable: true, deletable: true, owner: null } }
      const first = { ...snapshot, patches: [original] }
      const next: { current: PatchbaySnapshot } = { current: {
        ...snapshot, patches: change === 'missing' ? [] : [{
          ...original,
          revision: change === 'replaced' ? 'changed' : original.revision,
          access: { ...original.access, editable: change !== 'denied' },
        }],
      } }
      const { send, transport } = await mountListening(first, next)
      let finish!: () => void
      const pending = new Promise<void>((resolve) => { finish = resolve })
      vi.mocked(transport.saveGroup).mockImplementationOnce(async input => {
        await pending
        return ok({ kind: 'saved', group: {
          ...input, members: [], outJacks: [], checks: [], checkRuns: null, requiredIdentities: [],
        } })
      })
      for (const id of ['pb-preset-menu-btn', 'pb-preset-preset-it-studio', 'pb-preset-apply',
        'pb-preset-mode-overwrite', 'pb-preset-sheet-submit']) {
        await act(async () => { fireEvent.click(q(id)!) })
      }
      expect(transport.saveGroup).toHaveBeenCalledTimes(1)
      if (change === 'unreadable') {
        vi.mocked(transport.loadSnapshot).mockResolvedValueOnce(err({
          kind: 'network', status: 0, code: 'network', message: 'offline', retryable: true,
        }))
      }
      await send(patchbayChanged())
      // Access returning before the receipt cannot authorize the rest of a stopped apply.
      next.current = first
      await send(patchbayChanged())
      await act(async () => { finish() })
      if (change === 'unchanged') {
        expect(transport.savePatch).toHaveBeenCalledWith(original.id, expect.any(String), false, original.revision)
        return
      }
      expect(transport.saveGroup).toHaveBeenCalledTimes(1)
      expect(transport.setKeeperGroup).not.toHaveBeenCalled()
      expect(transport.savePatch).not.toHaveBeenCalled()
      expect(q('pb-preset-sheet-error')?.textContent).toContain('그룹 생성 1개')
      if (change === 'unreadable') expect(q('pb-preset-sheet-error')?.textContent).toContain('목록을 읽지 못해')
      expect((q('pb-preset-mode-new') as HTMLInputElement).checked).toBe(true)
    },
  )

  it('drops a pending deletion when permission is withdrawn even if the revision is unchanged', async () => {
    const snapshot = blankRackSnapshot()
    const withAccess = (deletable: boolean) => ({
      ...snapshot, patches: [{ ...snapshot.patches[0]!, access: { editable: false, deletable, owner: null } }],
    })
    const next = { current: withAccess(false) }
    const { send, transport } = await mountListening(withAccess(true), next)
    const remove = () => act(async () => { fireEvent.click(q('patchbay-delete-btn')!) })
    await remove()
    await send(patchbayChanged())
    await waitFor(() => expect(q('patchbay-delete-btn')).toBeNull())
    next.current = withAccess(true)
    await send(patchbayChanged())
    await waitFor(() => expect(q('patchbay-delete-btn')).not.toBeNull())
    await remove()
    expect(transport.deletePatch).not.toHaveBeenCalled()
    await remove()
    expect(transport.deletePatch).toHaveBeenCalledWith('blank-rack', snapshot.patches[0]!.revision)
  })

  it('keeps dirty edits but requires a new delete confirmation after a refresh withdraws permission', async () => {
    const snapshot = blankRackSnapshot()
    const patch = snapshot.patches[0]!
    const withAccess = (deletable: boolean) => ({
      ...snapshot, patches: [{ ...patch, access: { editable: deletable, deletable, owner: null } }],
    })
    const transport = makeMockTransport([])
    const initialSnapshot = withAccess(true)
    const rack = (refreshToken: number) => h(PatchbayRack, {
      initialSnapshot, isAdmin: true, canWrite: true, transport, refreshToken,
    })
    const remove = () => act(async () => { fireEvent.click(q('patchbay-delete-btn')!) })
    const refresh = async (token: number, deletable: boolean) => {
      vi.mocked(transport.loadSnapshot).mockResolvedValueOnce(ok(withAccess(deletable)))
      await act(async () => { render(rack(token), { container }) })
      await waitFor(() => expect(chassisEl().getAttribute('data-loading')).toBe('false'))
    }
    await act(async () => { render(rack(0), { container }) })
    await act(async () => { fireEvent.click(q('patchbay-toggle-enabled')!) })
    await remove()
    await refresh(1, false)
    expect(q('patchbay-delete-btn')).toBeNull()
    await refresh(2, true)
    expect(saveButton().disabled).toBe(false)
    await remove()
    expect(transport.deletePatch).not.toHaveBeenCalled()
    await remove()
    expect(transport.deletePatch).toHaveBeenCalledWith(patch.id, patch.revision)
  })
})
