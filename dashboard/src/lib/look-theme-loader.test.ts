// @vitest-environment happy-dom
import { act, cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { ThemeChoices } from '../components/theme-choices'
import { h } from './html'
import {
  ensureLookThemeLoaded,
  isLookThemeLoaded,
  preloadLookTheme,
  resetLookThemeLoaderForTests,
  setLookThemeImporterForTests,
} from './look-theme-loader'
import { PICTURE_IDS, type PictureId } from './picture-names'
import { useThemeRevision } from './use-theme-revision'
import { initUserPrefs, installPalette, resetUserPrefs, updateUserPrefs } from './user-prefs'

function deferred(): {
  readonly promise: Promise<void>
  readonly resolve: () => void
  readonly reject: (reason?: unknown) => void
} {
  let resolve!: () => void
  let reject!: (reason?: unknown) => void
  const promise = new Promise<void>((res, rej) => {
    resolve = res
    reject = rej
  })
  return { promise, resolve, reject }
}

async function flushMicrotasks(turns = 4): Promise<void> {
  for (let i = 0; i < turns; i += 1) {
    await Promise.resolve()
  }
}

describe('look-theme-loader', () => {
  beforeEach(() => {
    resetLookThemeLoaderForTests()
    localStorage.clear()
    resetUserPrefs()
  })

  afterEach(() => {
    cleanup()
    resetLookThemeLoaderForTests()
    resetUserPrefs()
    localStorage.clear()
    vi.restoreAllMocks()
  })

  it('loads every registered PictureId stylesheet through the exhaustive literal switch', async () => {
    expect(PICTURE_IDS).toHaveLength(16)
    for (const id of PICTURE_IDS) {
      expect(isLookThemeLoaded(id)).toBe(false)
      await ensureLookThemeLoaded(id)
      expect(isLookThemeLoaded(id)).toBe(true)
    }
  })

  it('deduplicates concurrent loads and memoizes completed look stylesheets', async () => {
    const flight = deferred()
    const importer = vi.fn((_look: PictureId) => flight.promise)
    setLookThemeImporterForTests(importer)

    const p1 = ensureLookThemeLoaded('glass')
    const p2 = ensureLookThemeLoaded('glass')
    preloadLookTheme('glass')

    expect(importer).toHaveBeenCalledTimes(1)
    expect(importer).toHaveBeenCalledWith('glass')
    expect(isLookThemeLoaded('glass')).toBe(false)

    flight.resolve()
    await Promise.all([p1, p2])
    expect(isLookThemeLoaded('glass')).toBe(true)

    await ensureLookThemeLoaded('glass')
    preloadLookTheme('glass')
    expect(importer).toHaveBeenCalledTimes(1)
  })

  it('clears failed flights so retries succeed and preloadLookTheme never leaks unhandled rejections', async () => {
    let failCarbon = true
    const importer = vi.fn(async (look: PictureId) => {
      if (look === 'carbon' && failCarbon) throw new Error('chunk 503')
      if (look === 'cloud') throw new Error('offline hover')
    })
    setLookThemeImporterForTests(importer)

    await expect(ensureLookThemeLoaded('carbon')).rejects.toThrow('chunk 503')
    expect(isLookThemeLoaded('carbon')).toBe(false)

    preloadLookTheme('cloud')
    await flushMicrotasks()
    expect(isLookThemeLoaded('cloud')).toBe(false)

    failCarbon = false
    await ensureLookThemeLoaded('carbon')
    expect(isLookThemeLoaded('carbon')).toBe(true)
    expect(importer).toHaveBeenCalledWith('carbon')
    expect(importer.mock.calls.filter(([look]) => look === 'carbon')).toHaveLength(2)
  })

  it('keeps data-dashboard-look synchronous and guards browser-bar chrome across rapid A -> B -> A and A -> dark switches', async () => {
    const bar = document.createElement('meta')
    bar.name = 'theme-color'
    bar.content = '#000000'
    const baseStyle = document.createElement('style')
    baseStyle.textContent = ':root { --bg-0: #0b121a; }'
    document.head.append(bar, baseStyle)

    const lookStyles: HTMLStyleElement[] = []
    const flights = new Map<PictureId, ReturnType<typeof deferred>>()
    const colors: Partial<Record<PictureId, string>> = {
      glass: '#112233',
      carbon: '#445566',
      cult: '#771122',
    }

    setLookThemeImporterForTests((look) => {
      const d = deferred()
      flights.set(look, d)
      return d.promise.then(() => {
        const bg = colors[look]
        if (bg) {
          const sheet = document.createElement('style')
          sheet.textContent = `:root[data-dashboard-look="${look}"] { --bg-0: ${bg}; }`
          document.head.append(sheet)
          lookStyles.push(sheet)
        }
      })
    })

    const dispose = initUserPrefs()
    try {
      expect(bar.content).toBe('#0b121a')

      // Switch to A ('glass'): attribute updates immediately, chunk still pending.
      updateUserPrefs({ theme: 'glass' })
      expect(document.documentElement.dataset.dashboardLook).toBe('glass')
      expect(document.documentElement.dataset.dashboardLookLoading).toBe('true')
      expect(bar.content).toBe('#0b121a')

      // Rapidly switch to B ('carbon') before A resolves.
      updateUserPrefs({ theme: 'carbon' })
      expect(document.documentElement.dataset.dashboardLook).toBe('carbon')
      expect(document.documentElement.dataset.dashboardLookLoading).toBe('true')

      // B resolves first: browser bar updates to B's surface and loading flag clears.
      flights.get('carbon')!.resolve()
      await flushMicrotasks()
      expect(document.documentElement.dataset.dashboardLookLoading).toBeUndefined()
      expect(bar.content).toBe('#445566')

      // Switch back to A ('glass') while A's initial flight is still pending.
      updateUserPrefs({ theme: 'glass' })
      expect(document.documentElement.dataset.dashboardLook).toBe('glass')
      expect(document.documentElement.dataset.dashboardLookLoading).toBe('true')

      // A settles now: the latest request (version 3) wins, clears loading, and syncs A's surface.
      flights.get('glass')!.resolve()
      await flushMicrotasks()
      expect(document.documentElement.dataset.dashboardLookLoading).toBeUndefined()
      expect(bar.content).toBe('#112233')

      // Switching back to an already-loaded look ('carbon') leaves dashboardLookLoading unset.
      updateUserPrefs({ theme: 'carbon' })
      expect(document.documentElement.dataset.dashboardLook).toBe('carbon')
      expect(document.documentElement.dataset.dashboardLookLoading).toBeUndefined()

      // Rapidly switch to 'cult' (slow) then back to 'dark' before 'cult' arrives.
      updateUserPrefs({ theme: 'cult' })
      expect(document.documentElement.dataset.dashboardLook).toBe('cult')
      expect(document.documentElement.dataset.dashboardLookLoading).toBe('true')
      updateUserPrefs({ theme: 'dark' })
      expect(document.documentElement.dataset.dashboardLook).toBeUndefined()
      expect(document.documentElement.dataset.dashboardLookLoading).toBeUndefined()
      expect(bar.content).toBe('#0b121a')

      const getComputedSpy = vi.spyOn(window, 'getComputedStyle')
      flights.get('cult')!.resolve()
      await flushMicrotasks()
      expect(getComputedSpy).not.toHaveBeenCalled()
      expect(document.documentElement.dataset.dashboardLookLoading).toBeUndefined()
      expect(bar.content).toBe('#0b121a')
    } finally {
      dispose()
      bar.remove()
      baseStyle.remove()
      for (const sheet of lookStyles) sheet.remove()
    }
  })

  it('clears dashboardLookLoading on chunk rejection and on initUserPrefs cleanup', async () => {
    const flights = new Map<PictureId, ReturnType<typeof deferred>>()
    setLookThemeImporterForTests((look) => {
      const d = deferred()
      flights.set(look, d)
      return d.promise
    })

    const dispose = initUserPrefs()
    try {
      updateUserPrefs({ theme: 'cloud' })
      expect(document.documentElement.dataset.dashboardLook).toBe('cloud')
      expect(document.documentElement.dataset.dashboardLookLoading).toBe('true')

      flights.get('cloud')!.reject(new Error('network 503'))
      await flushMicrotasks()
      expect(document.documentElement.dataset.dashboardLookLoading).toBeUndefined()

      // In-flight load cleared immediately when initUserPrefs is disposed.
      updateUserPrefs({ theme: 'lodge' })
      expect(document.documentElement.dataset.dashboardLookLoading).toBe('true')
    } finally {
      dispose()
    }
    expect(document.documentElement.dataset.dashboardLookLoading).toBeUndefined()
    flights.get('lodge')?.resolve()
    await flushMicrotasks()
    expect(document.documentElement.dataset.dashboardLookLoading).toBeUndefined()
  })

  it('preloads look stylesheets on pointerenter, pointerdown, and focus in ThemeChoices for picture looks and picture-based palettes only', async () => {
    const importer = vi.fn(async (_look: PictureId) => {})
    setLookThemeImporterForTests(importer)

    const dispose = initUserPrefs()
    try {
      const installed = installPalette({
        id: 'paper',
        name: '창호',
        base: 'ink',
        background: '#ffffef',
        panel: '#fefdec',
        text: '#111110',
        accent: '#623333',
        action: '#123861',
      }, false)
      expect(installed.ok).toBe(true)

      const { container } = render(h(ThemeChoices, {}))
      const swatch = (option: string) => {
        const el = container.querySelector<HTMLButtonElement>(`button[data-theme-option="${option}"]`)
        if (!el) throw new Error(`Missing theme option ${option}`)
        return el
      }

      fireEvent.pointerEnter(swatch('dark'))
      fireEvent.pointerDown(swatch('dark'))
      fireEvent.focus(swatch('light'))
      expect(importer).not.toHaveBeenCalled()

      fireEvent.pointerEnter(swatch('carbon'))
      fireEvent.pointerDown(swatch('dusk'))
      fireEvent.focus(swatch('cloud'))
      fireEvent.pointerEnter(swatch('palette:paper'))
      await flushMicrotasks()

      expect(importer.mock.calls.map(([look]) => look)).toEqual(['carbon', 'dusk', 'cloud', 'ink'])
    } finally {
      dispose()
    }
  })

  it('loads the base look stylesheet when selecting a local palette anchored to a picture look', async () => {
    const flight = deferred()
    const importer = vi.fn((_look: PictureId) => flight.promise)
    setLookThemeImporterForTests(importer)

    const dispose = initUserPrefs()
    try {
      const installed = installPalette({
        id: 'ocean',
        name: '심해',
        base: 'cult',
        background: '#101028',
        panel: '#202039',
        text: '#f0f8ff',
        accent: '#fff2a0',
        action: '#6efaff',
      }, true)
      expect(installed.ok).toBe(true)
      expect(document.documentElement.dataset.localPalette).toBe('ocean')
      expect(document.documentElement.dataset.dashboardLook).toBe('cult')
      expect(importer).toHaveBeenCalledTimes(1)
      expect(importer).toHaveBeenCalledWith('cult')

      flight.resolve()
      await flushMicrotasks()
      expect(isLookThemeLoaded('cult')).toBe(true)
    } finally {
      dispose()
    }
  })

  it('re-requests failed build CSS links after Vite seen[dep]=true and never poisons loadedLooks', async () => {
    vi.stubEnv('BASE_URL', '/dashboard/')
    const link = document.createElement('link')
    link.rel = 'stylesheet'
    link.href = '/dashboard/assets/theme-glass-test.css'

    // Simulate Vite 7.3.8 preload helper: 1st call appends <link> and rejects on error;
    // subsequent calls hit `dep in seen` and resolve `{}` without touching <link>.
    const importer = vi.fn(async (_look: PictureId) => ({}))
    importer.mockImplementationOnce(() => new Promise((_resolve, reject) => {
      link.addEventListener('error', () => reject(new Error('Unable to preload CSS')), { once: true })
      document.head.append(link)
    }))
    setLookThemeImporterForTests(importer)

    try {
      // Attempt 1 (e.g. failed hover preload while offline): link fails, importer rejects.
      await expect(ensureLookThemeLoaded('glass')).rejects.toThrow('Unable to preload CSS')
      expect(isLookThemeLoaded('glass')).toBe(false)

      // Attempt 2 while STILL offline: must re-request <link> and fail BEFORE hitting
      // Vite's poisoned `Promise.resolve({})`, never marking `loadedLooks`.
      await expect(ensureLookThemeLoaded('glass')).rejects.toThrow(/did not load/)
      expect(isLookThemeLoaded('glass')).toBe(false)
      expect(importer).toHaveBeenCalledTimes(1)

      // Now stylesheet succeeds on retry.
      const dispatch = HTMLLinkElement.prototype.dispatchEvent
      vi.spyOn(HTMLLinkElement.prototype, 'dispatchEvent').mockImplementation(function (this: HTMLLinkElement, event: Event) {
        return dispatch.call(this, event.type === 'error' ? new Event('load') : event)
      })
      await ensureLookThemeLoaded('glass')
      expect(isLookThemeLoaded('glass')).toBe(true)
      expect(importer).toHaveBeenCalledTimes(2)
      expect([...document.head.querySelectorAll('link')]).toEqual([link])
    } finally {
      link.remove()
      vi.unstubAllEnvs()
    }
  })

  it('notifies onLookLoadError only when an active selected look fails (never on hover preload or superseded switches)', async () => {
    const flights = new Map<PictureId, ReturnType<typeof deferred>>()
    setLookThemeImporterForTests((look) => {
      const d = deferred()
      flights.set(look, d)
      return d.promise
    })

    const onLookLoadError = vi.fn()
    const dispose = initUserPrefs({ onLookLoadError })
    try {
      // Hover preload failure must stay silent.
      preloadLookTheme('btop')
      flights.get('btop')!.reject(new Error('offline hover'))
      await flushMicrotasks()
      expect(onLookLoadError).not.toHaveBeenCalled()

      // Superseded selection failure must stay silent.
      updateUserPrefs({ theme: 'cult' })
      updateUserPrefs({ theme: 'dark' })
      flights.get('cult')!.reject(new Error('stale switch'))
      await flushMicrotasks()
      expect(onLookLoadError).not.toHaveBeenCalled()

      // Active selected look failure surfaces the error handler once.
      updateUserPrefs({ theme: 'metro' })
      flights.get('metro')!.reject(new Error('chunk 404'))
      await flushMicrotasks()
      expect(onLookLoadError).toHaveBeenCalledTimes(1)
      expect(onLookLoadError).toHaveBeenCalledWith('metro')
      expect(document.documentElement.dataset.dashboardLookLoading).toBeUndefined()
    } finally {
      dispose()
    }
  })

  it('increments useThemeRevision for both palette and document scopes when data-dashboard-look-loading clears', async () => {
    const flight = deferred()
    setLookThemeImporterForTests(() => flight.promise)

    function Probe() {
      const paletteRev = useThemeRevision('palette')
      const docRev = useThemeRevision('document')
      return h('div', { 'data-palette': String(paletteRev), 'data-doc': String(docRev) })
    }

    const dispose = initUserPrefs()
    try {
      const { container } = render(h(Probe, {}))
      const read = () => {
        const el = container.firstElementChild as HTMLElement
        return { palette: Number(el.dataset.palette), doc: Number(el.dataset.doc) }
      }

      act(() => { updateUserPrefs({ theme: 'ink' }) })
      await waitFor(() => {
        expect(read().palette).toBeGreaterThan(0)
        expect(read().doc).toBeGreaterThan(0)
      })
      const whileLoading = read()
      expect(document.documentElement.dataset.dashboardLookLoading).toBe('true')

      await act(async () => {
        flight.resolve()
        await flushMicrotasks()
      })
      expect(document.documentElement.dataset.dashboardLookLoading).toBeUndefined()
      await waitFor(() => {
        expect(read().palette).toBeGreaterThan(whileLoading.palette)
        expect(read().doc).toBeGreaterThan(whileLoading.doc)
      })
    } finally {
      dispose()
    }
  })
})
