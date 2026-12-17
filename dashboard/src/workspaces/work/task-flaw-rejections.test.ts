// @vitest-environment happy-dom
import { cleanup, render } from '@testing-library/react'
import { afterEach, describe, expect, it } from 'vitest'
import { h } from '../../lib/html'
import { TaskFlawRejectionsSection } from './task-flaw-rejections'
import type { TaskFlaw, TaskFlawProgress, TaskFlawRejection, TaskFlawRejections } from './types'

const flaw = (id: string): TaskFlaw => ({ id, description: `fix ${id}` })

const row = (verificationId: string, flaws: readonly TaskFlaw[], progress: TaskFlawProgress): TaskFlawRejection => ({
  verificationId,
  authorityKind: 'system_llm_agent',
  authorityActor: 'judge-1',
  flaws,
  progress,
  rejectedAt: '2026-12-17T01:00:00Z',
})

const show = (rejections: TaskFlawRejections) => render(h(TaskFlawRejectionsSection, { rejections })).container

afterEach(cleanup)

describe('Work › a Task\'s flaw rejections in its detail', () => {
  it('shows nothing while no rejection named flaws', () => {
    expect(show({ kind: 'read', rows: [] }).textContent).toBe('')
  })

  it('lists each rejection oldest first with its progress, and marks what a rejection that did not shrink added', () => {
    const container = show({
      kind: 'read',
      rows: [
        row('vr-1', [flaw('alt-text'), flaw('contrast')], { kind: 'first' }),
        row('vr-2', [flaw('alt-text')], { kind: 'shrunk' }),
        row('vr-3', [flaw('alt-text'), flaw('focus-order')], { kind: 'not_shrinking', previous: [flaw('alt-text')] }),
      ],
    })
    const rows = [...container.querySelectorAll('[data-testid="task-flaw-rejection"]')]
    expect(rows.map((item) => item.querySelector('.mono')?.textContent)).toEqual(['vr-1', 'vr-2', 'vr-3'])
    expect(rows.map((item) => item.querySelector('.wk-badge')?.textContent))
      .toEqual(['첫 반려', '결함 줄어듦', '결함 줄지 않음'])
    expect(rows[0]?.textContent).toContain('에이전트 judge-1')
    expect(rows[0]?.textContent).toContain('contrast fix contrast')
    expect(container.querySelectorAll('[data-testid="task-flaw-new"]')).toHaveLength(1)
    expect(rows[2]?.querySelector('[data-testid="task-flaw-new"]')?.closest('li')?.textContent)
      .toContain('focus-order')
    expect(rows[2]?.querySelector('[data-testid="task-flaw-baseline"]')?.textContent)
      .toContain('기준 반려의 결함: alt-text')
    expect(rows[0]?.querySelector('[data-testid="task-flaw-baseline"]')).toBeNull()
  })

  it('says the record could not be read instead of showing a short chain', () => {
    const container = show({ kind: 'unreadable' })
    expect(container.querySelector('[data-testid="task-flaw-rejections-unreadable"]')?.textContent)
      .toContain('결함 반려 기록을 읽을 수 없습니다')
    expect(container.querySelector('[data-testid="task-flaw-rejection"]')).toBeNull()
  })
})
