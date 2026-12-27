import { fireEvent, render, screen } from '@testing-library/react'
import { expect, it } from 'vitest'
import { html } from '../../lib/html'
import { Note } from './design-note'

it('has all of a long note for whoever opens it', () => {
  const note = '첫째는 시각을, 둘째는 대진을, 셋째는 길을 맨 위에 둡니다. '.repeat(12).trim()
  const { container } = render(html`<${Note} text=${note} />`)
  expect(container.textContent).not.toContain(note)
  fireEvent.click(screen.getByRole('button', { expanded: false }))
  expect(container.textContent).toContain(note)
})
