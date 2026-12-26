// @vitest-environment happy-dom
import { afterEach, describe, expect, it, vi } from 'vitest'
import { cleanup, fireEvent, render, within } from '@testing-library/react'
import { h } from '../../lib/html'
import { ApprovalRules, useApprovalEntry } from './patchbay-approval-rules'
import { patchRequiresOperatorAuthority, renderPatchToml, type PatchbayOutsideTextRule } from '../../patchbay/patchbay-model'

afterEach(cleanup)

const policy = {
  readable: true,
  problems: [],
  writers: ['guest', 'linked_person', 'addon_outside'],
  effects: ['hands_off', 'runs_code', 'persists'],
}
const rule = { keeper: 'desk', writers: ['guest', 'addon_outside'], ask: ['hands_off'] }

function Editor(props: Omit<Parameters<typeof ApprovalRules>[0], 'entry'>) {
  const entry = useApprovalEntry('test')
  return h(ApprovalRules, { ...props, entry })
}

function mount(rules: readonly PatchbayOutsideTextRule[], editable: boolean, readable = true) {
  const onChange = vi.fn()
  const { container } = render(h(Editor, {
    keepers: ['desk', 'lab'], rules, enabled: true, policy: { ...policy, readable }, editable, onChange,
  }))
  const view = within(container)
  fireEvent.click(container.querySelector('summary')!)
  return { view, onChange }
}

describe('Patchbay tool approval', () => {
  it('selects writer and effect independently using the names served by the host', () => {
    const { view, onChange } = mount([], true)
    fireEvent.click(view.getByText('승인 규칙 추가'))
    const apply = view.getByText('패치에 추가') as HTMLButtonElement
    expect(apply.disabled).toBe(true)
    fireEvent.change(view.getByRole('combobox'), { target: { value: 'desk' } })
    fireEvent.click(view.getByLabelText('초대받은 손님'))
    fireEvent.click(view.getByLabelText('외부 Add-on'))
    expect(apply.disabled).toBe(true)
    fireEvent.click(view.getByLabelText('다른 주체에게 위임'))
    expect(apply.disabled).toBe(false)
    expect(view.queryByLabelText('네트워크 요청')).toBeNull()
    expect(view.queryByRole('note')).toBeNull()
    fireEvent.click(apply)
    expect(onChange).toHaveBeenCalledWith([rule])
    const patch = {
      id: 'desk', name: 'Desk', description: '', enabled: true, operatorAuthority: false,
      utilities: [], walks: [], cables: [], toml: '', outsideText: [rule],
    }
    expect(patchRequiresOperatorAuthority(patch)).toBe(true)
    expect(renderPatchToml(patch)).toContain('operator_authority = true')
    expect(renderPatchToml(patch)).toContain('writers = ["guest", "addon_outside"]')
    expect(renderPatchToml({ ...patch, outsideText: [] })).not.toContain('[[outside_text]]')
  })

  it('explains the scope of unattributed history per rule without changing the selected writers', () => {
    const writers = [...policy.writers, 'unknown']
    const other = { ...rule, writers: ['unknown'], ask: ['runs_code'] }
    const onChange = vi.fn()
    const editor = (rules: readonly PatchbayOutsideTextRule[]) => h(Editor, {
      keepers: ['desk'], rules, enabled: true, policy: { ...policy, writers }, editable: true, onChange,
    })
    const { container, rerender } = render(editor([rule, other]))
    const view = within(container)
    fireEvent.click(container.querySelector('summary')!)
    const excluded = view.getByRole('checkbox', {
      name: '글쓴이 미확인', checked: false, description: /이전 대화.*손님/,
    })
    const selected = { name: '글쓴이 미확인', checked: true, description: /이전 대화.*내가 한 요청/ }
    const included = view.getByRole('checkbox', selected)
    expect(onChange).not.toHaveBeenCalled()
    fireEvent.click(excluded)
    const updated = [{ ...rule, writers: [...rule.writers, 'unknown'] }, other]
    expect(onChange).toHaveBeenCalledWith(updated)
    rerender(editor(updated))
    expect(view.getAllByRole('checkbox', selected)).toEqual([excluded, included])
  })

  it('tracks an explicit Keeper choice across roster refreshes, only while the form is editable', () => {
    const onChange = vi.fn()
    let field: HTMLSelectElement | null = null
    const pendingField = (input: HTMLSelectElement | null) => { field = input }
    const editor = (keepers: string[], editable = true) => h(Editor, {
      keepers, rules: [rule], enabled: false, policy, editable, pendingField, onChange,
    })
    const { container, rerender } = render(editor(['desk', 'lab']))
    const view = within(container)
    fireEvent.click(container.querySelector('summary')!)
    fireEvent.click(view.getByText('승인 규칙 추가'))
    const choice = view.getAllByRole('combobox')[1]!
    expect(field).toBeNull()
    fireEvent.change(choice, { target: { value: 'lab' } })
    expect(field).toBe(choice)
    rerender(editor(['lab']))
    expect(field).toBe(choice)
    rerender(editor(['lab'], false))
    expect(field).toBeNull()
    expect(view.queryByRole('combobox')).toBeNull()
    expect(onChange).not.toHaveBeenCalled()
  })

  it('changes only the intended row, even when two rules use one Keeper', () => {
    const other = { ...rule, writers: ['linked_person'], ask: ['runs_code'] }
    const { view, onChange } = mount([rule, other], true)
    fireEvent.click(view.getAllByLabelText('저장하거나 변경')[1]!)
    expect(onChange).toHaveBeenLastCalledWith([rule, { ...other, ask: ['runs_code', 'persists'] }])
    fireEvent.click(view.getAllByText('규칙 삭제')[0]!)
    expect(onChange).toHaveBeenLastCalledWith([other])
  })

  it('keeps the policy visible without edit authority', () => {
    const { view, onChange } = mount([rule], false, false)
    expect(view.getByText(/초대받은 손님/).textContent).toContain('다른 주체에게 위임')
    expect(view.queryByRole('button')).toBeNull()
    expect(onChange).not.toHaveBeenCalled()
  })
})
