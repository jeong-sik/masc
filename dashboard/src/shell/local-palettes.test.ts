// @vitest-environment jsdom

import { act, cleanup, fireEvent, render, screen, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { h } from '../lib/html'
import { parsePalette, type LocalPalette } from '../lib/local-palettes'
import {
  activeTheme, initUserPrefs, installPalette, removePalette, resetAppearancePrefs,
  resetUserPrefs, sanitizeUserPrefs, updateUserPrefs, userPrefs, USER_PREFS_STORAGE_KEY,
} from '../lib/user-prefs'
import { makeSignedInSession } from '../test-support/auth-session'
import { AppearancePanel } from '../workspaces/account/appearance-panel'
import { buildPaletteCommands } from './command-palette'
import { resetShellStateForTests } from './shell-state'
import { ThemePicker } from './theme-picker'

const night: LocalPalette = {
  id: 'ocean', name: '심해', base: 'cult', background: '#101028', panel: '#202039',
  text: '#f0f8ff', accent: '#fff2a0', action: '#6efaff',
}
const day: LocalPalette = {
  id: 'paper', name: '창호', base: 'ink', background: '#ffffef', panel: '#fefdec',
  text: '#111110', accent: '#623333', action: '#123861',
}
const root = document.documentElement
function saved() {
  const value = localStorage.getItem(USER_PREFS_STORAGE_KEY)
  if (value === null) throw new Error('Missing saved preferences')
  return sanitizeUserPrefs(JSON.parse(value))
}

describe('local palettes', () => {
  let dispose: () => void
  beforeEach(() => {
    resetUserPrefs()
    localStorage.clear()
    dispose = initUserPrefs()
  })
  afterEach(() => {
    cleanup()
    vi.restoreAllMocks()
    resetUserPrefs()
    resetShellStateForTests()
    dispose()
  })

  it.each([
    { base: 'system' }, { base: 'palette:other' }, { id: 'bad/id' }, { name: '  ' },
    { name: 'hidden\u202etext' }, { text: '#abc' }, { accent: 'var(--fg-1)' },
    { action: 'url(/other)' }, { css: 'html {}' }, { plugin: 'sidebar' },
  ])('rejects invalid, executable or feature-specific fields %o', patch => {
    expect(parsePalette({ ...night, ...patch })).toMatchObject({ ok: false, error: 'format' })
  })

  it.each([
    { panel: night.text }, { background: night.action }, { text: night.panel },
    { accent: night.background }, { action: night.panel }, { base: 'light' },
  ])('checks direction and legibility for both surfaces %o', patch => {
    expect(installPalette(day).ok).toBe(true)
    expect(installPalette({ ...night, ...patch })).toMatchObject({ ok: false, error: 'contrast' })
    expect(userPrefs.value.theme).toBe('palette:paper')
    expect(saved().palettes).toEqual([day])
  })

  it('does not replace a stored ID and discards corrupt or missing entries on load', () => {
    expect(installPalette(night).ok).toBe(true)
    const collision = { ...day, id: night.id }
    expect(installPalette(collision)).toMatchObject({ ok: false, error: 'duplicate' })
    expect(saved().palettes).toEqual([night])
    expect(sanitizeUserPrefs({
      palettes: [false, night, { ...day, text: '#fff' }, collision], theme: 'palette:paper',
    })).toMatchObject({ palettes: [night], theme: 'dark' })
  })

  it('shares commands, picker focus and profile selection without altering the Lanes scene', () => {
    updateUserPrefs({ lanesLook: 'glass', accent: 'rose' })
    installPalette(night)
    installPalette(day)
    const panel = render(h('div', null, h(ThemePicker, {}), h(AppearancePanel, {})))
    const cmd = buildPaletteCommands(makeSignedInSession()).find(c => c.id === 'theme:preset-palette:ocean')
    if (!cmd) throw new Error('Missing custom theme in commands')
    act(() => { cmd.run() })
    expect(root.dataset.localPalette).toBe(night.id)
    expect(root.dataset.dashboardLook).toBe(night.base)
    expect(root.style.getPropertyValue('--palette-action')).toBe(night.action)
    expect(activeTheme.value).toBe('dark')
    const trigger = screen.getByRole('button', { name: '테마 · 심해' })
    fireEvent.click(trigger)
    const picker = within(screen.getByRole('dialog'))
    expect(document.activeElement).toBe(picker.getByRole('button', { pressed: true }))
    fireEvent.click(picker.getByRole('button', { name: day.name }))
    expect(activeTheme.value).toBe('light')
    expect(document.activeElement).toBe(trigger)
    expect(panel.container.querySelector('[data-theme-option="palette:paper"]')?.getAttribute('aria-pressed')).toBe('true')
    expect(saved()).toMatchObject({ theme: 'palette:paper', accent: 'rose', lanesLook: 'glass' })
    act(() => { updateUserPrefs({ contrast: 'high' }) })
    expect(root.dataset.localPalette).toBeUndefined()
    expect(root.style.getPropertyValue('--palette-text')).toBe('')
    expect(saved().theme).toBe('palette:paper')
    act(() => { updateUserPrefs({ contrast: 'normal' }) })
    expect(root.dataset.localPalette).toBe(day.id)
    act(() => { removePalette(night) })
    expect(saved().theme).toBe('palette:paper')
    act(() => { removePalette(day) })
    expect(saved()).toMatchObject({ theme: day.base, palettes: [], lanesLook: 'glass' })
    expect(root.dataset.localPalette).toBeUndefined()
    expect(root.dataset.dashboardLook).toBe('ink')
  })

  it('keeps imported files when resetting appearance and supports an unillustrated base', () => {
    installPalette({ ...night, base: 'dark' })
    expect(root.dataset.localPalette).toBe(night.id)
    expect(root.dataset.dashboardLook).toBeUndefined()
    resetAppearancePrefs()
    expect(root.dataset.localPalette).toBeUndefined()
    expect(saved().palettes).toHaveLength(1)
  })

  it('keeps the selection in this tab and reports unavailable storage', () => {
    render(h(AppearancePanel, {}))
    fireEvent.click(screen.getByText('내 팔레트'))
    vi.spyOn(Storage.prototype, 'setItem').mockImplementation(() => { throw new DOMException('quota') })
    act(() => { installPalette(day) })
    expect(root.dataset.localPalette).toBe(day.id)
    expect(screen.getByText(/브라우저에 저장하지 못했습니다/)).toBeTruthy()
    vi.restoreAllMocks()
    act(() => { updateUserPrefs({ accent: 'jade' }) })
    expect(saved().palettes).toEqual([day])
    expect(screen.queryByText(/브라우저에 저장하지 못했습니다/)).toBeNull()
  })

  it('ignores a late read after another file is chosen and reports malformed and oversized files', async () => {
    render(h(AppearancePanel, {}))
    fireEvent.click(screen.getByText('내 팔레트'))
    const input = screen.getByLabelText('팔레트 가져오기')
    const pick = (text: () => Promise<string>, size = 240) =>
      fireEvent.change(input, { target: { files: [{ size, text }] } })
    let finish: (text: string) => void = () => { throw new Error('No pending read') }
    const first = new Promise<string>(resolve => { finish = resolve })
    pick(() => first)
    pick(async () => JSON.stringify(day))
    await screen.findByText('창호 팔레트를 골랐습니다.')
    await act(async () => { finish(JSON.stringify(night)) })
    expect(saved().palettes).toEqual([day])
    pick(async () => '{')
    await screen.findByText(/여섯 자리/)
    const tooBig = vi.fn(async () => '')
    pick(tooBig, 16 * 1024 + 1)
    expect(tooBig).not.toHaveBeenCalled()
    expect(screen.getByText(/16 KB/)).toBeTruthy()
    pick(() => Promise.reject(new Error('unavailable')))
    await screen.findByText('파일을 읽을 수 없습니다.')
    expect(saved().theme).toBe('palette:paper')
  })
})
