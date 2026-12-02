import { fireEvent, render, screen, within } from '@testing-library/preact'
import { html } from 'htm/preact'
import { expect, it, vi } from 'vitest'
import { buildWorldSynthesisGraphLayout, type WorldMemoryEdge } from './memory-graph-model'
import type { WorldClaimRow } from './types'
import { WorldMemoryRelationMatrix } from './world-memory-relation-matrix'

function claim(claimId: string, category: string, title: string): WorldClaimRow {
  return {
    claimId,
    claim: title,
    category,
    stage: 'canonical',
    supportingKeepers: [],
    supportCount: 0,
    hasSourceBound: false,
    scope: null,
    facets: [],
    revision: null,
  }
}

it('counts public directed graph relations and preserves their source when opening either endpoint', () => {
  const edge: WorldMemoryEdge = {
    fromFactId: 'result',
    toFactId: 'source',
    kind: 'refines',
    reason: '원래 근거를 다시 측정',
    createdSeq: 1,
    createdAt: null,
    actor: null,
  }
  const layout = buildWorldSynthesisGraphLayout({
    claims: [
      claim('source', 'evidence', '원래 측정'),
      claim('result', 'lesson', '검증된 변경'),
      claim('new-result', 'lesson', '후속 변경'),
    ],
    edges: [
      edge,
      edge,
      { ...edge, fromFactId: 'new-result' },
      { ...edge, kind: 'contradicts' },
      { ...edge, toFactId: 'old-source-outside-snapshot' },
    ],
    activeConflicts: [],
  })
  const onSelectClaim = vi.fn()
  const matrix = (changedClaimIds: ReadonlySet<string> | null, selectedClaimId: string | null = null) => html`
    <${WorldMemoryRelationMatrix} layout=${layout} changedClaimIds=${changedClaimIds}
      selectedClaimId=${selectedClaimId} onSelectClaim=${onSelectClaim} />
  `
  const { rerender } = render(matrix(null))
  const cell = screen.getByRole('button', { name: 'evidence에서 lesson까지 2건' })
  expect(screen.getAllByRole('cell', { name: '0', exact: true })).toHaveLength(3)
  expect(screen.queryByRole('button', { name: /lesson에서 evidence까지/ })).toBeNull()
  fireEvent.click(cell)
  expect(screen.getAllByText('원래 근거를 다시 측정')).toHaveLength(2)
  fireEvent.click(screen.getByRole('button', { name: '결과 기억 · 검증된 변경' }))
  expect(onSelectClaim).toHaveBeenCalledWith('result')

  rerender(matrix(new Set(['source', 'result']), 'result'))
  const filtered = screen.getByRole('button', { name: 'evidence에서 lesson까지 1건' })
  expect(filtered.getAttribute('aria-pressed')).toBe('true')
  expect(screen.getByRole('button', { name: '결과 기억 · 검증된 변경' }).getAttribute('aria-pressed')).toBe('true')
  expect(screen.queryByRole('button', { name: '결과 기억 · 후속 변경' })).toBeNull()
  fireEvent.click(screen.getByRole('button', { name: '출처 기억 · 원래 측정' }))
  expect(onSelectClaim).toHaveBeenCalledWith('source')

  rerender(matrix(new Set(['result']), 'result'))
  expect(screen.queryByRole('table')).toBeNull()
  expect(screen.getByRole('status').textContent).toContain('이 기간')
})

it('opens a populated page in a sparse period and removes categories from excluded edges', () => {
  const categories = ['alpha', 'bravo', 'charlie', 'delta', 'echo', 'foxtrot', 'golf', 'hotel']
  const results = categories.slice(0, 6)
  const edges: WorldMemoryEdge[] = results.map((result, index) => ({
    fromFactId: result,
    toFactId: result === 'foxtrot' ? 'hotel' : 'golf',
    kind: 'refines',
    reason: '',
    createdSeq: index + 1,
    createdAt: null,
    actor: null,
  }))
  const layout = buildWorldSynthesisGraphLayout({
    claims: [...categories.map((category) => claim(category, category, category)), claim('old-golf', 'golf', 'old golf')],
    edges: [...edges, { ...edges[0]!, toFactId: 'old-golf', createdSeq: edges.length + 1 }],
    activeConflicts: [],
  })
  const onSelectClaim = vi.fn()
  const matrix = (changedClaimIds: ReadonlySet<string>) => html`
    <${WorldMemoryRelationMatrix} layout=${layout} changedClaimIds=${changedClaimIds}
      selectedClaimId=${null} onSelectClaim=${onSelectClaim} />
  `
  const { rerender } = render(matrix(new Set([...categories, 'old-golf'])))
  const sourcePager = within(screen.getByRole('group', { name: '출처 카테고리' }))
  expect(sourcePager.getByText('출처 카테고리 7–8 / 8')).toBeTruthy()
  expect(screen.getByRole('button', { name: 'golf에서 alpha까지 2건' }).getAttribute('aria-pressed')).toBe('true')

  fireEvent.click(sourcePager.getByRole('button', { name: '이전' }))
  expect(sourcePager.getByText('출처 카테고리 1–6 / 8')).toBeTruthy()
  expect(within(screen.getByRole('table')).getAllByRole('cell', { name: '0', exact: true })).toHaveLength(36)

  rerender(matrix(new Set(categories)))
  expect(sourcePager.getByText('출처 카테고리 7–8 / 8')).toBeTruthy()
  expect(screen.getByRole('button', { name: 'golf에서 alpha까지 1건' }).getAttribute('aria-pressed')).toBe('true')

  rerender(matrix(new Set(['foxtrot', 'hotel'])))
  expect(screen.queryByRole('group', { name: '출처 카테고리' })).toBeNull()
  expect(screen.getAllByRole('rowheader').map((header) => header.textContent)).toEqual(['foxtrot', 'hotel'])
  expect(screen.getByRole('button', { name: 'hotel에서 foxtrot까지 1건' }).getAttribute('aria-pressed')).toBe('true')
})
