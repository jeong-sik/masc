// @vitest-environment jsdom
import { cleanup, fireEvent, render, within } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import type { ProviderInputPart, ProviderInputSnapshot } from '../../api/dashboard-provider-input'
import { recordedWireMessages, type WireMessageRow } from './keeper-provider-input-parts'
import { KeeperReplyWireOrder } from './keeper-reply-wire-order'

afterEach(cleanup)

type MessagePart = Extract<ProviderInputPart, { kind: 'message' }>

function makeMessagePart(index: number): MessagePart {
  return {
    kind: 'message',
    role: index % 2 === 0 ? 'user' : 'assistant',
    origin: 'conversation',
    index,
    bytes: 64,
    sha256: 'a'.repeat(64),
  }
}

function makeRows(count: number): WireMessageRow[] {
  return Array.from({ length: count }, (_, i) => ({
    number: i + 1,
    parts: [makeMessagePart(i)],
  }))
}

function makeSnapshot(parts: ProviderInputPart[]): ProviderInputSnapshot {
  return {
    keeper: 'sangsu',
    traceId: 'trace-1',
    absoluteTurn: 1,
    turnRef: 'trace-1#1',
    runtimeProfile: 'default',
    capturedAt: 1795000000,
    wire: {
      phase: 'Pre_dispatch_serialization',
      captureId: 'cap-1',
      provider: 'anthropic',
      model: 'claude',
      httpCodec: 'messages',
      stream: true,
      bodyBytes: 512,
      bodySha256: 'b'.repeat(64),
    },
    parts,
    replyRequest: null,
    automaticMemoryDigest: null,
    automaticWorldRecall: null,
  }
}

function expandDetails(container: HTMLElement) {
  const details = container.querySelector<HTMLDetailsElement>('details.kp-wire-order')!
  details.open = true
  fireEvent(details, new Event('toggle'))
}

it('links both Chat results to the same tool input and preserves the following memory position', async () => {
  const parts: ProviderInputPart[] = [
    { kind: 'system_prompt', index: 0, bytes: 64, sha256: 'e'.repeat(64) },
    makeMessagePart(1),
    { ...makeMessagePart(2), role: 'tool' },
    { ...makeMessagePart(3), role: 'user', origin: 'outside_context' },
  ]
  const snapshot = {
    ...makeSnapshot(parts),
    wireMessageRows: [[], [1], [1], [2]],
    automaticMemoryDigest: { partIndex: 3, facts: [{ memoryId: 'one', factVersion: 'version' }], snapshotRevision: 2 },
  }
  const mapping = recordedWireMessages(snapshot)!
  expect(mapping.omitted).toBe(1)
  expect(mapping.byPart.has(1)).toBe(false)
  expect(mapping.byPart.get(2)).toMatchObject({ number: 2, split: [3] })
  expect(mapping.byPart.get(3)?.number).toBe(4)
  const visit = vi.fn()
  const view = render(html`<${KeeperReplyWireOrder} rows=${mapping.rows} snapshot=${snapshot}
    omitted=${mapping.omitted} onOpenInput=${visit} onOpenRow=${vi.fn()} />`)
  expandDetails(view.container)
  const prefix = await view.findByRole('listitem', { name: '요청 메시지 01' })
  expect(within(prefix).queryByRole('button')).toBeNull()
  for (const row of ['02', '03', '04']) {
    const scope = view.getByRole('listitem', { name: '요청 메시지 ' + row })
    fireEvent.click(within(scope).getByRole('button'))
  }
  expect(visit.mock.calls).toEqual([[2], [2], [3]])
})

describe('KeeperReplyWireOrder pagination clamping', () => {
  it('clamps activePage when rows shrink while viewing a later page', () => {
    const rows14 = makeRows(14)
    const snap14 = makeSnapshot(rows14.flatMap((r) => r.parts))
    const view = render(html`
      <${KeeperReplyWireOrder}
        rows=${rows14}
        snapshot=${snap14}
        omitted=${0}
        onOpenInput=${vi.fn()}
        onOpenRow=${vi.fn()}
      />
    `)
    expandDetails(view.container)

    const nextBtn = () => within(view.container).getByRole<HTMLButtonElement>('button', { name: '다음 메시지' })
    fireEvent.click(nextBtn())
    fireEvent.click(nextBtn())
    expect(view.container.querySelector('.kp-wire-order-pages .tnum')?.textContent).toBe('13–14 / 14')
    expect(view.container.querySelectorAll('.kp-wire-order-row')).toHaveLength(2)

    // Shrink from 14 rows (3 pages) to 8 rows (2 pages) while on page 3: clamps to page 2 (7–8 / 8)
    const rows8 = rows14.slice(0, 8)
    view.rerender(html`
      <${KeeperReplyWireOrder}
        rows=${rows8}
        snapshot=${makeSnapshot(rows8.flatMap((r) => r.parts))}
        omitted=${0}
        onOpenInput=${vi.fn()}
        onOpenRow=${vi.fn()}
      />
    `)
    expect(view.container.querySelector('.kp-wire-order-pages .tnum')?.textContent).toBe('7–8 / 8')
    expect(view.container.querySelectorAll('.kp-wire-order-row')).toHaveLength(2)
    expect(nextBtn().disabled).toBe(true)

    // Shrink further to 6 rows (1 page): clamps to page 1 (rows 01–06 rendered, no empty slice)
    const rows6 = rows14.slice(0, 6)
    view.rerender(html`
      <${KeeperReplyWireOrder}
        rows=${rows6}
        snapshot=${makeSnapshot(rows6.flatMap((r) => r.parts))}
        omitted=${0}
        onOpenInput=${vi.fn()}
        onOpenRow=${vi.fn()}
      />
    `)
    expect(view.container.querySelector('.kp-wire-order-pages')).toBeNull()
    const renderedRows = view.container.querySelectorAll('.kp-wire-order-row')
    expect(renderedRows).toHaveLength(6)
    expect(renderedRows[0]?.getAttribute('data-keeper-wire-row')).toBe('1')
    expect(renderedRows[5]?.getAttribute('data-keeper-wire-row')).toBe('6')
  })

  it('focuses the exact input across both pages and keeps number-only jumps on the row', () => {
    const parts = Array.from({ length: 15 }, (_, i) => makeMessagePart(i))
    const rows = [...makeRows(6), { number: 7, parts: parts.slice(6) }]
    const open = vi.fn()
    const show = (index?: number) => html`
      <${KeeperReplyWireOrder} rows=${rows} snapshot=${makeSnapshot(parts)} omitted=${0}
        target=${{ rowNumber: 7, index }} selectedIndex=${index} onOpenInput=${open} onOpenRow=${vi.fn()} />
    `
    const view = render(show(14))
    const row = view.getByRole('listitem', { name: '요청 메시지 07' })
    expect(document.activeElement).toBe(within(row).getByRole('button', { name: /입력 15/ }))
    expect(open).not.toHaveBeenCalled()
    view.rerender(show())
    expect(document.activeElement).toBe(row)
    view.rerender(show(6))
    const first = within(row).getByRole('button', { name: /입력 07/ })
    expect(document.activeElement).toBe(first)
    fireEvent.click(first)
    expect(open).toHaveBeenCalledExactlyOnceWith(6)
  })

  it('clamps WireArchiveInputs offset when a merged row loses archived parts', () => {
    const parts14 = Array.from({ length: 14 }, (_, i) => makeMessagePart(i))
    const row14: WireMessageRow = { number: 1, parts: parts14 }
    const view = render(html`
      <${KeeperReplyWireOrder}
        rows=${[row14]}
        snapshot=${makeSnapshot(parts14)}
        omitted=${0}
        onOpenInput=${vi.fn()}
        onOpenRow=${vi.fn()}
      />
    `)
    expandDetails(view.container)

    const nextInputBtn = () => within(view.container).getByRole<HTMLButtonElement>('button', { name: '다음 입력' })
    fireEvent.click(nextInputBtn())
    fireEvent.click(nextInputBtn())
    expect(view.container.querySelector('.kp-wire-input-pages .tnum')?.textContent).toBe('13–14 / 14')
    expect(view.container.querySelectorAll('.kp-wire-inputs li')).toHaveLength(2)

    // Shrink parts from 14 to 8 while on page 3: clamps to 7–8 / 8
    const parts8 = parts14.slice(0, 8)
    view.rerender(html`
      <${KeeperReplyWireOrder}
        rows=${[{ number: 1, parts: parts8 }]}
        snapshot=${makeSnapshot(parts8)}
        omitted=${0}
        onOpenInput=${vi.fn()}
        onOpenRow=${vi.fn()}
      />
    `)
    expect(view.container.querySelector('.kp-wire-input-pages .tnum')?.textContent).toBe('7–8 / 8')
    expect(view.container.querySelectorAll('.kp-wire-inputs li')).toHaveLength(2)
    expect(nextInputBtn().disabled).toBe(true)

    // Shrink parts from 8 to 6: clamps to offset 0 (6 items rendered, no empty list)
    const parts6 = parts14.slice(0, 6)
    view.rerender(html`
      <${KeeperReplyWireOrder}
        rows=${[{ number: 1, parts: parts6 }]}
        snapshot=${makeSnapshot(parts6)}
        omitted=${0}
        onOpenInput=${vi.fn()}
        onOpenRow=${vi.fn()}
      />
    `)
    expect(view.container.querySelector('.kp-wire-input-pages')).toBeNull()
    expect(view.container.querySelectorAll('.kp-wire-inputs li')).toHaveLength(6)
  })
})
