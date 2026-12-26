// @vitest-environment happy-dom
import { render } from '@testing-library/react'
import { axe } from 'jest-axe'
import { expect, it } from 'vitest'
import { h } from '../../lib/html'
import { InlineSpinner } from './inline-spinner'

it('leaves progress announcements to the surrounding status when the label is missing or blank', async () => {
  const id = 'progress'
  const progress = (ariaLabel?: string) => h('div', { role: 'status', 'aria-live': 'polite' },
    h(InlineSpinner, { testId: id, ariaLabel }), 'Saving changes')
  const view = render(progress())
  const checkDecorative = () => {
    const spinner = view.getByTestId(id)
    expect(spinner.getAttribute('aria-hidden')).toBe('true')
    expect(spinner.hasAttribute('role')).toBe(false)
    expect(spinner.hasAttribute('aria-label')).toBe(false)
  }
  checkDecorative()
  expect(await axe(view.container)).toHaveNoViolations()
  view.rerender(progress('   '))
  checkDecorative()
  view.rerender(progress(''))
  checkDecorative()
})

it('announces a standalone spinner by its supplied name', async () => {
  const label = 'Reading tasks'
  const view = render(h(InlineSpinner, { ariaLabel: `  ${label}  ` }))
  const status = view.getByRole('status', { name: label })
  expect(status.getAttribute('aria-label')).toBe(label)
  expect(await axe(view.container)).toHaveNoViolations()
})
