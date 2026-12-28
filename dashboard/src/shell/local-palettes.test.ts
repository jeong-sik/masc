// @vitest-environment jsdom

import { act, cleanup, fireEvent, render, screen, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { PICTURE_THEMES, THEMES } from '../lib/appearance-names'
import { h } from '../lib/html'
import { PALETTE_FILE_BYTES, type LocalPalette } from '../lib/palette-format'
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
    expect(installPalette({ ...night, ...patch }).ok).toBe(false)
    expect(userPrefs.value.palettes).toEqual([])
    expect(root.hasAttribute('data-local-palette')).toBe(false)
  })

  it.each([
    { panel: night.text }, { background: night.action }, { text: night.panel },
    { accent: night.background }, { action: night.panel },
  ])('checks direction and legibility for both surfaces %o', patch => {
    expect(installPalette(day).ok).toBe(true)
    expect(installPalette({ ...night, ...patch })).toMatchObject({ ok: false, error: { kind: 'contrast' } })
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
    expect(installPalette({ ...(light ? night : day), base })).toMatchObject({ ok: false, error: { kind: 'direction' } })
    expect(removePalette(palette).ok).toBe(true)
    expect(root.style.getPropertyValue('--palette-action')).toBe('')
    expect(root.dataset.dashboardLook).toBe(base)
    expect(saved().theme).toBe(base)
  })

  it('keeps ambiguous JSON out of both import and restored choices, preserving the source for recovery', async () => {
    installPalette(night)
    render(h(AppearancePanel, {}))
    fireEvent.click(screen.getByText('내 팔레트'))
    // Both names decode to "base". Taking only the last would install a valid file.
    const source = '{"b\\u0061se":"dark",' + JSON.stringify(day).slice(1)
    const key = 'masc:palette:v1:' + day.id
    const file = { size: source.length, text: async () => source }
    fireEvent.change(screen.getByLabelText('팔레트 가져오기'), { target: { files: [file] } })
    await screen.findByRole('alert')
    expect(localStorage.getItem(key)).toBeNull()
    localStorage.setItem(key, source)
    act(() => { window.dispatchEvent(new StorageEvent('storage', { key })) })
    expect(screen.getByRole('group', { name: '읽을 수 없는 팔레트 · paper' })).toBeTruthy()
    expect(localStorage.getItem(key)).toBe(source)
    expect(saved()).toMatchObject({ theme: 'palette:ocean', palettes: [night] })
    expect(root.dataset.localPalette).toBe(night.id)
  })

  it('edits each scheme separately, respects an ID claimed in another tab and applies only a valid draft', () => {
    installPalette(night)
    render(h(AppearancePanel, {}))
    fireEvent.click(screen.getByText('내 팔레트'))
    const toggle = screen.getByRole('button', { name: '직접 만들기' })
    fireEvent.click(toggle)
    const edit = (name: string, value: string) => fireEvent.change(screen.getByLabelText(name), { target: { value } })
    const save = screen.getByRole<HTMLButtonElement>('button', { name: '저장하고 적용' })
    const download = screen.getByRole<HTMLButtonElement>('button', { name: 'JSON 받기' })
    edit('팔레트 이름', '  별빛  ')
    edit('팔레트 ID', 'star')
    edit('바탕 테마', 'dusk')
    edit('버튼', '#')
    expect(download.disabled).toBe(true)
    expect(root.querySelector('.dl-maker [data-palette-sample]')).toBeNull()
    edit('버튼', '#f5ffff')
    expect(root.querySelector<HTMLElement>('.dl-maker [data-palette-sample]')?.style.getPropertyValue('--palette-action')).toBe('#f5ffff')
    act(() => { updateUserPrefs({ contrast: 'high' }) })
    expect(root.querySelector('.dl-maker [data-palette-sample]')).toBeNull()
    expect(download.disabled).toBe(false)
    act(() => { updateUserPrefs({ contrast: 'normal' }) })
    edit('바탕 테마', 'quiet')
    edit('패널 색 고르기', day.panel)
    edit('버튼', day.panel)
    fireEvent.click(save)
    expect(download.disabled).toBe(true)
    expect(saved()).toMatchObject({ theme: 'palette:ocean', palettes: [night] })
    edit('버튼', day.action)
    expect(save.disabled).toBe(false)
    fireEvent.click(toggle)
    fireEvent.click(toggle)
    edit('바탕 테마', 'lodge')
    expect(screen.getByLabelText<HTMLInputElement>('버튼').value).toBe('#f5ffff')
    const key = 'masc:palette:v1:star'
    const other = { ...day, id: 'star' }
    localStorage.setItem(key, JSON.stringify(other))
    act(() => { window.dispatchEvent(new StorageEvent('storage', { key })) })
    expect(save.disabled).toBe(true)
    expect(download.disabled).toBe(false)
    expect(root.dataset.localPalette).toBe(night.id)
    edit('팔레트 ID', 'star-2')
    fireEvent.click(save)
    expect(saved()).toMatchObject({ theme: 'palette:star-2', palettes: [
      night, other, { id: 'star-2', name: '별빛', base: 'lodge', action: '#f5ffff' },
    ] })
    expect(root.dataset.dashboardLook).toBe('lodge')
    expect(root.style.getPropertyValue('--palette-action')).toBe('#f5ffff')
    expect(localStorage.getItem(key)).toBe(JSON.stringify(other))
    expect(save.disabled).toBe(true)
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
    await screen.findByRole('group', { name: '창호 · paper', current: true })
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
    const trigger = screen.getByRole('button', { name: '테마 · 심해 · ocean' })
    fireEvent.click(trigger)
    const picker = within(screen.getByRole('dialog'))
    expect(document.activeElement).toBe(picker.getByRole('button', { pressed: true }))
    fireEvent.click(picker.getByRole('button', { name: '창호 · paper' }))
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

  it('keeps the selected file distinct from the last import across languages, commands and removal', async () => {
    const twin = { ...day, name: night.name }
    installPalette(night)
    render(h(AppearancePanel, {}))
    fireEvent.click(screen.getByText('내 팔레트'))
    const input = screen.getByLabelText('팔레트 가져오기')
    const details = input.closest('details')!
    const library = within(details)
    const status = details.querySelector('[aria-live="polite"]')!
    const current = () => library.getByRole('group', { current: true })
    const ocean = current()
    const file = { size: 240, text: async () => JSON.stringify(twin) }
    fireEvent.change(input, { target: { files: [file] } })
    const paper = await library.findByRole('group', { name: '심해 · paper', current: true })
    expect(current()).toBe(paper)
    expect(root.dataset.localPalette).toBe(day.id)
    const added = status.textContent
    expect(added).toContain(twin.id)
    fireEvent.click(screen.getByRole('button', { name: '심해 · ocean', pressed: false }))
    expect(current()).toBe(ocean)
    expect(root.dataset.localPalette).toBe(night.id)
    expect(status.textContent).toBe(added)
    act(() => { updateUserPrefs({ language: 'en' }) })
    expect(status.textContent).not.toBe(added)
    expect(status.textContent).toContain(twin.id)
    expect(current()).toBe(ocean)
    const command = buildPaletteCommands(makeSignedInSession()).find(c => c.label === 'Theme · 심해 · paper')
    if (!command) throw new Error('Missing command for the second palette')
    act(() => { command.run() })
    expect(current()).toBe(paper)
    expect(saved().theme).toBe('palette:paper')
    fireEvent.click(within(ocean).getByRole('button', { name: 'Remove' }))
    fireEvent.click(within(ocean).getByRole('button', { name: 'Confirm removal' }))
    expect(saved()).toMatchObject({ theme: 'palette:paper', palettes: [twin] })
    expect(current()).toBe(paper)
    expect(document.activeElement).toBe(input)
    expect(status.textContent).toContain(night.id)
    act(() => {
      savePaletteFile(night)
      window.dispatchEvent(new StorageEvent('storage', { key: 'masc:palette:v1:ocean' }))
    })
    expect(library.getByRole('group', { name: '심해 · ocean' })).toBeTruthy()
    expect(status.textContent).toBe('')
    expect(current()).toBe(paper)
  })

  it('drops the import result and old confirmation when another tab replaces the file', async () => {
    render(h(AppearancePanel, {}))
    fireEvent.click(screen.getByText('내 팔레트'))
    const input = screen.getByLabelText('팔레트 가져오기')
    const details = input.closest('details')!
    const library = within(details)
    const status = details.querySelector('[aria-live="polite"]')!
    const file = { size: 240, text: async () => JSON.stringify(night) }
    fireEvent.change(input, { target: { files: [file] } })
    const row = await library.findByRole('group', { name: '심해 · ocean', current: true })
    fireEvent.click(within(row).getByRole('button', { name: '삭제' }))
    expect(within(row).getByRole('button', { name: '삭제 확인' })).toBeTruthy()
    expect(status.textContent).toContain(night.id)
    const replacement = { ...day, name: night.name, id: night.id }
    act(() => {
      localStorage.setItem('masc:palette:v1:ocean', JSON.stringify(replacement))
      window.dispatchEvent(new StorageEvent('storage', { key: 'masc:palette:v1:ocean' }))
    })
    expect(library.queryByRole('button', { name: '삭제 확인' })).toBeNull()
    expect(status.textContent).toBe('')
    expect(library.getByRole('group', { name: '심해 · ocean', current: true })).toBe(row)
    expect(root.dataset.dashboardLook).toBe(replacement.base)
    expect(saved().palettes).toEqual([replacement])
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
    await screen.findByRole('group', { name: '심해 · ocean' })
    expect(screen.queryByRole('group', { current: true })).toBeNull()
    expect(screen.getByRole('button', { name: '심해 · ocean', pressed: false })).toBeTruthy()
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
    await screen.findByRole('group', { name: '창호 · paper', current: true })
    await act(async () => { finish(JSON.stringify(night)) })
    expect(saved().palettes).toEqual([day])
    pick(async () => '{')
    await screen.findByRole('alert')
    expect(saved().palettes).toEqual([day])
    const tooBig = vi.fn(async () => '')
    pick(tooBig, PALETTE_FILE_BYTES + 1)
    expect(tooBig).not.toHaveBeenCalled()
    expect(screen.getByText(/16 KB/)).toBeTruthy()
    pick(() => Promise.reject(new Error('unavailable')))
    await screen.findByText('파일을 읽을 수 없습니다.')
    expect(saved().theme).toBe('palette:paper')
  })
})
