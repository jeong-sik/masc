import { render } from '@testing-library/react'
import { afterEach, describe, expect, it } from 'vitest'
import { html } from '../../lib/html'
import { createButtonFace, refreshIcon } from './list-head-buttons'

describe('list head buttons', () => {
  afterEach(() => {
    document.body.innerHTML = ''
  })

  it('shows the words on a wide screen and a named round icon on a phone', () => {
    expect(createButtonFace(false, false, '새 Task')).toEqual({ className: 'btn-primary', ariaLabel: undefined, content: '+ 새 Task' })
    expect(createButtonFace(false, true, '새 Task').content).toBe('닫기')

    const closed = createButtonFace(true, false, '새 Task')
    expect(closed.className).toBe('btn-ghost btn-icon')
    expect(closed.ariaLabel).toBe('새 Task')
    expect(createButtonFace(true, true, '새 Task').ariaLabel).toBe('새 Task 닫기')

    const view = render(html`<button type="button" className=${closed.className} aria-label=${closed.ariaLabel}>${closed.content}</button>`)
    const button = view.getByRole('button', { name: '새 Task' })
    expect(button.querySelector('svg')).not.toBeNull()
    expect(button.textContent?.trim()).toBe('')
  })

  it('gives the refresh button an icon only on a phone', () => {
    expect(refreshIcon(false)).toBeUndefined()
    expect(refreshIcon(true)).not.toBeUndefined()
  })
})
