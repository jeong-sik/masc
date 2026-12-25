// @vitest-environment jsdom

import { cleanup, fireEvent, render } from '@testing-library/react'
import { html } from '../../lib/html'
import { afterEach, describe, expect, it, vi } from 'vitest'
import {
  KeeperChatQueueStrip,
  QUEUE_AUTO_COLLAPSE_COUNT,
  compactSingleLineMessage,
  formatQueueAge,
} from './keeper-chat-queue-strip'
import type { QueuedChatOperation } from './types'

function makeOp(idx: number, overrides: Partial<QueuedChatOperation> = {}): QueuedChatOperation {
  return {
    operationId: `op-queued-${idx}-abcdef123456`,
    sequence: String(idx),
    createdAt: 1_800_000_000 - (10 - idx) * 60,
    message: `리뷰 요청 #${idx}: PR #5639${idx} 확인 부탁드립니다`,
    written: `리뷰 요청 #${idx}: PR #5639${idx} 확인 부탁드립니다`,
    isSideQuestion: false,
    attachments: [],
    writer: null,
    state: 'Queued',
    ...overrides,
  }
}

afterEach(() => {
  cleanup()
})

describe('KeeperChatQueueStrip (Option A + Pattern Atlas)', () => {
  it('formats single-line message previews and relative ages honestly', () => {
    expect(compactSingleLineMessage('첫 줄\n  둘째 줄\t셋째')).toBe('첫 줄 둘째 줄 셋째')
    expect(formatQueueAge(0, 1_800_000_000)).toBeNull()
    expect(formatQueueAge(1_800_000_000 - 2, 1_800_000_000)).toBe('방금')
    expect(formatQueueAge(1_800_000_000 - 240, 1_800_000_000)).toBe('4m 00s')
    // Also handles millisecond timestamps gracefully
    expect(formatQueueAge((1_800_000_000 - 120) * 1000, 1_800_000_000)).toBe('2m 00s')
  })

  it('starts expanded for small queues (1..3 items), hides move-to-end on the last item, and wires actions', () => {
    const onRunNext = vi.fn()
    const onMoveToEnd = vi.fn()
    const onCancel = vi.fn()
    const onRefresh = vi.fn()
    const ops = [makeOp(1), makeOp(2)]

    const view = render(html`
      <${KeeperChatQueueStrip}
        keeperName="code-reviewer"
        queuedOps=${ops}
        queueState="ready"
        refreshing=${false}
        canAdminLocalChat=${true}
        nowUnix=${1_800_000_000}
        onRefresh=${onRefresh}
        onRunNext=${onRunNext}
        onMoveToEnd=${onMoveToEnd}
        onCancel=${onCancel}
      />
    `)

    const strip = view.getByTestId('chat-queue-strip')
    expect(strip.getAttribute('data-expanded')).toBe('false')
    fireEvent.click(view.getByTestId('chat-queue-toggle'))
    expect(strip.getAttribute('data-expanded')).toBe('true')
    expect(view.getAllByTestId('chat-queue-item')).toHaveLength(2)

    // Only item #1 has "뒤로" — item #2 is already last
    expect(view.getAllByRole('button', { name: '뒤로' })).toHaveLength(1)
    expect(view.getAllByRole('button', { name: '지금 실행' })).toHaveLength(2)
    expect(view.getAllByRole('button', { name: '취소' })).toHaveLength(2)

    fireEvent.click(view.getAllByRole('button', { name: '지금 실행' })[0]!)
    expect(onRunNext).toHaveBeenCalledWith(ops[0]!.operationId)

    fireEvent.click(view.getAllByRole('button', { name: '뒤로' })[0]!)
    expect(onMoveToEnd).toHaveBeenCalledWith(ops[0]!.operationId)

    fireEvent.click(view.getAllByRole('button', { name: '취소' })[1]!)
    expect(onCancel).toHaveBeenCalledWith(ops[1])

    fireEvent.click(view.getByRole('button', { name: '대기열 새로고침' }))
    expect(onRefresh).toHaveBeenCalledTimes(1)
  })

  it('starts collapsed to a 1-line summary bar for 4+ items and expands/collapses on toggle', () => {
    const ops = Array.from({ length: QUEUE_AUTO_COLLAPSE_COUNT + 3 }, (_, i) => makeOp(i + 1))

    const view = render(html`
      <${KeeperChatQueueStrip}
        keeperName="code-reviewer"
        queuedOps=${ops}
        queueState="ready"
        refreshing=${false}
        canAdminLocalChat=${true}
        nowUnix=${1_800_000_000}
        onRefresh=${vi.fn()}
        onRunNext=${vi.fn()}
        onMoveToEnd=${vi.fn()}
        onCancel=${vi.fn()}
      />
    `)

    const strip = view.getByTestId('chat-queue-strip')
    expect(strip.getAttribute('data-expanded')).toBe('false')
    expect(view.queryByTestId('chat-queue-rows')).toBeNull()
    // Summary bar shows count, next-up preview, +N remaining, and oldest age
    expect(strip.textContent).toContain(`대화 대기열 ${ops.length}건`)
    expect(strip.textContent).toContain('#1')
    expect(strip.textContent).toContain('PR #56391')
    expect(strip.textContent).toContain(`+${ops.length - 1}`)
    expect(strip.textContent).toContain('최장 9m')

    // Click toggle to expand and check aria-controls wiring
    const toggleBtn = view.getByTestId('chat-queue-toggle')
    fireEvent.click(toggleBtn)
    expect(strip.getAttribute('data-expanded')).toBe('true')
    const rowsEl = view.getByTestId('chat-queue-rows')
    expect(rowsEl.id).toBeTruthy()
    expect(toggleBtn.getAttribute('aria-controls')).toBe(rowsEl.id)
    expect(view.getAllByTestId('chat-queue-item')).toHaveLength(ops.length)

    // Click ⋯ detail toggle on item #1 to reveal full message, sequence, and operationId
    const moreBtn = view.getAllByRole('button', { name: '대기 항목 상세' })[0]!
    fireEvent.click(moreBtn)
    const detail = view.getByTestId('chat-queue-detail')
    expect(detail.id).toBeTruthy()
    expect(moreBtn.getAttribute('aria-controls')).toBe(detail.id)
    expect(detail.querySelector('.kp-queue-detail-body')?.getAttribute('tabindex')).toBe('0')
    expect(detail.textContent).toContain(ops[0]!.message)
    expect(detail.textContent).toContain(`seq:${ops[0]!.sequence}`)
    expect(detail.textContent).toContain('메시지 복사')
    expect(detail.textContent).toContain('ID 복사')
  })

  it('uses live clock when nowUnix is omitted and collapses immediately when queue drains to empty', () => {
    const recentOp = makeOp(1, { createdAt: Math.floor(Date.now() / 1000) - 90 })
    const view = render(html`
      <${KeeperChatQueueStrip}
        keeperName="code-reviewer"
        queuedOps=${[recentOp]}
        queueState="ready"
        refreshing=${false}
        canAdminLocalChat=${true}
        onRefresh=${vi.fn()}
        onRunNext=${vi.fn()}
        onMoveToEnd=${vi.fn()}
        onCancel=${vi.fn()}
      />
    `)

    const strip = view.getByTestId('chat-queue-strip')
    expect(strip.getAttribute('data-expanded')).toBe('false')
    expect(strip.textContent).toContain('최장 1m')
    fireEvent.click(view.getByTestId('chat-queue-toggle'))
    expect(strip.getAttribute('data-expanded')).toBe('true')

    // Draining the queue clears data-expanded synchronously on render
    view.rerender(html`
      <${KeeperChatQueueStrip}
        keeperName="code-reviewer"
        queuedOps=${[]}
        queueState="error"
        refreshing=${false}
        canAdminLocalChat=${true}
        onRefresh=${vi.fn()}
        onRunNext=${vi.fn()}
        onMoveToEnd=${vi.fn()}
        onCancel=${vi.fn()}
      />
    `)
    expect(view.getByTestId('chat-queue-strip').getAttribute('data-expanded')).toBe('false')
    expect(view.queryByTestId('chat-queue-rows')).toBeNull()
  })

  it('disables row mutation buttons when queue state is error or refreshing', () => {
    const ops = [makeOp(1)]
    const view = render(html`
      <${KeeperChatQueueStrip}
        keeperName="code-reviewer"
        queuedOps=${ops}
        queueState="error"
        refreshing=${false}
        errorMessage="503"
        canAdminLocalChat=${true}
        nowUnix=${1_800_000_000}
        onRefresh=${vi.fn()}
        onRunNext=${vi.fn()}
        onMoveToEnd=${vi.fn()}
        onCancel=${vi.fn()}
      />
    `)

    expect(view.getByText('이전에 조회한 대기열입니다.')).toBeTruthy()
    fireEvent.click(view.getByTestId('chat-queue-toggle'))
    expect(view.getByRole('button', { name: '지금 실행' }).hasAttribute('disabled')).toBe(true)
    expect(view.getByRole('button', { name: '취소' }).hasAttribute('disabled')).toBe(true)
  })

  it('keeps expanded drawer & stable detailId across 3->4 arrivals, handles whitespace messages, and surfaces mutating/mutationError inline', () => {
    const ops3 = [makeOp(1, { message: '   \n\t  ' }), makeOp(2), makeOp(3)]
    const view = render(html`
      <${KeeperChatQueueStrip}
        keeperName="code-reviewer"
        queuedOps=${ops3}
        queueState="ready"
        refreshing=${false}
        mutating=${true}
        mutationError="대기열 작업 실패: 409 Conflict"
        canAdminLocalChat=${true}
        nowUnix=${1_800_000_000}
        onRefresh=${vi.fn()}
        onRunNext=${vi.fn()}
        onMoveToEnd=${vi.fn()}
        onCancel=${vi.fn()}
      />
    `)

    // Expand the default-collapsed strip before checking item rows & detail drawer stability
    fireEvent.click(view.getByTestId('chat-queue-toggle'))
    // Whitespace-only message falls back to operationId cleanly
    expect(view.getAllByTestId('chat-queue-item')[0]!.textContent).toContain(ops3[0]!.operationId)
    // Mutation error renders inline with role="alert" and mutating disables row buttons
    expect(view.getByTestId('chat-queue-mutation-error').textContent).toContain('409 Conflict')
    expect(view.getAllByRole('button', { name: '취소' })[0]!.hasAttribute('disabled')).toBe(true)

    // Open detail on item #2 and capture its stable detailId + full selectable operationId
    fireEvent.click(view.getAllByRole('button', { name: '대기 항목 상세' })[1]!)
    const initialDetailId = view.getByTestId('chat-queue-detail').id
    expect(view.getByTestId('chat-queue-detail-id').textContent).toBe(ops3[1]!.operationId)

    // Live 3 -> 4 item arrival MUST NOT auto-collapse the open list/detail drawer
    const ops4 = [...ops3, makeOp(4)]
    view.rerender(html`
      <${KeeperChatQueueStrip}
        keeperName="code-reviewer"
        queuedOps=${ops4}
        queueState="ready"
        refreshing=${false}
        canAdminLocalChat=${true}
        nowUnix=${1_800_000_000}
        onRefresh=${vi.fn()}
        onRunNext=${vi.fn()}
        onMoveToEnd=${vi.fn()}
        onCancel=${vi.fn()}
      />
    `)
    expect(view.getByTestId('chat-queue-strip').getAttribute('data-expanded')).toBe('true')
    expect(view.getByTestId('chat-queue-detail').id).toBe(initialDetailId)

    // Dequeuing item #1 keeps item #2's detailId stable (does NOT mutate by array index)
    view.rerender(html`
      <${KeeperChatQueueStrip}
        keeperName="code-reviewer"
        queuedOps=${ops4.slice(1)}
        queueState="ready"
        refreshing=${false}
        canAdminLocalChat=${true}
        nowUnix=${1_800_000_000}
        onRefresh=${vi.fn()}
        onRunNext=${vi.fn()}
        onMoveToEnd=${vi.fn()}
        onCancel=${vi.fn()}
      />
    `)
    expect(view.getByTestId('chat-queue-detail').id).toBe(initialDetailId)
  })
})
