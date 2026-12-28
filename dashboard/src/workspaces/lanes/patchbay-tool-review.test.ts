import { cleanup, fireEvent, render } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { inJack, outJack } from '../../lib/patchbay-address'
import { CableStrip } from './patchbay-cable-strip'
import { parseEffectFilter } from '../../patchbay/patchbay-effect-filter'
import { Judges } from './patchbay-judges'
import {
  canConnectJacks,
  createEmptyPatch,
  newCable,
  parseInJack,
  parseOutJack,
  patchRequiresOperatorAuthority,
  renderPatchToml,
  type PatchbayCable,
  type PatchbayJudge,
} from '../../patchbay/patchbay-model'
import { traceCablePulse } from './patchbay-signal-flow'

// A Keeper's tool call goes to a judge the patch declares before it runs.
const toolInput = outJack('keeper:imp', 'tool_input')
const toolRun = inJack('keeper:imp', 'tool_run')
const plugged = newCable([], toolInput, toolRun)

const judge = (id: string, order: string | null = null): PatchbayJudge => ({ id, order, instructions: 'Stop a wrong post.' })

describe('a tool-review cable', () => {
  it('joins one Keeper\'s tool call to the run of that call, and nothing else', () => {
    expect(parseOutJack(toolInput)?.port).toEqual({ kind: 'tool_input' })
    expect(parseInJack(toolRun)?.port).toEqual({ kind: 'tool_run' })
    expect(parseOutJack(outJack('group:builders', 'tool_input'))).toBeNull()
    expect(parseInJack(inJack('group:builders', 'tool_run'))).toBeNull()
    expect(canConnectJacks(toolInput, toolRun)).toEqual({ ok: true })
    for (const [from, to] of [
      [toolInput, inJack('keeper:other', 'tool_run')],
      [toolInput, inJack('keeper:imp', 'inbox')],
      [toolInput, inJack('keeper:imp', 'connector_reply')],
      [toolInput, inJack('walk:check', 'run')],
      [outJack('keeper:imp', 'turn_closed'), toolRun],
      [outJack('keeper:imp', 'connector_answer'), toolRun],
    ] as const) expect(canConnectJacks(from, to).ok, `${from} → ${to}`).toBe(false)
  })

  it('takes an operator\'s patch, a person\'s own Keeper or not', () => {
    expect(canConnectJacks(toolInput, toolRun, [], [], { isAdmin: false, owned: true }))
      .toEqual({ ok: false, reason: 'operator_authority_required' })
    expect(patchRequiresOperatorAuthority({ operatorAuthority: false, access: { editable: true, deletable: true, owner: { id: 'user-1', mine: true } }, cables: [plugged] })).toBe(true)
    expect(patchRequiresOperatorAuthority({ operatorAuthority: false, cables: [], judges: [judge('check')] })).toBe(true)
    expect(patchRequiresOperatorAuthority({ operatorAuthority: false, cables: [], judges: [] })).toBe(false)
  })

  it('writes the judge and the kinds of call, and an empty judge until one is chosen', () => {
    const toml = (cable: PatchbayCable) => renderPatchToml({ ...createEmptyPatch('check'), cables: [cable] })
    // The server refuses this line and says a judge is missing.
    expect(toml(plugged)).toContain('judge = ""')
    const chosen = toml({ ...plugged, judge: 'check', whenFilter: 'effect:posts_elsewhere,writes_outside' })
    expect(chosen).toContain('judge = "check"')
    expect(chosen).toContain('when = "effect:posts_elsewhere,writes_outside"')
    expect(chosen).not.toContain('review =')
  })

  it('writes every judge of the patch, and a model order only where one is chosen', () => {
    const toml = renderPatchToml({ ...createEmptyPatch('check'), judges: [judge('a'), judge('b', 'careful')] })
    const tables = toml.split('[[judges]]').slice(1).map((table) => table.trim().split('\n').filter((line) => line !== ''))
    expect(tables).toEqual([
      ['id = "a"', 'instructions = "Stop a wrong post."'],
      ['id = "b"', 'order = "careful"', 'instructions = "Stop a wrong post."'],
    ])
  })

  it('says that the judges are none only when their removal is deliberate', () => {
    const stored = { ...createEmptyPatch('check'), revision: 'r1', judges: [judge('a')] }
    const emptied = { ...stored, judges: [], editBase: { current: stored } }
    // The server refuses a save that leaves its stored judges out without a word.
    expect(renderPatchToml(emptied)).not.toMatch(/^judges/mu)
    expect(renderPatchToml({ ...emptied, clearedJudges: true })).toMatch(/^judges = \[\]\n\n\[patch\]/u)
    const rule = { keeper: 'imp', writers: ['guest'], ask: ['runs_code'] }
    const both = {
      ...emptied, clearedJudges: true, clearedOutsideText: true, outsideText: [],
      editBase: { current: { ...stored, outsideText: [rule] } },
    }
    expect(renderPatchToml(both)).toMatch(/^outside_text = \[\]\njudges = \[\]\n\n\[patch\]/u)
    // A new patch, or one put back to having a judge, has nothing to clear.
    expect(renderPatchToml({ ...emptied, clearedJudges: true, editBase: { current: null } })).not.toMatch(/^judges/mu)
    expect(renderPatchToml({ ...emptied, clearedJudges: true, judges: [judge('b')] })).not.toMatch(/^judges/mu)
  })

  it('ends the pass preview at the run: the call runs inside its own turn', () => {
    const cables = [plugged, { ...newCable([plugged], outJack('keeper:imp', 'turn_closed'), inJack('keeper:b-1', 'inbox')) }]
    expect(traceCablePulse(plugged.id, cables, []).hops.map((hop) => hop.cableId)).toEqual([plugged.id])
  })
})

describe('the kinds of call a cable takes', () => {
  it('reads every kind, a list of kinds, and refuses a line the server refuses', () => {
    expect(parseEffectFilter('any')).toEqual({ kind: 'every' })
    expect(parseEffectFilter('effect:runs_code,persists')).toEqual({ kind: 'these', effects: ['runs_code', 'persists'] })
    for (const raw of ['effect:', 'effect:runs_code,', 'effect:persists,persists', 'writer:guest']) {
      expect(parseEffectFilter(raw), raw).toEqual({ kind: 'unreadable' })
    }
  })
})

describe('the settings of a tool-review cable', () => {
  afterEach(cleanup)

  const mount = (cable: PatchbayCable, judges: readonly PatchbayJudge[]) => {
    const onChange = vi.fn()
    const { container } = render(html`<${CableStrip}
      cable=${cable} locked=${false} walks=${[]} judges=${judges} tools=${[]} writers=${[]}
      effects=${['posts_elsewhere', 'writes_outside', 'runs_code']}
      slackChannels=${undefined} channelNames=${new Map()}
      gateChoices=${{ groups: [], goalFilterIds: [], goalTitleById: new Map() }}
      gateContext=${{ groups: [] }}
      groupNameById=${new Map()} utilById=${new Map()} nowSec=${0} passages=${null} walkthroughTarget=${null}
      onChange=${onChange} onPreview=${vi.fn()} onUnplug=${vi.fn()} onClose=${vi.fn()}
    />`)
    return {
      onChange,
      chosen: container.querySelector<HTMLSelectElement>('[data-testid="pb-cable-judge"]')!,
      kinds: [...container.querySelectorAll<HTMLInputElement>('[data-testid="pb-cable-effects"] input')],
    }
  }

  it('offers the judges of the patch, and marks a cable with none chosen', () => {
    const { onChange, chosen } = mount(plugged, [judge('check'), judge('strict')])
    expect([...chosen.options].map((option) => option.value)).toEqual(['', 'check', 'strict'])
    expect(chosen.getAttribute('aria-invalid')).toBe('true')
    fireEvent.change(chosen, { target: { value: 'check' } })
    expect(onChange).toHaveBeenCalledWith({ judge: 'check' })
  })

  it('keeps the name of a judge the patch no longer has in view, marked as missing', () => {
    const { chosen } = mount({ ...plugged, judge: 'gone' }, [judge('check')])
    expect(chosen.value).toBe('gone')
    expect(chosen.getAttribute('aria-invalid')).toBe('true')
  })

  it('writes the chosen kinds in the server\'s order and never an empty choice', () => {
    const { onChange, kinds } = mount({ ...plugged, whenFilter: 'effect:runs_code' }, [judge('check')])
    // Taking out the last kind would write `effect:`, which names none.
    expect(kinds.map((box) => [box.checked, box.disabled])).toEqual([[false, false], [false, false], [true, true]])
    fireEvent.click(kinds[0]!)
    expect(onChange).toHaveBeenCalledWith({ whenFilter: 'effect:posts_elsewhere,runs_code' })
  })
})

describe('the judges of a patch', () => {
  afterEach(cleanup)

  const mount = (judges: readonly PatchbayJudge[], editable = true) => {
    const onChange = vi.fn()
    const { container } = render(html`<${Judges} judges=${judges} editable=${editable} onChange=${onChange} />`)
    const at = <E extends Element>(testId: string) => container.querySelector<E>(`[data-testid="${testId}"]`)!
    return { onChange, container, at }
  }

  it('adds a judge once it has a free id and instructions', () => {
    const { onChange, at } = mount([judge('check')])
    fireEvent.click(at('pb-judge-start'))
    const add = at<HTMLButtonElement>('pb-judge-add')
    expect(add.disabled).toBe(true)
    const [, instructions] = document.querySelectorAll('[data-testid="pb-judge-instructions"]')
    fireEvent.input(instructions!, { target: { value: 'Stop a wrong post.' } })
    expect(add.disabled).toBe(false)
    for (const id of ['check', 'Not a slug', '']) {
      fireEvent.input(at('pb-judge-id'), { target: { value: id } })
      expect(add.disabled, id).toBe(true)
    }
    fireEvent.input(at('pb-judge-id'), { target: { value: 'strict' } })
    fireEvent.click(add)
    expect(onChange).toHaveBeenCalledWith([judge('check'), judge('strict')])
  })

  it('changes one judge and leaves the others as they are', () => {
    const { onChange, container } = mount([judge('check'), judge('strict', 'careful')])
    fireEvent.input(container.querySelector('[data-testid="pb-judge-instructions"]')!, { target: { value: 'Ask me.' } })
    expect(onChange).toHaveBeenLastCalledWith([{ ...judge('check'), instructions: 'Ask me.' }, judge('strict', 'careful')])
    // The saved order stays chosen though this screen has not read the orders.
    const orders = container.querySelectorAll<HTMLSelectElement>('[data-testid="pb-judge-order"]')
    expect(orders[1]!.value).toBe('careful')
    fireEvent.change(orders[1]!, { target: { value: '' } })
    expect(onChange).toHaveBeenLastCalledWith([judge('check'), judge('strict')])
  })

  it('shows a reader what a judge is told, with nothing to change', () => {
    const { container } = mount([judge('check')], false)
    expect(container.textContent).toContain('Stop a wrong post.')
    expect(container.querySelectorAll('button, select, textarea, input')).toHaveLength(0)
  })
})
