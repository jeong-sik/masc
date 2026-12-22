// @vitest-environment happy-dom
import { afterEach, describe, expect, it, vi } from 'vitest'
import { cleanup, fireEvent, render, within } from '@testing-library/react'
import { h } from '../../lib/html'
import { ApprovalRules } from './patchbay-approval-rules'
import { patchRequiresOperatorAuthority, renderPatchToml, type PatchbayOutsideTextRule } from './patchbay-model'

afterEach(cleanup)

const policy = {
  readable: true,
  writers: ['guest', 'linked_person', 'addon_outside'],
  effects: ['hands_off', 'runs_code', 'persists'],
}
const rule = { keeper: 'desk', writers: ['guest', 'addon_outside'], ask: ['hands_off'] }

function mount(rules: readonly PatchbayOutsideTextRule[], editable: boolean, readable = true) {
  const onChange = vi.fn()
  const { container } = render(h(ApprovalRules, {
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
    fireEvent.click(view.getByLabelText('외부 애드온'))
    expect(apply.disabled).toBe(true)
    fireEvent.click(view.getByLabelText('다른 주체에게 위임'))
    expect(apply.disabled).toBe(false)
    expect(view.queryByLabelText('네트워크 요청')).toBeNull()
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

  it('changes only the intended row, even when two rules use one Keeper', () => {
    const other = { ...rule, writers: ['linked_person'], ask: ['runs_code'] }
    const { view, onChange } = mount([rule, other], true)
    fireEvent.click(view.getAllByLabelText('저장하거나 변경')[1]!)
    expect(onChange).toHaveBeenLastCalledWith([rule, { ...other, ask: ['runs_code', 'persists'] }])
    fireEvent.click(view.getAllByText('규칙 삭제')[0]!)
    expect(onChange).toHaveBeenLastCalledWith([other])
  })

  it('keeps the policy and the unreadable-state warning visible without edit authority', () => {
    const { view, onChange } = mount([rule], false, false)
    expect(view.getByRole('alert').textContent).toContain('읽지 못했습니다')
    expect(view.getByText(/초대받은 손님/).textContent).toContain('다른 주체에게 위임')
    expect(view.queryByRole('button')).toBeNull()
    expect(onChange).not.toHaveBeenCalled()
  })
})
