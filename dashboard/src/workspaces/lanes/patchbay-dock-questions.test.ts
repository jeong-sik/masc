// @vitest-environment happy-dom
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { act, cleanup, fireEvent, render } from '@testing-library/react'
import { h } from '../../lib/html'
import type { DockAnswer, DockQuestion } from '../../patchbay/patchbay-dock'
import { PatchbayDockQuestions, type PatchbayDockQuestionsProps } from './patchbay-dock-questions'

const QUESTIONS: readonly DockQuestion[] = [
  { kind: 'text', fieldId: 'name', prompt: 'Keeper 이름', required: true, placeholder: 'scout', suggestions: ['scout', 'reader'], slug: false },
  {
    kind: 'select',
    fieldId: 'in_port',
    prompt: '받음 잭 선택',
    required: true,
    options: [
      { key: 'dispatch_one', label: '구성원 1명' },
      { key: 'broadcast', label: '그룹 전체' },
    ],
    defaultKey: 'dispatch_one',
  },
  { kind: 'number', fieldId: 'quorum', prompt: '합동 인원', required: true, minNumber: 1, defaultNumber: 2 },
  { kind: 'list', fieldId: 'branches', prompt: '분기 이름', required: true, minItems: 2, defaultItems: ['a', 'b'] },
  { kind: 'flag', fieldId: 'exclude_actor', prompt: '보낸 쪽은 빼기', required: false, defaultFlag: true },
  { kind: 'authority', fieldId: 'operator_authority', prompt: '운영자 보호 패치로 바꾸기', required: true, detail: 'in.act 는 운영자 보호 패치에서만 돕니다' },
]

describe('PatchbayDockQuestions', () => {
  let container: HTMLDivElement

  beforeEach(() => {
    container = document.createElement('div')
    document.body.appendChild(container)
  })

  afterEach(() => {
    cleanup()
    container.remove()
  })

  async function mount(props: Partial<PatchbayDockQuestionsProps> = {}) {
    const full: PatchbayDockQuestionsProps = {
      title: 'scout 를 2단에 놓기',
      questions: QUESTIONS,
      rejected: null,
      busy: false,
      onSubmit: () => {},
      onCancel: () => {},
      ...props,
    }
    let show: (ui: ReturnType<typeof h>) => void = () => {}
    await act(async () => {
      const view = render(h(PatchbayDockQuestions, full), { container })
      show = view.rerender
    })
    return async (next: Partial<PatchbayDockQuestionsProps>) => {
      await act(async () => {
        show(h(PatchbayDockQuestions, { ...full, ...next }))
      })
    }
  }

  const input = (fieldId: string) =>
    container.querySelector<HTMLInputElement | HTMLSelectElement>(`[data-testid="pb-dockq-input-${fieldId}"]`)!
  const type = async (fieldId: string, value: string) => {
    await act(async () => {
      fireEvent.input(input(fieldId), { target: { value } })
    })
  }
  const submit = async () => {
    await act(async () => {
      fireEvent.submit(container.querySelector('[data-testid="pb-dock-questions"]')!)
    })
  }

  it('takes nothing typed for another kind of question under the same id', async () => {
    const onSubmit = vi.fn<(answers: readonly DockAnswer[]) => void>()
    const text: DockQuestion = { kind: 'text', fieldId: 'pick', prompt: '이름', required: true, placeholder: '', suggestions: [], slug: false }
    const show = await mount({ questions: [text], onSubmit })
    await type('pick', 'scout')

    // The server asks again under the same id, now as a choice: the field starts over.
    const select: DockQuestion = {
      kind: 'select',
      fieldId: 'pick',
      prompt: '받음 잭 선택',
      required: true,
      options: [{ key: 'dispatch_one', label: '구성원 1명' }],
      defaultKey: 'dispatch_one',
    }
    await show({ questions: [select], onSubmit })
    expect(input('pick').value).toBe('dispatch_one')
    await submit()
    expect(onSubmit.mock.calls.at(-1)).toEqual([[{ kind: 'text', fieldId: 'pick', text: 'dispatch_one' }]])

    // And as a switch: what was typed as text is not sent as a flag's answer.
    const flag: DockQuestion = { kind: 'flag', fieldId: 'pick', prompt: '보낸 쪽은 빼기', required: false, defaultFlag: true }
    await show({ questions: [flag], onSubmit })
    await submit()
    expect(onSubmit.mock.calls.at(-1)).toEqual([[{ kind: 'flag', fieldId: 'pick', flag: true }]])

    // The same kind of question again keeps what was typed.
    await show({ questions: [text], onSubmit })
    expect(input('pick').value).toBe('scout')
  })

  it('answers every question on submit, an untouched one with its default', async () => {
    const onSubmit = vi.fn<(answers: readonly DockAnswer[]) => void>()
    await mount({ onSubmit })
    expect(container.querySelectorAll('.pb-dockq-row')).toHaveLength(6)
    expect(container.querySelector('[data-testid="pb-dockq-exclude_actor"]')?.textContent).toContain('(선택)')
    expect(container.querySelector('[data-testid="pb-dockq-operator_authority"]')?.textContent).toContain('운영자 보호 패치에서만')

    await submit()
    expect(onSubmit).toHaveBeenCalledTimes(1)
    expect(onSubmit.mock.calls[0]![0]).toEqual([
      { kind: 'text', fieldId: 'name', text: '' },
      { kind: 'text', fieldId: 'in_port', text: 'dispatch_one' },
      { kind: 'number', fieldId: 'quorum', number: 2 },
      { kind: 'items', fieldId: 'branches', items: ['a', 'b'] },
      { kind: 'flag', fieldId: 'exclude_actor', flag: true },
      // Agreeing to operator protection is never the default.
      { kind: 'flag', fieldId: 'operator_authority', flag: false },
    ])
  })

  it('sends what the reader typed, trimmed, and a list split at commas', async () => {
    const onSubmit = vi.fn<(answers: readonly DockAnswer[]) => void>()
    await mount({ onSubmit })
    await type('name', '  scout ')
    await act(async () => {
      fireEvent.change(input('in_port'), { target: { value: 'broadcast' } })
    })
    await type('quorum', '3')
    await type('branches', 'x, y ,,z')
    await act(async () => {
      fireEvent.click(input('exclude_actor'))
      fireEvent.click(input('operator_authority'))
    })

    await submit()
    expect(onSubmit.mock.calls[0]![0]).toEqual([
      { kind: 'text', fieldId: 'name', text: 'scout' },
      { kind: 'text', fieldId: 'in_port', text: 'broadcast' },
      { kind: 'number', fieldId: 'quorum', number: 3 },
      { kind: 'items', fieldId: 'branches', items: ['x', 'y', 'z'] },
      { kind: 'flag', fieldId: 'exclude_actor', flag: false },
      { kind: 'flag', fieldId: 'operator_authority', flag: true },
    ])
  })

  it('sends no answer for a number that is not a whole number, so the server says it is missing', async () => {
    const onSubmit = vi.fn<(answers: readonly DockAnswer[]) => void>()
    await mount({ onSubmit, questions: QUESTIONS.slice(2, 3) })
    await type('quorum', '')
    await submit()
    await type('quorum', '2.5')
    await submit()
    expect(onSubmit.mock.calls.map((call) => call[0])).toEqual([[], []])
  })

  it('shows why the answers were not enough: beside the question, or for the drop as a whole', async () => {
    const rerender = await mount({ rejected: { fieldId: 'name', refusal: null, detail: 'missing answer: name' } })
    const row = container.querySelector('[data-testid="pb-dockq-name"]')!
    expect(row.getAttribute('data-wrong')).toBe('true')
    expect(row.querySelector('[role="alert"]')?.textContent).toBe('missing answer: name')
    expect(container.querySelector('[data-testid="pb-dockq-quorum"]')?.getAttribute('data-wrong')).toBe('false')
    expect(container.querySelector('[data-testid="pb-dockq-refused"]')).toBeNull()

    await rerender({ rejected: { fieldId: null, refusal: 'TURNLESS_CYCLE', detail: 'the cable closes a loop no Keeper turn breaks' } })
    expect(container.querySelector('[data-testid="pb-dockq-name"]')?.getAttribute('data-wrong')).toBe('false')
    expect(container.querySelector('[data-testid="pb-dockq-refused"]')?.textContent).toContain('closes a loop')
  })

  it('keeps what was typed when the server comes back with more questions', async () => {
    const onSubmit = vi.fn<(answers: readonly DockAnswer[]) => void>()
    const rerender = await mount({ onSubmit, questions: QUESTIONS.slice(0, 1) })
    await type('name', 'scout')
    await rerender({ onSubmit, questions: [QUESTIONS[0]!, QUESTIONS[4]!] })
    expect(input('name').value).toBe('scout')
    await submit()
    expect(onSubmit.mock.calls[0]![0]).toEqual([
      { kind: 'text', fieldId: 'name', text: 'scout' },
      { kind: 'flag', fieldId: 'exclude_actor', flag: true },
    ])
  })

  it('sends nothing while the answers are on their way, and can be cancelled', async () => {
    const onSubmit = vi.fn()
    const onCancel = vi.fn()
    await mount({ onSubmit, onCancel, busy: true })
    expect(container.querySelector<HTMLButtonElement>('[data-testid="pb-dockq-submit"]')?.disabled).toBe(true)
    expect(input('name').disabled).toBe(true)
    await submit()
    expect(onSubmit).not.toHaveBeenCalled()
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-dockq-cancel"]')!)
    })
    expect(onCancel).toHaveBeenCalledTimes(1)
  })
})
