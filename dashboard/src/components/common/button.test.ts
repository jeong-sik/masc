// @vitest-environment happy-dom
import { describe, it, expect, beforeEach, afterEach, vi } from 'vitest'
import { render } from 'preact'
import { html } from 'htm/preact'
import { ActionButton, summarizeActionButton } from './button'

describe('ActionButton', () => {
  let container: HTMLElement
  beforeEach(() => {
    container = document.createElement('div')
    document.body.appendChild(container)
  })
  afterEach(() => {
    render(null, container)
    document.body.removeChild(container)
  })

  it('renders a <button type="button"> by default with canonical OKLCH classes', () => {
    render(html`<${ActionButton}>Click me<//>`, container)
    const btn = container.querySelector('button')!
    expect(btn).toBeTruthy()
    expect(btn.getAttribute('type')).toBe('button')
    expect(btn.textContent).toBe('Click me')
    expect(btn.hasAttribute('data-action-button')).toBe(true)
    expect(btn.getAttribute('data-variant')).toBe('primary')
    expect(btn.getAttribute('data-size')).toBe('md')
    expect(btn.className).toContain('btn-primary')
    expect(btn.className).toContain('btn-md')
    expect(btn.className).not.toContain('bg-brand')
    expect(btn.hasAttribute('data-action-button-class-length')).toBe(false)
  })

  it('type="submit" is forwarded (form-wiring escape hatch)', () => {
    render(html`<${ActionButton} type="submit">Go<//>`, container)
    const btn = container.querySelector('button')!
    expect(btn.getAttribute('type')).toBe('submit')
  })

  it('variant defaults to primary + uses canonical btn-primary class', () => {
    render(html`<${ActionButton}>p<//>`, container)
    const cn = container.querySelector('button')!.className
    expect(cn).toContain('btn-primary')
    expect(cn).not.toContain('bg-brand')
  })

  it('variant=danger uses canonical btn-danger class without dead Tailwind tokens', () => {
    render(html`<${ActionButton} variant="danger">x<//>`, container)
    const cn = container.querySelector('button')!.className
    expect(cn).toContain('btn-danger')
    expect(cn).not.toContain('text-destructive')
  })

  it('size=sm uses the smaller size tier class', () => {
    render(html`<${ActionButton} size="sm">s<//>`, container)
    expect(container.querySelector('button')!.className).toContain('btn-sm')
  })

  it('size=lg uses the larger size tier class', () => {
    render(html`<${ActionButton} size="lg">l<//>`, container)
    expect(container.querySelector('button')!.className).toContain('btn-lg')
  })

  it('block=true adds btn-block', () => {
    render(html`<${ActionButton} block=${true}>b<//>`, container)
    const btn = container.querySelector('button')!
    expect(btn.className).toContain('btn-block')
  })

  it('disabled=true sets the attribute and adds the muted opacity class', () => {
    render(html`<${ActionButton} disabled=${true}>d<//>`, container)
    const btn = container.querySelector('button') as HTMLButtonElement
    expect(btn.disabled).toBe(true)
    expect(btn.className).toContain('opacity-50')
    expect(btn.className).toContain('pointer-events-none')
  })

  it('onClick fires when clicked', () => {
    const spy = vi.fn()
    render(html`<${ActionButton} onClick=${spy}>go<//>`, container)
    const btn = container.querySelector('button') as HTMLButtonElement
    btn.click()
    expect(spy).toHaveBeenCalledOnce()
  })

  it('aria-label is forwarded', () => {
    render(html`<${ActionButton} ariaLabel="cancel task">×<//>`, container)
    const btn = container.querySelector('button')!
    expect(btn.getAttribute('aria-label')).toBe('cancel task')
  })

  it('id is forwarded (label-for / programmatic focus contract)', () => {
    render(html`<${ActionButton} id="save-btn">Save<//>`, container)
    const btn = container.querySelector('button')!
    expect(btn.id).toBe('save-btn')
  })

  it('ariaBusy=true is forwarded as aria-busy="true" for AT announcements', () => {
    render(html`<${ActionButton} ariaBusy=${true} disabled=${true}>Saving...<//>`, container)
    const btn = container.querySelector('button')!
    expect(btn.getAttribute('aria-busy')).toBe('true')
  })

  it('ariaBusy=false / unset does NOT render the aria-busy attribute', () => {
    render(html`<${ActionButton}>Save<//>`, container)
    expect(container.querySelector('button')!.hasAttribute('aria-busy')).toBe(false)
  })

  it('title is forwarded for native hover tooltip', () => {
    render(html`<${ActionButton} title="Delete connector">✕<//>`, container)
    const btn = container.querySelector('button')!
    expect(btn.getAttribute('title')).toBe('Delete connector')
  })

  it('testId is forwarded as data-testid (E2E stable hook)', () => {
    render(html`<${ActionButton} testId="connector-save">save<//>`, container)
    const btn = container.querySelector('button')!
    expect(btn.getAttribute('data-testid')).toBe('connector-save')
  })

  it('extra `class` prop is appended to the variant/size/base classes', () => {
    render(html`<${ActionButton} class="extra-hook">x<//>`, container)
    const btn = container.querySelector('button')!
    expect(btn.className).toContain('extra-hook')
  })

  it('pressed=true renders aria-pressed="true" for AT (toggle/tab semantic)', () => {
    render(html`<${ActionButton} pressed=${true}>Filter<//>`, container)
    const btn = container.querySelector('button')!
    expect(btn.getAttribute('aria-pressed')).toBe('true')
  })

  it('pressed=false renders aria-pressed="false" (button is in toggle group, currently inactive)', () => {
    render(html`<${ActionButton} pressed=${false}>Filter<//>`, container)
    const btn = container.querySelector('button')!
    expect(btn.getAttribute('aria-pressed')).toBe('false')
  })

  it('pressed unset does NOT render aria-pressed (plain action button)', () => {
    render(html`<${ActionButton}>Save<//>`, container)
    expect(container.querySelector('button')!.hasAttribute('aria-pressed')).toBe(false)
  })

  it('pressed=true with ghost variant keeps canonical btn-ghost + aria-pressed="true"', () => {
    render(html`<${ActionButton} variant="ghost" pressed=${true}>Active<//>`, container)
    const btn = container.querySelector('button')!
    expect(btn.className).toContain('btn-ghost')
    expect(btn.getAttribute('aria-pressed')).toBe('true')
    expect(btn.className).not.toContain('bg-surface-muted')
  })

  it('summarizes default button state', () => {
    expect(summarizeActionButton({ children: 'Save' })).toEqual({
      variant: 'primary',
      size: 'md',
      type: 'button',
      block: false,
      disabled: false,
      busy: false,
      pressedState: 'unset',
      hasCustomClass: false,
      classNameLength: 0,
      hasId: false,
      idLength: 0,
      hasAriaLabel: false,
      ariaLabelLength: 0,
      hasTitle: false,
      titleLength: 0,
      hasTestId: false,
      testIdLength: 0,
      hasOnClick: false,
      hasChildren: true,
    })
  })

  it('summarizes populated button state', () => {
    expect(summarizeActionButton({
      variant: 'warn',
      size: 'lg',
      type: 'submit',
      class: 'extra-hook',
      id: 'save-btn',
      disabled: true,
      block: true,
      ariaLabel: 'Save changes',
      ariaBusy: true,
      pressed: false,
      title: 'Save connector',
      testId: 'connector-save',
      onClick: vi.fn(),
      children: 'Save',
    })).toEqual({
      variant: 'warn',
      size: 'lg',
      type: 'submit',
      block: true,
      disabled: true,
      busy: true,
      pressedState: 'false',
      hasCustomClass: true,
      classNameLength: 10,
      hasId: true,
      idLength: 8,
      hasAriaLabel: true,
      ariaLabelLength: 12,
      hasTitle: true,
      titleLength: 14,
      hasTestId: true,
      testIdLength: 14,
      hasOnClick: true,
      hasChildren: true,
    })
  })
})
