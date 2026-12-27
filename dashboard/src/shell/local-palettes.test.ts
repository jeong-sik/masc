// @vitest-environment jsdom

import { act, cleanup, fireEvent, render, screen, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { PICTURE_THEMES, THEMES } from '../lib/appearance-names'
import { h } from '../lib/html'
import { parsePalette, type LocalPalette } from '../lib/local-palettes'
import {
  activeTheme, initUserPrefs, installPalette, removePalette, resetAppearancePrefs,
  resetUserPrefs, sanitizeUserPrefs, updateUserPrefs, userPrefs, USER_PREFS_STORAGE_KEY,
} from '../lib/user-prefs'
import { readPaletteLibrary, savePaletteFile, deletePaletteFile } from '../lib/palette-storage'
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
  const files = readPaletteLibrary()
  if (!files.ok) throw new Error('Could not read installed palettes')
  const raw: unknown = JSON.parse(value)
  expect(raw).not.toHaveProperty('palettes')
  return { ...sanitizeUserPrefs(raw, files.value.palettes), palettes: files.value.palettes }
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

  it.each(PICTURE_THEMES)('uses %s for artwork and restores it when the palette is removed', base => {
    const light = THEMES[base].scheme === 'light'
    const palette = { ...(light ? day : night), base }
    expect(installPalette(palette).ok).toBe(true)
    expect(root.dataset.dashboardLook).toBe(base)
    expect(root.style.getPropertyValue('--palette-action')).toBe(palette.action)
    expect(saved().palettes).toEqual([palette])
    expect(installPalette({ ...(light ? night : day), base })).toEqual({ ok: false, error: 'contrast' })
    expect(removePalette(palette).ok).toBe(true)
    expect(root.style.getPropertyValue('--palette-action')).toBe('')
    expect(root.dataset.dashboardLook).toBe(base)
    expect(saved().theme).toBe(base)
  })

  it('preserves unreadable files and never selects them as themes', () => {
    expect(installPalette(night).ok).toBe(true)
    const collision = { ...day, id: night.id }
    expect(installPalette(collision)).toMatchObject({ ok: false, error: 'duplicate' })
    expect(saved().palettes).toEqual([night])
    expect(sanitizeUserPrefs({ theme: 'palette:paper' }, [night]).theme).toBe('dark')
    localStorage.setItem('masc:palette:v1:paper', '{')
    render(h(AppearancePanel, {}))
    act(() => { window.dispatchEvent(new StorageEvent('storage', { key: 'masc:palette:v1:paper' })) })
    expect(screen.getByText(/팔레트 1개를 읽지 못했습니다/)).toBeTruthy()
    act(() => { updateUserPrefs({ uiScale: 1.25 }) })
    expect(saved().palettes).toEqual([night])
    expect(localStorage.getItem('masc:palette:v1:paper')).toBe('{')
  })

  it('lets the user recover a blocked ID without deleting another palette or changing themes', async () => {
    installPalette(night)
    render(h(AppearancePanel, {}))
    fireEvent.click(screen.getByText('내 팔레트'))
    const key = 'masc:palette:v1:paper'
    localStorage.setItem(key, '{')
    const file = { size: 240, text: () => Promise.resolve(JSON.stringify(day)) }
    const pick = () => fireEvent.change(screen.getByLabelText('팔레트 가져오기'), { target: { files: [file] } })
    pick()
    const row = within(await screen.findByRole('group', { name: '읽을 수 없는 팔레트 · paper' }))
    expect(screen.getByRole('alert').textContent).toContain('같은 ID')
    fireEvent.click(row.getByRole('button', { name: '삭제' }))
    fireEvent.click(row.getByRole('button', { name: '취소' }))
    expect(localStorage.getItem(key)).toBe('{')
    fireEvent.click(row.getByRole('button', { name: '삭제' }))
    fireEvent.click(row.getByRole('button', { name: '삭제 확인' }))
    expect(localStorage.getItem(key)).toBeNull()
    expect(saved()).toMatchObject({ theme: 'palette:ocean', palettes: [night] })
    pick()
    await screen.findByText('창호 팔레트를 골랐습니다.')
    expect(saved()).toMatchObject({ theme: 'palette:paper', palettes: [night, day] })
  })

  it('refuses a stale removal if another tab repairs the unreadable file before its storage event', () => {
    const key = 'masc:palette:v1:paper'
    localStorage.setItem(key, JSON.stringify(night))
    window.dispatchEvent(new StorageEvent('storage', { key }))
    render(h(AppearancePanel, {}))
    fireEvent.click(screen.getByText('내 팔레트'))
    const row = within(screen.getByRole('group', { name: '읽을 수 없는 팔레트 · paper' }))
    fireEvent.click(row.getByRole('button', { name: '삭제' }))
    localStorage.setItem(key, JSON.stringify(day))
    fireEvent.click(row.getByRole('button', { name: '삭제 확인' }))
    expect(screen.getByRole('alert').textContent).toContain('다른 탭')
    expect(userPrefs.value.palettes).toEqual([day])
    expect(JSON.parse(localStorage.getItem(key) ?? 'null')).toEqual(day)
    expect(screen.queryByRole('button', { name: '삭제 확인' })).toBeNull()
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

  it('does not report a successful import on storage failure and keeps preferences usable', () => {
    render(h(AppearancePanel, {}))
    fireEvent.click(screen.getByText('내 팔레트'))
    vi.spyOn(Storage.prototype, 'setItem').mockImplementation(() => { throw new DOMException('quota') })
    expect(installPalette(day)).toEqual({ ok: false, error: 'storage' })
    expect(root.dataset.localPalette).toBeUndefined()
    act(() => { updateUserPrefs({ theme: 'ink' }) })
    expect(root.dataset.dashboardLook).toBe('ink')
    expect(screen.getByText(/화면 설정을 저장하지 못했습니다/)).toBeTruthy()
    vi.restoreAllMocks()
    act(() => { updateUserPrefs({ accent: 'jade' }) })
    expect(saved()).toMatchObject({ theme: 'ink', palettes: [] })
    expect(screen.queryByText(/화면 설정을 저장하지 못했습니다/)).toBeNull()
  })

  it('merges untimely preferences without deleting a file created in a different tab', () => {
    expect(savePaletteFile(night).ok).toBe(true)
    localStorage.setItem(USER_PREFS_STORAGE_KEY, JSON.stringify({ theme: 'palette:ocean', accent: 'jade' }))
    // Both writes are already visible, but the browser has not delivered the event yet.
    updateUserPrefs({ uiScale: 1.1 })
    expect(saved()).toMatchObject({ palettes: [night], theme: 'palette:ocean', accent: 'jade', uiScale: 1.1 })
    expect(installPalette(day).ok).toBe(true)
    expect(saved().palettes).toEqual([night, day])
    expect(deletePaletteFile(day).ok).toBe(true)
    expect(savePaletteFile({ ...day, name: '새 팔레트' }).ok).toBe(true)
    expect(removePalette(day)).toEqual({ ok: false, error: 'changed' })
    expect(saved().palettes.map(p => p.name)).toEqual([night.name, '새 팔레트'])
  })

  it('follows a storage event without writing it back or resurrecting a deleted palette', () => {
    expect(installPalette(day).ok).toBe(true)
    const key = USER_PREFS_STORAGE_KEY
    localStorage.setItem(key, JSON.stringify({ theme: 'ink', uiScale: 1.25 }))
    expect(deletePaletteFile(day).ok).toBe(true)
    const write = vi.spyOn(Storage.prototype, 'setItem')
    window.dispatchEvent(new StorageEvent('storage', { key }))
    window.dispatchEvent(new StorageEvent('storage', { key: 'masc:palette:v1:paper' }))
    expect(write).not.toHaveBeenCalled()
    expect(userPrefs.value).toMatchObject({ theme: 'ink', palettes: [], uiScale: 1.25 })
    expect(root.dataset.localPalette).toBeUndefined()
    expect(root.dataset.dashboardLook).toBe('ink')
  })

  it('keeps a newer theme selection when an import finishes and still adds the file', async () => {
    render(h(AppearancePanel, {}))
    fireEvent.click(screen.getByText('내 팔레트'))
    const file = { size: 240, text: () => Promise.resolve(JSON.stringify(night)) }
    act(() => {
      fireEvent.change(screen.getByLabelText('팔레트 가져오기'), { target: { files: [file] } })
      updateUserPrefs({ theme: 'ink' })
    })
    await screen.findByText(/심해 팔레트를 추가하고/)
    expect(saved()).toMatchObject({ theme: 'ink', palettes: [night] })
    expect(root.dataset.dashboardLook).toBe('ink')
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
