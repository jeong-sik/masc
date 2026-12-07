// @vitest-environment jsdom

import { cleanup, fireEvent, render } from '@testing-library/react'
import { html } from '../../lib/html'
import { afterEach, expect, it, vi } from 'vitest'
import { AtlasIndex } from './memory-atlas-index'
import type { GraphClusterBox } from './memory-graph-model'

afterEach(cleanup)

it('opens an off-page territory by searching and keeps the entire relationship map available', () => {
  const clusters: GraphClusterBox[] = [
    'Release evidence', 'Runtime notes', 'Support', 'Design work', 'Documentation',
    'Roadmap', 'Automation', '운영 기록',
  ].map((label, index) => ({
    id: String(index),
    label,
    subtitle: '1건',
    tone: 'info',
    pendingMolt: false,
    x: 0,
    y: 0,
    w: 0,
    h: 0,
    nodeIds: [String(index)],
  }))
  const onEnter = vi.fn()
  const onShowMap = vi.fn()
  const { getByRole, queryByRole } = render(html`
    <${AtlasIndex} clusters=${clusters} onEnter=${onEnter} onShowMap=${onShowMap} />
  `)

  expect(queryByRole('button', { name: '운영 기록 1건' })).toBeNull()
  fireEvent.click(getByRole('button', { name: '다음 페이지' }))
  expect(getByRole('button', { name: '운영 기록 1건' })).not.toBeNull()
  fireEvent.click(getByRole('button', { name: '이전 페이지' }))
  expect(queryByRole('button', { name: '운영 기록 1건' })).toBeNull()

  const search = getByRole('searchbox')
  fireEvent.input(search, { target: { value: '운영'.normalize('NFD') } })
  fireEvent.click(getByRole('button', { name: '운영 기록 1건' }))
  expect(onEnter).toHaveBeenCalledWith(clusters[7])

  fireEvent.input(search, { target: { value: 'unrelated' } })
  expect(getByRole('status').textContent).toBe('검색 결과가 없습니다.')
  fireEvent.click(getByRole('button', { name: '전체 관계도' }))
  expect(onShowMap).toHaveBeenCalledOnce()
})
