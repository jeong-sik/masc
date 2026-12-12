// @vitest-environment happy-dom
import { describe, it, expect, beforeEach, afterEach, vi } from 'vitest'
import { render } from '@testing-library/react'
import { html } from '../../lib/html'
import { SegmentedControl } from './segmented-control'

describe('SegmentedControl', () => {
  let container: HTMLElement

  beforeEach(() => {
    container = document.createElement('div')
    document.body.appendChild(container)
  })

  afterEach(() => {
    render(null, { container })
    container.remove()
  })

  it('renders radiogroup semantics, roving tabindex, and changes on click', () => {
    const onChange = vi.fn()
    render(
      html`<${SegmentedControl}
        ariaLabel="View mode"
        value="cards"
        onChange=${onChange}
        options=${[
          { value: 'cards', label: '카드' },
          { value: 'table', label: '테이블' },
        ]}
      />`,
      { container },
    )

    const group = container.querySelector('[role="radiogroup"]')!
    expect(group.getAttribute('aria-label')).toBe('View mode')
    const radios = Array.from(container.querySelectorAll<HTMLButtonElement>('[role="radio"]'))
    expect(radios).toHaveLength(2)
    expect(radios[0]!.getAttribute('aria-checked')).toBe('true')
    expect(radios[0]!.tabIndex).toBe(0)
    expect(radios[1]!.getAttribute('aria-checked')).toBe('false')
    expect(radios[1]!.tabIndex).toBe(-1)

    radios[1]!.click()
    expect(onChange).toHaveBeenCalledWith('table')
  })

  it('supports ArrowLeft/ArrowRight/Home/End keyboard navigation skipping disabled options', () => {
    const onChange = vi.fn()
    const opts = [
      { value: 'compact', label: 'Compact' },
      { value: 'normal', label: 'Normal', disabled: true },
      { value: 'comfortable', label: 'Comfortable' },
    ] as const
    render(
      html`<${SegmentedControl}
        ariaLabel="Density"
        value="compact"
        onChange=${onChange}
        options=${opts}
      />`,
      { container },
    )

    const radios = Array.from(container.querySelectorAll<HTMLButtonElement>('[role="radio"]'))
    radios[0]!.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowLeft', altKey: true, bubbles: true }))
    expect(onChange).not.toHaveBeenCalled()
    radios[0]!.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowRight', bubbles: true }))
    expect(onChange).toHaveBeenCalledWith('comfortable')

    onChange.mockClear()
    radios[0]!.dispatchEvent(new KeyboardEvent('keydown', { key: 'End', bubbles: true }))
    expect(onChange).toHaveBeenCalledWith('comfortable')

    onChange.mockClear()
    render(
      html`<${SegmentedControl}
        ariaLabel="Density"
        value="comfortable"
        onChange=${onChange}
        options=${opts}
      />`,
      { container },
    )
    const updatedRadios = Array.from(container.querySelectorAll<HTMLButtonElement>('[role="radio"]'))
    updatedRadios[2]!.dispatchEvent(new KeyboardEvent('keydown', { key: 'Home', bubbles: true }))
    expect(onChange).toHaveBeenCalledWith('compact')

    onChange.mockClear()
    updatedRadios[2]!.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowLeft', bubbles: true }))
    expect(onChange).toHaveBeenCalledWith('compact')
  })
})
