import { act, cleanup, fireEvent, render, screen, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { PICTURE_THEMES, THEMES, type ThemePreset } from '../lib/appearance-names'
import { readArtifactFoundationTheme } from '../lib/artifact-theme-tokens'
import { h } from '../lib/html'
import {
  activeTheme, initUserPrefs, pictureChoice, resetUserPrefs, sanitizeUserPrefs, updateUserPrefs,
  DEFAULT_USER_PREFS, USER_PREFS_LIMITS, USER_PREFS_STORAGE_KEY, userPrefs,
} from '../lib/user-prefs'
import { makeSignedInSession } from '../test-support/auth-session'
import { AppearancePanel } from '../workspaces/account/appearance-panel'
import { buildPaletteCommands } from './command-palette'
import { resetShellStateForTests } from './shell-state'
import { ThemePicker } from './theme-picker'

const root = document.documentElement
const tile = (container: HTMLElement, theme: ThemePreset) => {
  const button = container.querySelector<HTMLButtonElement>(`button[data-theme-option="${theme}"]`)
  if (!button) throw new Error(`No button for ${theme}`)
  return button
}

describe('dashboard theme selection', () => {
  let dispose: () => void
  beforeEach(() => {
    resetUserPrefs()
    localStorage.clear()
    dispose = initUserPrefs()
  })

  afterEach(() => {
    cleanup()
    resetShellStateForTests()
    resetUserPrefs()
    dispose()
    vi.restoreAllMocks()
  })

  it('uses the same scale limits, density and language in commands and account controls', () => {
    const { min, max, step } = USER_PREFS_LIMITS.uiScale
    const session = makeSignedInSession({ role: 'admin' })
    updateUserPrefs({ language: 'en', uiScale: max, density: 'compact', accent: 'jade' })
    render(h(AppearancePanel, {}))
    const slider = screen.getByRole<HTMLInputElement>('slider', { name: 'Interface size' })
    const run = (id: string) => act(() => {
      const command = buildPaletteCommands(session).find(c => c.id === id)!
      command.run()
    })
    run('theme:zoom-in')
    expect(Number(slider.value)).toBe(max)
    run('theme:zoom-out')
    expect(Number(slider.value)).toBeCloseTo(max - step)
    fireEvent.input(slider, { target: { value: String(min) } })
    run('theme:zoom-out')
    expect(userPrefs.value.uiScale).toBe(min)
    run('theme:zoom-reset')
    expect(Number(slider.value)).toBe(DEFAULT_USER_PREFS.uiScale)
    const spacing = within(screen.getByRole('radiogroup', { name: 'Spacing' }))
    expect(spacing.getByRole('radio', { name: 'Compact', checked: true })).toBeTruthy()
    run('theme:cycle-density')
    const normal = spacing.getByRole('radio', { name: 'Normal', checked: true })
    fireEvent.keyDown(normal, { key: 'ArrowRight' })
    expect(spacing.getByRole('radio', { name: 'Roomy', checked: true })).toBe(document.activeElement)
    expect(userPrefs.value.density).toBe('comfortable')
    run('theme:cycle-density')
    expect(spacing.getByRole('radio', { name: 'Compact', checked: true })).toBeTruthy()
    expect(userPrefs.value).toMatchObject({ language: 'en', accent: 'jade', density: 'compact' })
  })

  it.each(PICTURE_THEMES)('saves %s without changing the Lanes view or the working surface', theme => {
    updateUserPrefs({ lanesLook: 'machine', accent: 'jade', reduceMotion: 'on' })
    render(h('div', null, h(ThemePicker, {}), h('textarea', {})))
    const draft = screen.getByRole<HTMLTextAreaElement>('textbox')
    fireEvent.input(draft, { target: { value: '내일 확인할 일' } })
    const trigger = screen.getByRole('button')
    fireEvent.click(trigger)
    const dialog = screen.getByRole('dialog')
    expect(document.activeElement).toBe(tile(dialog, 'dark'))
    fireEvent.click(tile(dialog, theme))

    expect(screen.queryByRole('dialog')).toBeNull()
    expect(document.activeElement).toBe(trigger)
    expect(screen.getByRole('textbox')).toBe(draft)
    expect(draft.value).toBe('내일 확인할 일')
    const stored = localStorage.getItem(USER_PREFS_STORAGE_KEY)
    if (stored === null) throw new Error('Theme was not saved')
    expect(sanitizeUserPrefs(JSON.parse(stored))).toMatchObject({
      theme, lanesLook: 'machine', accent: 'jade', reduceMotion: 'on',
    })
    expect(root.dataset.dashboardLook).toBe(theme)
    const { scheme } = THEMES[theme]
    expect(activeTheme.value).toBe(scheme)
    expect(root.dataset.theme).toBe(scheme === 'light' ? 'light' : undefined)
    expect(readArtifactFoundationTheme(root).colorScheme).toBe(activeTheme.value)

    fireEvent.click(trigger)
    expect(document.activeElement).toBe(tile(screen.getByRole('dialog'), theme))
    fireEvent.click(tile(screen.getByRole('dialog'), 'dark'))
    expect(root.dataset.dashboardLook).toBeUndefined()
    expect(userPrefs.value).toMatchObject({ theme: 'dark', lanesLook: 'machine', accent: 'jade' })
  })

  it('keeps the linked picture and saved workflow separate when choosing a quiet theme', () => {
    updateUserPrefs({ lanesLook: 'lodge', accent: 'jade' })
    render(h(ThemePicker, {}))
    const select = (id: 'quiet' | 'dusk') => {
      fireEvent.click(screen.getByRole('button'))
      fireEvent.click(tile(screen.getByRole('dialog'), id))
    }
    select('quiet')
    expect(activeTheme.value).toBe('light')
    expect(pictureChoice().artwork).toBe('quiet')
    expect(pictureChoice('dusk').artwork).toBe('dusk')
    act(() => { updateUserPrefs({ contrast: 'high' }) })
    select('dusk')
    expect(activeTheme.value).toBe('dark')
    expect(pictureChoice()).toEqual({ selected: 'dusk', artwork: null })
    expect(pictureChoice('quiet')).toEqual({ selected: 'quiet', artwork: null })
    act(() => { updateUserPrefs({ contrast: 'normal' }) })
    expect(pictureChoice().artwork).toBe('dusk')
    expect(pictureChoice('quiet').artwork).toBe('quiet')
    expect(userPrefs.value).toMatchObject({ theme: 'dusk', accent: 'jade', lanesLook: 'lodge' })
  })

  it('visits samples by keyboard and restores the opener on Escape without saving', () => {
    updateUserPrefs({ theme: 'ink' })
    render(h(ThemePicker, {}))
    const trigger = screen.getByRole('button')
    fireEvent.click(trigger)
    const dialog = screen.getByRole('dialog')
    const current = within(dialog).getByRole('button', { pressed: true })
    expect(current).toBe(tile(dialog, 'ink'))
    fireEvent.keyDown(current, { key: 'Home' })
    expect(document.activeElement).toBe(tile(dialog, 'dark'))
    fireEvent.keyDown(tile(dialog, 'dark'), { key: 'ArrowRight' })
    expect(document.activeElement).toBe(tile(dialog, 'glass'))
    fireEvent.keyDown(tile(dialog, 'glass'), { key: 'Escape' })
    expect(screen.queryByRole('dialog')).toBeNull()
    expect(document.activeElement).toBe(trigger)
    expect(userPrefs.value.theme).toBe('ink')
  })

  it('projects palette and profile choices immediately into the other controls', () => {
    const profile = render(h(AppearancePanel, {}))
    fireEvent.click(tile(profile.container, 'cult'))
    expect(root.dataset.dashboardLook).toBe('cult')
    const commands = buildPaletteCommands(makeSignedInSession())
    for (const theme of PICTURE_THEMES) {
      const command = commands.find(item => item.id === `theme:preset-${theme}`)
      if (!command) throw new Error(`Missing theme command for ${theme}`)
      act(() => { command.run() })
      expect(tile(profile.container, theme).getAttribute('aria-pressed')).toBe('true')
      expect(root.dataset.dashboardLook).toBe(theme)
    }
    fireEvent.click(tile(profile.container, 'paper-sepia'))
    expect(root.dataset.dashboardLook).toBeUndefined()
    expect(activeTheme.value).toBe('light')
  })

  it('explains the contrast override before choosing a picture and remembers the selection', () => {
    updateUserPrefs({ contrast: 'high' })
    render(h(ThemePicker, {}))
    fireEvent.click(screen.getByRole('button'))
    const dialog = screen.getByRole('dialog')
    const option = tile(dialog, 'glass')
    const note = within(dialog).getByRole('status')
    expect(document.getElementById(option.getAttribute('aria-describedby') ?? '')).toBe(note)
    fireEvent.click(option)
    expect(root.dataset.dashboardLook).toBeUndefined()
    expect(userPrefs.value.theme).toBe('glass')
    act(() => { updateUserPrefs({ contrast: 'normal' }) })
    expect(root.dataset.dashboardLook).toBe('glass')
  })

  it('follows live contrast changes and restores the same artwork without rewriting preferences', () => {
    dispose()
    const contrast = window.matchMedia('(prefers-contrast: more)')
    const forced = window.matchMedia('(forced-colors: active)')
    const match = window.matchMedia.bind(window)
    vi.spyOn(window, 'matchMedia').mockImplementation(query =>
      query === contrast.media ? contrast : query === forced.media ? forced : match(query))
    const setMatches = (query: MediaQueryList, matches: boolean) => {
      Object.defineProperty(query, 'matches', { configurable: true, value: matches })
      query.dispatchEvent(new Event('change'))
    }
    updateUserPrefs({ theme: 'machine' })
    dispose = initUserPrefs()
    const saved = localStorage.getItem(USER_PREFS_STORAGE_KEY)
    setMatches(contrast, true)
    expect(root.dataset.dashboardLook).toBeUndefined()
    expect(activeTheme.value).toBe('light')
    setMatches(contrast, false)
    expect(root.dataset.dashboardLook).toBe('machine')
    expect(localStorage.getItem(USER_PREFS_STORAGE_KEY)).toBe(saved)
    updateUserPrefs({ contrast: 'high' })
    expect(root.dataset.dashboardLook).toBeUndefined()
    updateUserPrefs({ contrast: 'normal' })
    setMatches(contrast, true)
    expect(root.dataset.dashboardLook).toBe('machine')
    setMatches(forced, true)
    expect(root.dataset.dashboardLook).toBeUndefined()
    setMatches(forced, false)
    expect(root.dataset.dashboardLook).toBe('machine')
  })
})
