import { cleanup, fireEvent, render } from '@testing-library/react'
import { afterEach, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import {
  buildFlowSummaryChips, createEmptyPatch, newCable, receiverLabel, renderPatchToml, repointed, shortJackLabel,
  type PatchbayCable, type PatchbayGroup,
} from '../../patchbay/patchbay-model'
import { CableMembers } from './patchbay-cable-members'
import { DraftBar } from './patchbay-draft-bar'

afterEach(cleanup)

const team: PatchbayGroup = {
  id: 'team', name: 'Team', description: '', instructions: '', goals: [], requiredIdentities: [],
  members: ['build', 'design', 'lead'].map((name) => ({ name, status: 'IDLE' as const })),
  outJacks: [], checks: [], checkRuns: null,
}
const toTeam = (port: string) => newCable([], 'domain:tasks.out.task_submitted', `group:team.in.${port}`)

function mount(cable: PatchbayCable, disabled = false) {
  const onChange = vi.fn()
  const { container } = render(html`
    <${CableMembers} cable=${cable} groups=${[team]} disabled=${disabled} onChange=${onChange} />`)
  const box = (name: string) => [...container.querySelectorAll('label')]
    .find((label) => label.textContent?.includes(name))!.querySelector('input')!
  return { container, onChange, box }
}

it('names the members a cable reaches, and goes back to every member', () => {
  const every = mount(toTeam('dispatch_one'))
  expect(every.container.querySelector('button')?.getAttribute('aria-pressed')).toBe('true')
  fireEvent.click(every.box('design'))
  expect(every.onChange).toHaveBeenCalledWith({ members: ['design'] })
  cleanup()

  const some = mount({ ...toTeam('dispatch_one'), members: ['design', 'build'] })
  expect(['build', 'design', 'lead'].filter((name) => some.box(name).checked)).toEqual(['build', 'design'])
  fireEvent.click(some.box('design'))
  expect(some.onChange).toHaveBeenLastCalledWith({ members: ['build'] })
  fireEvent.click(some.container.querySelector('button')!)
  expect(some.onChange).toHaveBeenLastCalledWith({ members: null })
})

it('keeps a name the group does not have in view, so it can be taken out', () => {
  const { box, onChange } = mount({ ...toTeam('broadcast'), members: ['former', 'build'] })
  expect(box('former').checked).toBe(true)
  fireEvent.click(box('former'))
  expect(onChange).toHaveBeenCalledWith({ members: ['build'] })
})

it('never empties the list, and says when a quorum cannot be filled', () => {
  const { box, container } = mount({ ...toTeam('quorum:2'), members: ['build'] })
  expect(box('build').disabled).toBe(true)
  expect(container.querySelector('[role="status"]')).not.toBeNull()
  cleanup()
  // Two names are enough to save, but a name outside the group fills no seat.
  const gone = mount({ ...toTeam('quorum:2'), members: ['build', 'former'] })
  expect(gone.container.querySelector('[role="status"]')).not.toBeNull()
  cleanup()
  const filled = mount({ ...toTeam('quorum:2'), members: ['build', 'lead'] })
  expect(filled.container.querySelector('[role="status"]')).toBeNull()
})

it('offers nothing on a cable to one Keeper, and no control on a locked patch', () => {
  const personal = newCable([], 'domain:tasks.out.task_submitted', 'keeper:build.in.inbox')
  expect(mount(personal).container.childElementCount).toBe(0)
  cleanup()
  const locked = mount({ ...toTeam('dispatch_one'), members: ['build'] }, true).container
  expect(locked.querySelector('input, button')).toBeNull()
  expect(locked.textContent).toContain('build')
})

it.each(['broadcast', 'dispatch_one', 'route_owner', 'quorum:2'])(
  'names who takes a signal at %s, never the whole group when some of it is chosen', (port) => {
    const every = toTeam(port)
    const label = (members: readonly string[] | null) => receiverLabel({ ...every, members })
    expect(label(null)).toBe(shortJackLabel(every.toJack))
    expect(label(['build', 'design'])).toMatch(/build.*design/)
    expect(label(['design', 'build'])).toBe(label(['build', 'design']))
    // A long list is shortened, and still told from the whole group.
    expect(label(['build', 'design', 'lead'])).not.toBe(label(null))
    const [chip] = buildFlowSummaryChips([{ ...every, members: ['build', 'design'] }], [team], [])
    expect(chip?.to).toMatch(/build.*design/)
  })

it('tells the draft summary of a changed choice, and not of another order', () => {
  const cable = { ...toTeam('dispatch_one'), members: ['build', 'design'] }
  const stored = { ...createEmptyPatch('p'), revision: 'r1', cables: [cable] }
  const summary = (members: readonly string[] | null) => {
    const draft = { ...stored, cables: [{ ...cable, members }], editBase: { current: stored } }
    const save = { dirty: true, saving: false, disabled: false, note: undefined, onSave: vi.fn() }
    const { container } = render(html`
      <${DraftBar} draft=${draft} stored=${stored} isNew=${false} save=${save} review=${null}
        groups=${new Map()} utilities=${new Map()} undo=${null} feedback=${null} />`)
    return container.querySelector('[role="status"]')?.textContent ?? ''
  }
  expect(summary(['build'])).toContain('받을 구성원')
  expect(summary(['design', 'build'])).not.toContain('받을 구성원')
})

it('saves the names, and leaves them behind when the cable goes to another group', () => {
  const named = { ...toTeam('dispatch_one'), members: ['build', 'design'] }
  const saved = (cable: PatchbayCable) => renderPatchToml({ ...createEmptyPatch('p'), cables: [cable] })
  expect(saved(named)).toContain('members = ["build", "design"]')
  expect(saved(toTeam('dispatch_one'))).not.toContain('members')
  expect(repointed(named, 'group:team.in.broadcast').members).toEqual(['build', 'design'])
  expect(repointed(named, 'group:other.in.dispatch_one').members).toBeNull()
  expect(repointed(named, 'keeper:build.in.inbox').members).toBeNull()
})
