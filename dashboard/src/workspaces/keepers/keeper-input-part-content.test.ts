import { html } from 'htm/preact'
import { render, within } from '@testing-library/preact'
import { describe, expect, it } from 'vitest'
import type { ProviderInputPart } from '../../api/dashboard-provider-input'
import { KeeperInputPartContent } from './keeper-input-part-content'

const firstSeen = '2026-12-01T08:20:14Z'
const lastSeen = '2026-12-03T12:34:56Z'
const factVersion = 'sha256:' + 'a'.repeat(64)
const memoryId = 'sha256:' + 'f'.repeat(64)

function currentMemory(overrides: Record<string, unknown> = {}) {
  return {
    store: 'current_memory_snapshot',
    text: '정정한 공차는 9121µs입니다.',
    memory_id: memoryId,
    first_seen: firstSeen,
    last_seen: lastSeen,
    fact_version: factVersion,
    ...overrides,
  }
}

function capturedSearch(matches: readonly unknown[], source = 'all') {
  const text = JSON.stringify({
    role: 'tool',
    content_blocks: [{
      type: 'tool_result',
      tool_result_json: { query: '공차', source, matches },
    }],
  })
  const part: ProviderInputPart = {
    kind: 'message', role: 'tool', index: 4, bytes: new TextEncoder().encode(text).length, sha256: 'b'.repeat(64),
  }
  return { part, text }
}

describe('captured memory input evidence', () => {
  it('reads dates and versions from each captured row and keeps mixed results and the exact original', () => {
    const capture = capturedSearch([
      currentMemory(),
      {
        store: 'source_bound_current_memory', text: '관측 파일의 표본 기록', source_sha256: 'source-hash',
        fact_version: factVersion,
      },
      { source: 'history', text: '앞선 대화의 공차 문의' },
      { kind: 'unrecognized', payload: '여전히 확인 가능한 기록' },
    ])
    const view = render(html`<${KeeperInputPartContent} part=${capture.part} text=${capture.text} />`)
    const [current, source, history, unknown] = view.getAllByRole('listitem')

    expect(within(current!).getByText('정정한 공차는 9121µs입니다.')).toBeTruthy()
    expect(within(current!).getByText('처음 기록').nextElementSibling?.querySelector('time')?.getAttribute('datetime')).toBe(firstSeen)
    expect(within(current!).getByText('마지막 확인').nextElementSibling?.querySelector('time')?.getAttribute('datetime')).toBe(lastSeen)
    const reference = within(current!).getByText('기억 참조').closest('details')
    expect(reference?.open).toBe(false)
    reference!.open = true
    expect(within(reference!).getByText(factVersion)).toBeTruthy()
    expect(within(reference!).getByText(memoryId)).toBeTruthy()

    expect(within(source!).getByText('관측 파일의 표본 기록')).toBeTruthy()
    expect(within(source!).queryByText(factVersion)).toBeNull()
    expect(within(history!).getByText('앞선 대화의 공차 문의')).toBeTruthy()
    expect(within(unknown!).getByText(/여전히 확인 가능한 기록/)).toBeTruthy()
    expect(view.getByText('캡처 원문').nextElementSibling?.textContent).toBe(capture.text)
  })

  it('shows the selected observation and leaves an absent or malformed version unrecorded', () => {
    const newer = capturedSearch([currentMemory()])
    const earlier = capturedSearch([currentMemory({
      memory_id: 'sha256:' + '0'.repeat(64),
      last_seen: firstSeen,
      fact_version: 'invalid-version',
      text: '정정 전 공차는 8397µs입니다.',
    })])
    const view = render(html`<${KeeperInputPartContent} part=${newer.part} text=${newer.text} />`)
    expect(view.getByText('마지막 확인')).toBeTruthy()

    view.rerender(html`<${KeeperInputPartContent} part=${earlier.part} text=${earlier.text} />`)
    expect(view.getByText('처음 기록').nextElementSibling?.querySelector('time')?.getAttribute('datetime')).toBe(firstSeen)
    expect(view.queryByText('마지막 확인')).toBeNull()
    expect(view.queryByText('정정한 공차는 9121µs입니다.')).toBeNull()
    const reference = view.getByText('기억 참조').closest('details')!
    reference.open = true
    expect(within(reference).getByText('기록 없음')).toBeTruthy()
    expect(within(reference).queryByText(factVersion)).toBeNull()
  })
})
