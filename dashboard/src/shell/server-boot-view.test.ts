// @vitest-environment happy-dom
import { html } from '../lib/html'
import { render } from '@testing-library/react'
import { afterEach, describe, expect, it } from 'vitest'
import { SERVER_BOOT_STEPS, setServerBoot } from '../core/server-boot'
import { ServerBootCard, ServerBootPill } from './server-boot-view'

function mount(view: ReturnType<typeof html>): HTMLElement {
  const host = document.createElement('div')
  document.body.appendChild(host)
  render(view, { container: host })
  return host
}

describe('ServerBootPill', () => {
  afterEach(() => {
    document.body.innerHTML = ''
    setServerBoot({ kind: 'serving' })
  })

  it('shows nothing while the server serves', () => {
    const host = mount(html`<${ServerBootPill} />`)
    expect(host.querySelector('[data-testid="server-boot-pill"]')).toBeNull()
  })

  it('follows what the server says, one state at a time', async () => {
    setServerBoot({ kind: 'booting', step: 'starting_executors' })
    const host = mount(html`<${ServerBootPill} />`)
    const pill = () => host.querySelector('[data-testid="server-boot-pill"]')
    expect(pill()?.getAttribute('data-boot')).toBe('booting')

    for (const next of [
      { kind: 'not_ready' },
      { kind: 'settling' },
      { kind: 'degraded' },
      { kind: 'unreachable', reason: 'Failed to fetch' },
    ] as const) {
      setServerBoot(next)
      await Promise.resolve()
      expect(pill()?.getAttribute('data-boot')).toBe(next.kind)
    }

    setServerBoot({ kind: 'serving' })
    await Promise.resolve()
    expect(pill()).toBeNull()
  })
})

describe('ServerBootCard', () => {
  afterEach(() => {
    document.body.innerHTML = ''
  })

  it('marks the step the server is on and the steps behind it', () => {
    const step = 'starting_executors'
    const host = mount(html`<${ServerBootCard} boot=${{ kind: 'booting', step }} />`)
    const position = SERVER_BOOT_STEPS.indexOf(step) + 1
    const dots = [...host.querySelectorAll('.ap-boot-dot')]
    expect(dots).toHaveLength(SERVER_BOOT_STEPS.length)
    expect(dots.filter((dot) => dot.classList.contains('is-done'))).toHaveLength(position - 1)
    expect(dots.filter((dot) => dot.classList.contains('is-working'))).toHaveLength(1)
    expect(dots[position - 1]?.classList.contains('is-working')).toBe(true)
  })

  it('draws no step it cannot place', () => {
    const host = mount(html`<${ServerBootCard} boot=${{ kind: 'booting', step: null }} />`)
    expect(host.querySelector('.ap-boot-track')).toBeNull()
  })
})
