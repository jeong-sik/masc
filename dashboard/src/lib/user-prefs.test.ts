// @vitest-environment happy-dom
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { toggleHighContrast, toggleThemeMode } from '../shell/shell-state'
import {
  DEFAULT_USER_PREFS,
  LANES_LOOK_PREFS,
  USER_PREFS_STORAGE_KEY,
  activeContrast,
  activeTheme,
  cycleDensityPref,
  initUserPrefs,
  reducedMotion,
  resetAppearancePrefs,
  resetMicrophonePrefs,
  resetUserPrefs,
  sanitizeUserPrefs,
  stepUiScale,
  updateUserPrefs,
  userPrefs,
} from './user-prefs'
import {
  enumerateMicrophones,
  startMicLevelProbe,
} from './microphone'

describe('user-prefs store, schema clamping & DOM sync', () => {
  beforeEach(() => {
    localStorage.clear()
    document.documentElement.removeAttribute('data-theme')
    document.documentElement.removeAttribute('data-theme-preset')
    document.documentElement.removeAttribute('data-accent')
    document.documentElement.removeAttribute('data-contrast')
    document.documentElement.removeAttribute('data-density')
    document.documentElement.removeAttribute('data-chat-layout')
    document.documentElement.removeAttribute('data-chat-measure')
    document.documentElement.removeAttribute('data-reduce-motion')
    document.documentElement.removeAttribute('data-ui-font')
    document.documentElement.removeAttribute('data-code-font')
    document.documentElement.removeAttribute('data-lang')
    document.documentElement.removeAttribute('lang')
    resetUserPrefs()
  })

  afterEach(() => {
    vi.restoreAllMocks()
  })

  it('clamps numeric bounds and falls back cleanly on corrupt payloads', () => {
    expect(sanitizeUserPrefs(null)).toEqual(DEFAULT_USER_PREFS)
    expect(sanitizeUserPrefs('not-an-object')).toEqual(DEFAULT_USER_PREFS)
    expect(sanitizeUserPrefs([1, 2, 3])).toEqual(DEFAULT_USER_PREFS)

    const sanitized = sanitizeUserPrefs({
      theme: 'invalid-theme',
      accent: 'neon-pink',
      contrast: 'extreme',
      language: 'fr-FR',
      uiScale: 9.9,
      chatFontSize: 2,
      codeFontSize: 99,
      density: 'ultra',
      chatLayout: 'wide',
      chatMeasure: 'narrow',
      reduceMotion: 'maybe',
      uiFont: 'comic-sans',
      codeFont: 'typewriter',
      inputDeviceId: 12345,
      echoCancellation: false,
      noiseSuppression: 'yes',
    })

    expect(sanitized.theme).toBe('dark')
    expect(sanitized.accent).toBe('brass')
    expect(sanitized.contrast).toBe('auto')
    expect(sanitized.language).toBe('ko')
    expect(sanitizeUserPrefs({ language: 'en-US' }).language).toBe('en')
    expect(sanitized.uiScale).toBe(1.35)
    expect(sanitized.chatFontSize).toBe(12)
    expect(sanitized.codeFontSize).toBe(18)
    expect(sanitized.density).toBe('normal')
    expect(sanitized.chatLayout).toBe('cozy')
    expect(sanitized.chatMeasure).toBe('standard')
    expect(sanitized.reduceMotion).toBe('system')
    expect(sanitized.uiFont).toBe('system')
    expect(sanitized.codeFont).toBe('mono')
    expect(sanitized.inputDeviceId).toBe('')
    expect(sanitized.echoCancellation).toBe(false)
    expect(sanitized.noiseSuppression).toBe(true)
  })

  it('gives the browser bar the page colour when the style sheet loads after the start', () => {
    const bar = document.createElement('meta')
    bar.name = 'theme-color'
    bar.content = '#0b121a'
    const sheet = document.createElement('style')
    sheet.textContent = ':root { --bg-0: #071d22; }'
    document.head.append(bar)
    const dispose = initUserPrefs()
    try {
      expect(bar.content).toBe('#0b121a')
      document.head.append(sheet)
      window.dispatchEvent(new Event('load'))
      expect(bar.content).toBe('#071d22')
    } finally {
      dispose()
      bar.remove()
      sheet.remove()
    }
  })

  it('applies dataset attributes and CSS variables onto documentElement', () => {
    const dispose = initUserPrefs()
    try {
      updateUserPrefs({
        theme: 'paper-sepia',
        accent: 'jade',
        contrast: 'high',
        language: 'en',
        uiScale: 1.15,
        chatFontSize: 16,
        codeFontSize: 14,
        density: 'compact',
        chatLayout: 'compact',
        chatMeasure: 'wide',
        reduceMotion: 'on',
        uiFont: 'mono',
        codeFont: 'sans',
      })

      const root = document.documentElement
      expect(root.dataset.theme).toBe('light')
      expect(root.dataset.themePreset).toBe('paper-sepia')
      expect(root.dataset.accent).toBe('jade')
      expect(root.dataset.contrast).toBe('high')
      expect(root.dataset.lang).toBe('en')
      expect(root.lang).toBe('en')
      expect(root.dataset.density).toBe('compact')
      expect(root.dataset.chatLayout).toBe('compact')
      expect(root.dataset.chatMeasure).toBe('wide')
      expect(root.dataset.reduceMotion).toBe('on')
      expect(root.dataset.uiFont).toBe('mono')
      expect(root.dataset.codeFont).toBe('sans')

      expect(root.style.getPropertyValue('--ui-scale')).toBe('1.15')
      expect(root.style.getPropertyValue('--chat-font-size')).toBe('16px')
      expect(root.style.getPropertyValue('--code-font-size')).toBe('14px')
      expect(root.style.getPropertyValue('--density-scale')).toBe('0.82')
      expect(root.style.getPropertyValue('--chat-measure')).toBe('110ch')
      expect(root.style.getPropertyValue('--ui-font-family')).toBe('var(--font-mono)')
      expect(root.style.getPropertyValue('--code-font-family')).toBe('var(--font-sans)')
    } finally {
      dispose()
    }
  })

  it('follows the OS motion request without overwriting the dashboard choice', () => {
    const media = '(prefers-reduced-motion: reduce)'
    const system = Object.assign(new EventTarget(), { media, matches: true })
    const read = window.matchMedia.bind(window)
    vi.spyOn(window, 'matchMedia').mockImplementation(query =>
      query === media ? system as MediaQueryList : read(query))
    const change = (matches: boolean) => {
      system.matches = matches
      system.dispatchEvent(new Event('change'))
    }
    const root = document.documentElement
    const stop = initUserPrefs()
    try {
      expect(userPrefs.value.reduceMotion).toBe('system')
      expect(reducedMotion.value).toBe(true)
      expect(root.dataset.reduceMotion).toBe('on')
      change(false)
      expect(reducedMotion.value).toBe(false)
      expect(root.dataset.reduceMotion).toBe('system')

      updateUserPrefs({ reduceMotion: 'on' })
      change(true)
      change(false)
      expect(reducedMotion.value).toBe(true)
      expect(root.dataset.reduceMotion).toBe('on')

      updateUserPrefs({ reduceMotion: 'off' })
      change(true)
      expect(reducedMotion.value).toBe(true)
      expect(root.dataset.reduceMotion).toBe('on')
      expect(JSON.parse(localStorage.getItem(USER_PREFS_STORAGE_KEY)!).reduceMotion).toBe('off')
      change(false)
      expect(reducedMotion.value).toBe(false)
      expect(root.dataset.reduceMotion).toBe('off')
    } finally {
      stop()
    }
    change(true)
    expect(reducedMotion.value).toBe(false)
  })

  it('projects OS changes without replacing the saved system preset', () => {
    let matches = false
    const listeners: Array<(ev: MediaQueryListEvent) => void> = []
    const mockMql = {
      get matches() { return matches },
      media: '(prefers-color-scheme: light)',
      addEventListener: (_type: string, cb: (ev: MediaQueryListEvent) => void) => {
        listeners.push(cb)
      },
      removeEventListener: vi.fn(),
    }
    vi.spyOn(window, 'matchMedia').mockReturnValue(mockMql as unknown as MediaQueryList)

    const dispose = initUserPrefs()
    try {
      updateUserPrefs({ theme: 'system' })
      expect(document.documentElement.dataset.theme).toBeUndefined()
      expect(document.documentElement.dataset.themePreset).toBe('dark')

      matches = true
      for (const listener of listeners) {
        listener({ matches: true } as MediaQueryListEvent)
      }
      expect(document.documentElement.dataset.theme).toBe('light')
      expect(document.documentElement.dataset.themePreset).toBe('light')

      expect(activeTheme.value).toBe('light')
      expect(JSON.parse(localStorage.getItem(USER_PREFS_STORAGE_KEY)!).theme).toBe('system')
      expect(toggleThemeMode()).toBe('dark')
      expect(toggleHighContrast()).toBe('high')
      expect(userPrefs.value.theme).toBe('dark')
      expect(userPrefs.value.contrast).toBe('high')
    } finally {
      dispose()
    }
  })

  it('cycles density, steps UI scale within limits, and resets appearance and microphone settings independently', () => {
    expect(cycleDensityPref()).toBe('comfortable')
    expect(cycleDensityPref()).toBe('compact')
    expect(cycleDensityPref()).toBe('normal')

    expect(stepUiScale(0.5)).toBe(1.35)
    expect(stepUiScale(-1.0)).toBe(0.85)

    updateUserPrefs({ inputDeviceId: 'mic-1', noiseSuppression: false, accent: 'iris' })

    resetAppearancePrefs()
    expect(userPrefs.value.accent).toBe('brass')
    expect(userPrefs.value.uiScale).toBe(1)
    expect(userPrefs.value.inputDeviceId).toBe('mic-1')
    expect(userPrefs.value.noiseSuppression).toBe(false)

    resetMicrophonePrefs()
    expect(userPrefs.value.inputDeviceId).toBe('')
    expect(userPrefs.value.noiseSuppression).toBe(true)
    expect(localStorage.getItem(USER_PREFS_STORAGE_KEY)).not.toBeNull()
  })

  it('keeps a chosen Lanes picture and returns to the list on reset or a missing choice', () => {
    expect(sanitizeUserPrefs({}).lanesLook).toBe('list')
    expect(sanitizeUserPrefs({ lanesLook: 'a-look-that-was-removed' }).lanesLook).toBe('list')
    for (const lanesLook of LANES_LOOK_PREFS) {
      updateUserPrefs({ lanesLook })
      expect(sanitizeUserPrefs(JSON.parse(localStorage.getItem(USER_PREFS_STORAGE_KEY)!)).lanesLook).toBe(lanesLook)
    }
    resetAppearancePrefs()
    expect(userPrefs.value.lanesLook).toBe('list')
  })

  it('projects the saved preset and persists shell toggles through user preferences', () => {
    updateUserPrefs({ theme: 'paper-sepia', contrast: 'high' })
    const dispose = initUserPrefs()
    try {
      expect(document.documentElement.dataset.themePreset).toBe('paper-sepia')
      expect(activeTheme.value).toBe('light')
      expect(activeContrast.value).toBe('high')

      expect(toggleThemeMode()).toBe('dark')
      expect(toggleHighContrast()).toBe('normal')
      expect(document.documentElement.dataset.theme).toBeUndefined()
      expect(document.documentElement.dataset.contrast).toBe('normal')
      expect(JSON.parse(localStorage.getItem(USER_PREFS_STORAGE_KEY)!)).toMatchObject({
        theme: 'dark',
        contrast: 'normal',
      })
    } finally {
      dispose()
    }
  })

  it('honors ?theme=light, ?contrast=high, and ?lang=en URL parameters over stored defaults and syncs activeTheme', () => {
    updateUserPrefs({ theme: 'dark', contrast: 'normal', language: 'ko' })
    const prevUrl = window.location.href
    window.history.replaceState(null, '', '/?theme=light&contrast=high&lang=en')
    const dispose = initUserPrefs()
    try {
      expect(document.documentElement.dataset.theme).toBe('light')
      expect(document.documentElement.dataset.themePreset).toBe('light')
      expect(document.documentElement.dataset.contrast).toBe('high')
      expect(document.documentElement.dataset.lang).toBe('en')
      expect(document.documentElement.lang).toBe('en')
      expect(userPrefs.value.language).toBe('en')
      expect(activeTheme.value).toBe('light')
      expect(activeContrast.value).toBe('high')
    } finally {
      dispose()
      window.history.replaceState(null, '', prevUrl)
    }
  })
})

describe('microphone enumeration and level probe', () => {
  beforeEach(() => {
    resetUserPrefs()
  })

  afterEach(() => {
    vi.restoreAllMocks()
  })

  it('enumerates usable microphones and applies saved constraints to the level probe', async () => {
    expect(await enumerateMicrophones()).toEqual([])

    const stopTrack = vi.fn()
    const closeCtx = vi.fn(async () => {})
    const disconnect = vi.fn()

    const mockStream = { getTracks: () => [{ stop: stopTrack }] }
    const mockGetUserMedia = vi.fn(async () => mockStream)
    Object.defineProperty(navigator, 'mediaDevices', {
      configurable: true,
      value: {
        enumerateDevices: vi.fn(async () => [
          { deviceId: 'mic-1', label: 'Studio Mic', kind: 'audioinput' },
          { deviceId: 'spk-1', label: 'Monitor Out', kind: 'audiooutput' },
          { deviceId: '', label: '', kind: 'audioinput' },
        ]),
        getUserMedia: mockGetUserMedia,
      },
    })

    const listed = await enumerateMicrophones()
    expect(listed.map((device) => device.label)).toEqual(['Studio Mic'])

    class FakeAudioContext {
      state = 'running'
      createMediaStreamSource() {
        return { connect: vi.fn(), disconnect }
      }
      createAnalyser() {
        return {
          fftSize: 256,
          getByteTimeDomainData: (arr: Uint8Array) => {
            arr.fill(140)
          },
        }
      }
      close = closeCtx
    }
    vi.stubGlobal('AudioContext', FakeAudioContext)

    updateUserPrefs({ inputDeviceId: 'mic-1', echoCancellation: false })
    const levels: number[] = []
    const handle = await startMicLevelProbe({
      onLevel: (v) => levels.push(v),
    })
    expect(handle).not.toBeNull()
    expect(mockGetUserMedia).toHaveBeenCalledWith({
      audio: {
        deviceId: { ideal: 'mic-1' },
        echoCancellation: false,
        noiseSuppression: true,
        autoGainControl: true,
      },
    })
    expect(levels.length).toBeGreaterThan(0)

    handle?.stop()
    expect(stopTrack).toHaveBeenCalledTimes(1)
    expect(disconnect).toHaveBeenCalledTimes(1)
    expect(closeCtx).toHaveBeenCalledTimes(1)
    expect(levels[levels.length - 1]).toBe(0)
  })
})
