import { fireEvent, render, screen, within } from '@testing-library/react'
import { html } from '../../lib/html'
import { expect, it, vi } from 'vitest'
import { WorldMemoryCategoryExplorer, type WorldMemoryCategoryPosition } from './world-memory-category-explorer'
import type { WorldClaimRow } from './types'

it('returns to the browsed category and page and follows a different shared memory', () => {
  const categories = [{ category: 'evidence', count: 10 }, { category: 'lesson', count: 10 }]
  const claims: WorldClaimRow[] = categories.flatMap(({ category, count }) =>
    Array.from({ length: count }, (_, index) => ({
      claimId: `${category}-${index + 1}`,
      claim: `${category} memory ${index + 1}`,
      category,
      stage: 'canonical',
      supportingKeepers: [],
      supportCount: 0,
      hasSourceBound: false,
      scope: null,
      facets: [],
      revision: null,
    })))
  const position: { current: WorldMemoryCategoryPosition | null } = { current: null }
  const onOpenClaim = vi.fn()
  const explorer = (selectedClaimId: string | null) => html`
    <${WorldMemoryCategoryExplorer} claims=${claims} categories=${categories}
      selectedClaimId=${selectedClaimId} position=${position} onOpenClaim=${onOpenClaim} />
  `
  const first = render(explorer(null))
  const choices = within(screen.getByRole('group', { name: '기억 카테고리 선택' }))
  fireEvent.click(choices.getByRole('button', { name: /lesson/ }))
  fireEvent.click(screen.getByRole('button', { name: '다음' }))
  first.unmount()

  const restored = render(explorer(null))
  expect(screen.getByRole('heading', { name: 'lesson' })).toBeTruthy()
  expect(screen.getByRole('status').textContent).toBe('9–10 / 10')
  fireEvent.click(screen.getByRole('button', { name: 'lesson memory 9 · 관계도에서 보기' }))
  expect(onOpenClaim).toHaveBeenCalledWith('lesson-9')
  restored.unmount()

  const reopened = render(explorer('lesson-9'))
  expect(screen.getByRole('button', { name: 'lesson memory 9 · 관계도에서 보기' }).getAttribute('aria-current')).toBe('true')
  reopened.rerender(explorer('evidence-10'))
  expect(screen.getByRole('heading', { name: 'evidence' })).toBeTruthy()
  expect(screen.getByRole('status').textContent).toBe('9–10 / 10')
  expect(screen.getByRole('button', { name: 'evidence memory 10 · 관계도에서 보기' }).getAttribute('aria-current')).toBe('true')
})
