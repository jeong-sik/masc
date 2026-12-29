// @vitest-environment happy-dom
import { act, cleanup, fireEvent, render } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { bumpSessionEpoch, currentSessionEpoch } from '../../core/auth'
import { h } from '../../lib/html'
import { ok } from '../../lib/result'
import { inJack, outJack } from '../../lib/patchbay-address'
import { createEmptyPatch, describeCableFlow, type PatchbayCable, type PatchbayPatch } from '../../patchbay/patchbay-model'
import { clonePatch } from './patchbay-rack-helpers'
import { savePatchDocument } from './patchbay-rack-writes'
import { defaultPatchbayTransport } from '../../patchbay/patchbay-relay'
import { ReviewVersions } from './patchbay-review-sheet'
import { asCurrentDraft, connectionEdits, forgetPreviousSave, rememberBeforePlan, rememberReplaced, versionsFor } from './patchbay-revisions'

const oldCable: PatchbayCable = {
  id: 'wire', fromJack: outJack('domain:tasks', 'task_done'), toJack: inJack('keeper:review', 'inbox'),
  wake: 'NOW', gate: null, excludeActor: false, whenFilter: 'any',
  lastFiredAt: 42, lastSubjectKey: 'a-task', fromJackProduced: true,
  recentDeliveries: [{ startsAt: 30, deliveredCount: 2 }],
}
const old: PatchbayPatch = {
  ...createEmptyPatch('ship', '배포'), enabled: true, revision: 'one', cables: [oldCable],
  access: { editable: true, deletable: true, owner: { id: 'me', mine: true } },
}
const changed = { ...oldCable, toJack: inJack('keeper:other', 'inbox') }
const current: PatchbayPatch = {
  ...old, enabled: false, revision: 'two', cables: [changed],
  access: { editable: true, deletable: false, owner: { id: 'me', mine: true } },
}
const draft = clonePatch(current)

beforeEach(() => { bumpSessionEpoch() })
afterEach(() => { cleanup() })

describe('rack versions', () => {
  it('restores through the latest edit base, without reusing an old delivery or permission', async () => {
    const draft = clonePatch(current)
    rememberReplaced(old, 'one', current)
    const [version] = versionsFor(draft, current, false, false)
    expect(version?.kind).toBe('previous')
    const restored = asCurrentDraft(draft, current, version!)
    expect(restored.editBase).toBe(draft.editBase)
    expect(restored.revision).toBe('two')
    expect(restored.access?.deletable).toBe(false)
    expect(restored.enabled).toBe(true)
    expect(restored.cables[0]?.toJack).toBe(oldCable.toJack)
    expect(restored.cables[0]?.lastFiredAt).toBeNull()
    expect(restored.cables[0]?.recentDeliveries).toBeUndefined()
    expect(restored.cables[0]?.fromJackProduced).toBeUndefined()
    const savePatch = vi.fn(async () => ok({ kind: 'saved' as const, patch: { ...old, revision: 'three' } }))
    await savePatchDocument({ ...defaultPatchbayTransport, savePatch }, restored, false)
    expect(savePatch).toHaveBeenCalledWith(current.id, restored.toml, false, 'two')
    expect(restored.editBase?.current?.revision).toBe('three')
  })

  it('keeps the newer edit base when an earlier save returns after the rack has advanced', async () => {
    const draft = clonePatch(current)
    let finish!: (patch: PatchbayPatch) => void
    const pending = new Promise<PatchbayPatch>((resolve) => { finish = resolve })
    const savePatch = vi.fn(async () => ok({ kind: 'saved' as const, patch: await pending }))
    const first = savePatchDocument({ ...defaultPatchbayTransport, savePatch }, draft, false)
    expect(savePatch).toHaveBeenCalledWith(draft.id, expect.any(String), false, current.revision)

    const newer = { ...current, revision: 'four' }
    draft.editBase!.current = newer
    finish({ ...current, revision: 'three' })
    await first
    expect(draft.editBase?.current).toBe(newer)
    const next = vi.fn(async () => ok({ kind: 'saved' as const, patch: { ...newer, revision: 'five' } }))
    await savePatchDocument({ ...defaultPatchbayTransport, savePatch: next }, draft, false)
    expect(next).toHaveBeenCalledWith(draft.id, expect.any(String), false, newer.revision)
  })

  it('refuses both a restore and a write when the edit base belongs to a different patch', async () => {
    const listed = { ...current, id: 'another' }
    const edited = { ...clonePatch(listed), cables: [] }
    expect(versionsFor(edited, listed, true, false).map((version) => version.kind)).toEqual(['base'])
    const draft = { ...edited, editBase: { current } }
    expect(versionsFor(draft, listed, true, false)).toEqual([])
    const savePatch = vi.fn()
    const result = await savePatchDocument({ ...defaultPatchbayTransport, savePatch }, draft, false)
    expect(result).toMatchObject({ ok: true, value: { kind: 'validation_failure' } })
    expect(savePatch).not.toHaveBeenCalled()
  })

  it('a save must have replaced the exact listed revision, in this session and authority', () => {
    const versions = () => versionsFor(draft, current, false, false)
    rememberReplaced(old, 'older', current)
    expect(versions()).toEqual([])
    rememberReplaced({ ...old, access: { editable: true, deletable: true, owner: null } }, 'one', current)
    expect(versions()).toEqual([])
    rememberReplaced(old, 'one', current)
    const unlisted = versionsFor(draft, null, true, false)
    const readOnly = versionsFor(draft, { ...current, access: { ...current.access!, editable: false } }, false, false)
    expect(unlisted).toEqual([])
    expect(readOnly).toEqual([])
    const other = { ...current, access: { ...current.access!, owner: { id: 'another', mine: false } } }
    expect(versionsFor(draft, other, false, false)).toEqual([])
    expect(versionsFor(draft, { ...current, operatorAuthority: true }, false, false)).toEqual([])
    expect(versionsFor(draft, { ...current, revision: 'three' }, false, false)).toEqual([])
    expect(versions()[0]?.kind).toBe('previous')
    forgetPreviousSave(current.id)
    expect(versions()).toEqual([])
    rememberReplaced(old, 'one', current)
    bumpSessionEpoch()
    expect(versions()).toEqual([])
  })

  it('compares changed conditions on one cable and recovers earlier unsaved edits', () => {
    const earlier = { ...draft, name: '편집 도중' }
    rememberBeforePlan(earlier)
    const later = { ...earlier, cables: [{ ...changed, gate: 'approval_clear' }] }
    const [version, base] = versionsFor(later, current, true, false)
    expect(version?.kind).toBe('plan')
    expect(base?.kind).toBe('base')
    expect(connectionEdits(earlier, later)).toEqual({
      removed: [], added: [], modified: [{ before: changed, after: later.cables[0] }],
    })
    const restored = asCurrentDraft(later, current, version!)
    expect(restored.name).toBe(earlier.name)
    expect(restored.cables[0]?.gate).toBeNull()
    expect(versionsFor({ ...later, editBase: { current } }, current, true, false).map((item) => item.kind)).toEqual(['base'])
  })

  it('shows a saved revision only on the actual saved document, not either unsaved draft', () => {
    const earlier = { ...clonePatch(current), name: '검토 대기' }
    rememberBeforePlan(earlier)
    const edited = { ...earlier, cables: [] }
    const apply = vi.fn()
    const view = render(h(ReviewVersions, {
      epoch: currentSessionEpoch(), draft: edited, stored: current, isNew: false, dirty: true,
      groups: new Map(), disabled: false, apply,
    }))
    fireEvent.click(view.getByRole('button', { name: '변경 검토' }))
    const choose = view.getByRole('combobox') as HTMLSelectElement
    expect(choose.value).toBe('plan')
    expect(view.queryByText(current.revision!)).toBeNull()
    fireEvent.change(choose, { target: { value: 'base' } })
    expect(view.getByText(current.revision!).closest('details')).toBe(view.getByText('기준 문서 보기').closest('details'))
    expect(apply).not.toHaveBeenCalled()
    fireEvent.click(view.getByRole('button', { name: '기준을 초안으로 복원' }))
    expect(apply).toHaveBeenCalledWith(expect.objectContaining({ name: current.name, revision: current.revision }))
  })

  it('reads removed and added endpoints from their own versions when a module id is reused', () => {
    const toJack = inJack('utility:process', 'trigger')
    const before: PatchbayPatch = {
      ...current, utilities: [{ id: 'process', kind: 'GATE', gate: 'approval_clear', branches: [] }],
      cables: [{ ...oldCable, toJack }],
    }
    const edited: PatchbayPatch = {
      ...clonePatch(before), utilities: [{ id: 'process', kind: 'SWITCH', gate: null, branches: ['yes=verdict:approved'] }],
      cables: [{ ...oldCable, id: 'new-route', toJack }],
    }
    const apply = vi.fn()
    const groups = new Map<string, string>()
    const view = render(h(ReviewVersions, {
      epoch: currentSessionEpoch(), draft: edited, stored: before, isNew: false, dirty: true,
      groups, disabled: false, apply,
    }))
    fireEvent.click(view.getByRole('button', { name: '변경 검토' }))
    const flow = (patch: PatchbayPatch) => describeCableFlow(
      patch.cables[0]!, groups, new Map(patch.utilities.map((utility) => [utility.id, utility])),
    )
    expect(view.getByText(flow(before)).closest('li')?.dataset.change).toBe('remove')
    expect(view.getByText(flow(edited)).closest('li')?.dataset.change).toBe('add')
    fireEvent.click(view.getByRole('button', { name: '기준을 초안으로 복원' }))
    expect(apply).toHaveBeenCalledWith(expect.objectContaining({
      utilities: before.utilities, cables: [expect.objectContaining({ id: oldCable.id, toJack })],
    }))
  })

  it('removes a displayed version on a session change even before the rack receives new props', () => {
    rememberReplaced(old, 'one', current)
    const apply = vi.fn()
    const view = render(h(ReviewVersions, {
      epoch: currentSessionEpoch(), draft, stored: current, isNew: false, dirty: false,
      groups: new Map(), disabled: false, apply,
    }))
    fireEvent.click(view.getByRole('button', { name: '이전 버전' }))
    expect(view.getByRole('dialog')).toBeTruthy()
    act(() => { bumpSessionEpoch() })
    expect(view.queryByRole('dialog')).toBeNull()
    expect(view.queryByRole('button', { name: '이전 버전' })).toBeNull()
    expect(apply).not.toHaveBeenCalled()
  })

  it('requires an explicit choice, and refuses it if the server moves during review', () => {
    rememberReplaced(old, 'one', current)
    const props = {
      epoch: currentSessionEpoch(), draft, stored: current, isNew: false, dirty: false,
      groups: new Map(), disabled: false, apply: vi.fn(),
    }
    const view = render(h(ReviewVersions, props))
    fireEvent.click(view.getByRole('button', { name: '이전 버전' }))
    const prior = view.getByText('one').closest('details')!
    const latest = view.getByText('two').closest('details')!
    expect(prior.open).toBe(false)
    fireEvent.click(prior.querySelector('summary')!)
    expect(prior.open).toBe(true)
    expect(latest.open).toBe(false)
    expect(props.apply).not.toHaveBeenCalled()
    fireEvent.click(view.getByRole('button', { name: '기준을 초안으로 복원' }))
    expect(props.apply).toHaveBeenCalledWith(expect.objectContaining({ enabled: true, revision: 'two' }))
    fireEvent.click(view.getByRole('button', { name: '이전 버전' }))
    view.rerender(h(ReviewVersions, { ...props, stored: { ...current, revision: 'three' } }))
    expect(view.queryByRole('button', { name: '기준을 초안으로 복원' })).toBeNull()
    expect(props.apply).toHaveBeenCalledTimes(1)
  })
})
