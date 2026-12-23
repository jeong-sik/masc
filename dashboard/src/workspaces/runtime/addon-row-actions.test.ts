import { html } from '../../lib/html'
import { cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { AddonRowActions, fillFromRow, rowActionsOf } from './addon-row-actions'
import type { LaneAddonInstanceRow } from './types'

// The shapes operator-quiz declares (addons/operator-quiz/lane.toml) and its worker advertises.
const text = { type: 'string' }
const schema = { type: 'object', oneOf: [
  { type: 'object', additionalProperties: false, required: ['kind', 'questions'],
    properties: { kind: { ...text, const: 'compose' }, questions: { type: 'integer', minimum: 1 } } },
  { type: 'object', additionalProperties: false, required: ['kind', 'ask_id', 'question_id', 'note'],
    properties: { kind: { ...text, const: 'dispute' }, ask_id: text, question_id: text, note: { ...text, minLength: 1 } } },
] }
const dispute = {
  lane_id: 'quiz/questions', label: 'Dispute this grade', fixed: { kind: 'dispute' },
  from_row: { ask_id: ['dispute', 'ask_id'], question_id: ['dispute', 'question_id'] },
}
const offered = { index: 0, offered: { branch: 1, human: [{ name: 'note', required: true }] } }

const instance = (actions: unknown, row_actions: unknown): LaneAddonInstanceRow => ({
  instance_id: 'i1', addon_id: 'operator-quiz', title: 'Quiz', revision: '1', incarnation: 'n1', run_id: 'r',
  runtime_presence: 'live', phase: { kind: 'attached' }, observation_seq: 1, rows_count: 2, action_schema: schema,
  package: { presentation: { description: null, readings: [], actions } }, row_actions,
})
const row = (id: string, title: string, fields: Record<string, unknown>) =>
  ({ id, lane_id: 'i1/quiz/questions', title, observed_at: 1, fields })
const answered = row('q1', 'Answered', { dispute: { ask_id: 'ask-1', question_id: 'q-1' } })

const show = (over: { instance?: LaneAddonInstanceRow; rows?: unknown[]; send?: ReturnType<typeof vi.fn>; schema?: unknown }) => {
  const send = over.send ?? vi.fn(async () => null)
  const view = (rows: unknown[]) => html`<${AddonRowActions} instance=${over.instance ?? instance([dispute], [offered])}
    schema=${over.schema ?? schema} rows=${rows} unavailable=${null} send=${send} />`
  const { rerender } = render(view(over.rows ?? [answered]))
  return { send, refresh: (rows: unknown[]) => rerender(view(rows)) }
}
const openForm = () => {
  fireEvent.click(screen.getByRole('button', { name: 'Dispute this grade' }))
  return screen.getByRole('dialog').querySelector<HTMLInputElement>('[name="note"]')!
}
const sendForm = () => fireEvent.click(screen.getByRole('dialog').querySelector('.btn-primary')!)
afterEach(cleanup)

describe('rowActionsOf', () => {
  it('pairs each declared action with the verdict at its position', () => {
    expect(rowActionsOf(instance(undefined, undefined))).toEqual({ kind: 'none' })
    expect(rowActionsOf(instance([dispute], null))).toEqual({ kind: 'waiting' })
    expect(rowActionsOf(instance([dispute], [offered]))).toMatchObject({
      kind: 'judged', actions: [{ laneId: 'quiz/questions', verdict: { kind: 'offered', branch: 1 } }],
    })
  })

  it('refuses verdicts that do not line up with the declaration', () => {
    for (const verdicts of [undefined, [], [{ ...offered, index: 1 }], [{ index: 0 }],
      [{ index: 0, offered: { branch: -1, human: [] } }]]) {
      expect(rowActionsOf(instance([dispute], verdicts))).toEqual({ kind: 'unreadable' })
    }
  })
})

describe('fillFromRow', () => {
  const judged = rowActionsOf(instance([dispute], [offered]))
  const action = judged.kind === 'judged' ? judged.actions[0]! : null!

  it('locks the fixed and row values', () => {
    expect(fillFromRow(schema, action, answered.fields)).toEqual({
      kind: 'ready', variant: schema.oneOf[1], locked: { kind: 'dispute', ask_id: 'ask-1', question_id: 'q-1' },
    })
  })

  it('tells a row that offers nothing now from a value the package got wrong', () => {
    const reasons = [{}, { dispute: null }, { dispute: 'x' }, { dispute: { ask_id: 2 ** 53, question_id: 'q' } }]
      .map((fields) => fillFromRow(schema, action, fields)).map((offer) => offer.kind === 'blocked' ? offer.reason : null)
    expect(reasons.every((reason) => reason !== null)).toBe(true)
    expect(reasons[0]).not.toBe(reasons[1])
    expect(reasons[1]).toBe(reasons[2])
  })

  it('offers nothing after a refused verdict or an alternative the schema does not have', () => {
    expect(fillFromRow(schema, { ...action, verdict: { kind: 'refused' } }, answered.fields).kind).toBe('blocked')
    expect(fillFromRow(schema, { ...action, verdict: { kind: 'offered', branch: 2 } }, answered.fields).kind).toBe('blocked')
  })
})

describe('AddonRowActions', () => {
  it('asks only for the members left and sends them with the row values', async () => {
    const { send } = show({ rows: [row('q0', 'Waiting', {}), answered] })
    const buttons = screen.getAllByRole<HTMLButtonElement>('button', { name: 'Dispute this grade' })
    expect(buttons.map((button) => button.disabled)).toEqual([true, false])
    buttons[1]!.focus()
    fireEvent.click(buttons[1]!)
    const dialog = screen.getByRole('dialog')
    expect([...dialog.querySelectorAll('input, select, textarea')].map((field) => field.getAttribute('name'))).toEqual(['note'])
    expect(send).not.toHaveBeenCalled()
    fireEvent.input(dialog.querySelector('[name="note"]')!, { target: { value: 'The answer covers it' } })
    fireEvent.click(dialog.querySelector('.btn-primary')!)
    await waitFor(() => expect(screen.queryByRole('dialog')).toBeNull())
    expect(document.activeElement).toBe(buttons[1])
    expect(send.mock.calls).toEqual([[{ kind: 'dispute', ask_id: 'ask-1', question_id: 'q-1', note: 'The answer covers it' }]])
  })

  it('keeps what was typed when the server refuses', async () => {
    show({ send: vi.fn(async () => 'refused by the server') })
    const note = openForm()
    fireEvent.input(note, { target: { value: 'typed' } })
    sendForm()
    await waitFor(() => expect(screen.getByRole('alert').textContent).toBe('refused by the server'))
    expect(note.isConnected && note.value).toBe('typed')
  })

  it('does not send a required text left blank', async () => {
    const { send } = show({})
    openForm()
    sendForm()
    await waitFor(() => expect(screen.getByRole('alert')).toBeTruthy())
    expect(send).not.toHaveBeenCalled()
  })

  it('sends after a refresh only while the row still offers the same values', async () => {
    const { send, refresh } = show({})
    const note = openForm()
    fireEvent.input(note, { target: { value: 'typed' } })
    for (const rows of [[], [row('q1', 'Answered', {})], [row('q2', 'Other', { dispute: { ask_id: 'ask-2', question_id: 'q-1' } })]]) {
      refresh(rows)
      sendForm()
      await waitFor(() => expect(screen.getByRole('alert')).toBeTruthy())
    }
    expect(send).not.toHaveBeenCalled()
    // The next observation gives the same question a new row id.
    refresh([{ ...answered, id: 'q1-next' }])
    expect(note.isConnected && note.value).toBe('typed')
    sendForm()
    await waitFor(() => expect(send).toHaveBeenCalledTimes(1))
  })

  it('sends an action with nothing left to fill once, after the operator confirms it', async () => {
    // One closed object, so the verdict names no alternative.
    const single = { type: 'object', additionalProperties: false, required: ['action_id', 'revision'],
      properties: { action_id: { ...text, enum: ['request_preview', 'disconnect'] }, revision: { type: 'integer' } } }
    const disconnect = { lane_id: 'quiz/questions', label: '연결 해제 요청', fixed: { action_id: 'disconnect' }, from_row: { revision: ['revision'] } }
    const { send } = show({ schema: single, rows: [row('c', 'Camera', { revision: 0 })],
      instance: instance([disconnect], [{ index: 0, offered: { branch: null, human: [] } }]) })
    fireEvent.click(screen.getByRole('button', { name: '연결 해제 요청' }))
    expect(send).not.toHaveBeenCalled()
    sendForm()
    sendForm()
    await waitFor(() => expect(send.mock.calls).toEqual([[{ action_id: 'disconnect', revision: 0 }]]))
  })
})
