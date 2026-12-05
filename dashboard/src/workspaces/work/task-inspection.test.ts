import { describe, expect, it } from 'vitest'
import { decodeTaskInspection } from './task-inspection'

const row = { id: 'task-9', title: 'Old work', status: 'done', priority: 2 }

function envelope(fields: Record<string, unknown>): Record<string, unknown> {
  return { schema: 'masc.task-inspection/v1', task_id: 'task-9', task: null, deletion: null, ...fields }
}

describe('decodeTaskInspection', () => {
  it.each(['backlog', 'archive'] as const)('reads the task the %s holds', (observation) => {
    const decoded = decodeTaskInspection(envelope({ observation, task: row }), 'task-9')
    expect(decoded.observation).toBe(observation)
    expect(decoded).toMatchObject({ task: { id: 'task-9', title: 'Old work', status: 'Done' } })
  })

  it('reads a deletion record', () => {
    const deletion = { deletion_id: 'del-1', requested_at: '2026-12-01T00:00:00Z', cleanup: 'required' }
    expect(decodeTaskInspection(envelope({ observation: 'deletion_recorded', deletion }), 'task-9'))
      .toEqual({ observation: 'deletion_recorded', requestedAt: '2026-12-01T00:00:00Z', cleanup: 'required' })
  })

  it('reads a task the workspace does not hold', () => {
    expect(decodeTaskInspection(envelope({ observation: 'not_observed' }), 'task-9'))
      .toEqual({ observation: 'not_observed' })
  })

  it('takes the answer for the trimmed id, the one the server looked up', () => {
    expect(decodeTaskInspection(envelope({ observation: 'archive', task: row }), ' task-9 ').observation)
      .toBe('archive')
  })

  it.each([
    ['a body that is not an object', 'task-9'],
    ['another schema', envelope({ schema: 'masc.task-inspection/v2', observation: 'not_observed' })],
    ['an answer about another task', envelope({ task_id: 'task-10', observation: 'not_observed' })],
    ['a found task with no row', envelope({ observation: 'archive' })],
    ['a found row that is another task', envelope({ observation: 'backlog', task: { ...row, id: 'task-10' } })],
    ['a found row with no status', envelope({ observation: 'archive', task: { id: 'task-9', title: 'Old work' } })],
    ['a deletion with no record', envelope({ observation: 'deletion_recorded' })],
    ['a deletion with no request time', envelope({ observation: 'deletion_recorded', deletion: { cleanup: 'verified' } })],
    ['a deletion with an unknown cleanup', envelope({
      observation: 'deletion_recorded', deletion: { requested_at: '2026-12-01T00:00:00Z', cleanup: 'pending' },
    })],
    ['a location this build does not know', envelope({ observation: 'recovery_copy', task: row })],
    ['no location', envelope({})],
  ])('refuses %s', (_label, raw) => {
    expect(() => decodeTaskInspection(raw, 'task-9')).toThrow()
  })
})
