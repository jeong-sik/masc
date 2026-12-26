import { html } from './html'
import { Component, type ReactNode, Suspense } from 'react'
import { act, render } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { createPreloadableLazy, loadFailureShown } from './lazy-component'

class TestErrorBoundary extends Component<
  { children: ReactNode; onError?: (err: Error) => void },
  { error: Error | null }
> {
  override state = { error: null as Error | null }
  static getDerivedStateFromError(error: Error) {
    return { error }
  }
  override componentDidCatch(error: Error) {
    loadFailureShown(error)
    this.props.onError?.(error)
  }
  override render() {
    if (this.state.error) {
      return html`<div data-testid="err">${this.state.error.message}</div>`
    }
    return this.props.children
  }
}

// Waited for inside act(): outside it React keeps a fallback it has shown on
// screen for 300ms, however soon the component it waits for arrives.
async function flush(rounds = 4): Promise<void> {
  await act(async () => {
    for (let i = 0; i < rounds; i++) {
      await new Promise((r) => setTimeout(r, 0))
    }
  })
}

describe('createPreloadableLazy', () => {
  let container: HTMLDivElement

  beforeEach(() => {
    container = document.createElement('div')
    document.body.appendChild(container)
  })

  afterEach(() => {
    render(null, { container })
    container.remove()
    document.head.replaceChildren()
    vi.restoreAllMocks()
  })

  it('suspends on cold render until loader resolves, then mounts synchronously', async () => {
    let resolveLoader!: (comp: (props: { label: string }) => unknown) => void
    const loader = vi.fn(
      () => new Promise<(props: { label: string }) => unknown>((r) => { resolveLoader = r }),
    )
    const Lazy = createPreloadableLazy<{ label: string }>(loader as never)

    render(
      html`<${Suspense} fallback=${html`<span data-testid="fb">loading</span>`}><${Lazy.Component} label="hello" /><//>`,
      { container },
    )
    await flush(1)
    expect(container.querySelector('[data-testid="fb"]')?.textContent).toBe('loading')
    expect(loader).toHaveBeenCalledTimes(1)

    resolveLoader(({ label }) => html`<div data-testid="loaded">${label}</div>`)
    await flush()
    expect(container.querySelector('[data-testid="loaded"]')?.textContent).toBe('hello')
  })

  it('renders synchronously with zero fallback after preload resolves', async () => {
    const loader = vi.fn(async () => ({ label }: { label: string }) => html`<div data-testid="sync">${label}</div>`)
    const Lazy = createPreloadableLazy<{ label: string }>(loader as never)

    await Lazy.preload()
    render(
      html`<${Suspense} fallback=${html`<span data-testid="fb">loading</span>`}><${Lazy.Component} label="instant" /><//>`,
      { container },
    )
    expect(container.querySelector('[data-testid="fb"]')).toBeNull()
    expect(container.querySelector('[data-testid="sync"]')?.textContent).toBe('instant')
    expect(loader).toHaveBeenCalledTimes(1)
  })

  it('does not poison mounted render when a background preload fails transiently', async () => {
    let attempt = 0
    const loader = vi.fn(async () => {
      attempt += 1
      if (attempt === 1) throw new Error('offline hover')
      return ({ label }: { label: string }) => html`<div data-testid="ok">${label}</div>`
    })
    const Lazy = createPreloadableLazy<{ label: string }>(loader as never)

    await expect(Lazy.preload()).rejects.toThrow('offline hover')

    render(
      html`<${TestErrorBoundary}><${Suspense} fallback=${null}><${Lazy.Component} label="recovered" /><//><//>`,
      { container },
    )
    await flush()
    expect(container.querySelector('[data-testid="err"]')).toBeNull()
    expect(container.querySelector('[data-testid="ok"]')?.textContent).toBe('recovered')
    expect(loader).toHaveBeenCalledTimes(2)
  })

  it('propagates mounted render failure to ErrorBoundary and allows subsequent retry', async () => {
    let attempt = 0
    const loader = vi.fn(async () => {
      attempt += 1
      if (attempt === 1) throw new Error('chunk missing')
      return ({ label }: { label: string }) => html`<div data-testid="retry-ok">${label}</div>`
    })
    const Lazy = createPreloadableLazy<{ label: string }>(loader as never)

    render(
      html`<${TestErrorBoundary}><${Suspense} fallback=${null}><${Lazy.Component} label="first" /><//><//>`,
      { container },
    )
    await flush()
    expect(container.querySelector('[data-testid="err"]')?.textContent).toBe('chunk missing')

    render(null, { container })
    render(
      html`<${TestErrorBoundary}><${Suspense} fallback=${null}><${Lazy.Component} label="second" /><//><//>`,
      { container },
    )
    await flush()
    expect(container.querySelector('[data-testid="retry-ok"]')?.textContent).toBe('second')
    expect(loader).toHaveBeenCalledTimes(2)
  })

  describe('when a stylesheet does not arrive', () => {
    const stylesheet = (href: string) => {
      const link = document.createElement('link')
      link.rel = 'stylesheet'
      link.href = href
      return link
    }
    /** As Vite does it: the link is put once, and the import is refused when the link fails. No file arrives in tests. */
    function styledComponent() {
      const link = stylesheet('/dashboard/assets/screen.css')
      const loader = vi.fn(async () => () => html`<p></p>`)
      loader.mockImplementationOnce(() => new Promise((_loaded, refuse) => {
        link.addEventListener('error', () => refuse(new Error('Unable to preload CSS')), { once: true })
        document.head.append(link)
      }))
      return { Lazy: createPreloadableLazy(loader), loader, link }
    }

    beforeEach(() => { vi.stubEnv('BASE_URL', '/dashboard/') })
    afterEach(() => { vi.unstubAllEnvs() })

    /** From now on every stylesheet arrives. */
    function serveStylesheets() {
      const dispatch = HTMLLinkElement.prototype.dispatchEvent
      vi.spyOn(HTMLLinkElement.prototype, 'dispatchEvent').mockImplementation(function (this: HTMLLinkElement, event: Event) {
        // The DOM of the tests calls this again for each step of the event it is given.
        return dispatch.call(this, event.type === 'error' ? new Event('load') : event)
      })
    }

    it('asks for it again before it tries the code again', async () => {
      const { Lazy, loader, link } = styledComponent()
      await expect(Lazy.preload()).rejects.toThrow()

      // Still missing: the component is not drawn without its looks.
      await expect(Lazy.preload()).rejects.toThrow()
      expect(loader).toHaveBeenCalledTimes(1)

      serveStylesheets()
      await Lazy.preload()
      expect(loader).toHaveBeenCalledTimes(2)
      expect([...document.querySelectorAll('link')]).toEqual([link])
    })

    it('loads the components that do without it', async () => {
      const { Lazy } = styledComponent()
      await expect(Lazy.preload()).rejects.toThrow()
      const loader = vi.fn(async () => () => html`<p></p>`)
      await createPreloadableLazy(loader).preload()
      expect(loader).toHaveBeenCalledTimes(1)
    })

    it('leaves the one that other code put there to that code', async () => {
      const { Lazy, link } = styledComponent()
      const loaded = Lazy.preload()
      const other = stylesheet('/api/v1/music/assets/1/studio.css')
      document.head.append(other)
      await expect(loaded).rejects.toThrow()
      other.remove()
      serveStylesheets()
      await Lazy.preload()
      expect([...document.querySelectorAll('link')]).toEqual([link])
    })
  })
})
