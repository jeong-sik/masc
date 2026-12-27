// @vitest-environment happy-dom
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { h } from '../../lib/html'
import { render, act, fireEvent, getByRole } from '@testing-library/react'
import { resetShellStateForTests } from '../../shell/shell-state'
import { tCommon } from '../../lib/copy'
import {
  DEFAULT_USER_PREFS, activeContrast, activeTheme, initUserPrefs, resetUserPrefs, userPrefs,
} from '../../lib/user-prefs'
import { AppearancePanel } from './appearance-panel'
import { MicrophonePanel } from './microphone-panel'
import { ProfileSessionsTab } from './profile-tab'
import { makeSignedInSession } from '../../test-support/auth-session'

describe('how this browser shows and hears, on the account profile', () => {
  let container: HTMLDivElement
  let disposePrefs: () => void

  const choose = (row: string, choice: string) =>
    fireEvent.click(getByRole(getByRole(container, 'radiogroup', { name: row }), 'radio', { name: choice }))

  beforeEach(() => {
    localStorage.clear()
    container = document.createElement('div')
    document.body.appendChild(container)
    resetShellStateForTests()
    resetUserPrefs()
    disposePrefs = initUserPrefs()
  })

  afterEach(() => {
    disposePrefs()
    render(null, { container })
    container.remove()
    vi.restoreAllMocks()
  })

  it('updates theme presets, accents, sliders, density, live preview, and resets cleanly', async () => {
    function ReactiveCopyProbe() {
      return h('span', { 'data-testid': 'reactive-copy-probe' }, tCommon('apply'))
    }
    await act(async () => {
      render(h('div', null, h(AppearancePanel, {}), h(ReactiveCopyProbe, {})), { container })
    })

    // Select the black theme
    const midnightBtn = container.querySelector('[data-theme-option="midnight"]') as HTMLButtonElement
    await act(async () => {
      fireEvent.click(midnightBtn)
    })
    expect(userPrefs.value.theme).toBe('midnight')
    expect(document.documentElement.dataset.themePreset).toBe('midnight')
    expect(activeTheme.value).toBe('dark')

    // Select the light theme (updates the derived theme)
    const lightBtn = container.querySelector('[data-theme-option="light"]') as HTMLButtonElement
    await act(async () => {
      fireEvent.click(lightBtn)
    })
    expect(userPrefs.value.theme).toBe('light')
    expect(document.documentElement.dataset.theme).toBe('light')
    expect(activeTheme.value).toBe('light')

    // Select Jade accent
    const jadeBtn = container.querySelector('[data-accent-option="jade"]') as HTMLButtonElement
    await act(async () => {
      fireEvent.click(jadeBtn)
    })
    expect(userPrefs.value.accent).toBe('jade')
    expect(document.documentElement.dataset.accent).toBe('jade')

    // Adjust UI scale & chat font sliders
    const scaleSlider = container.querySelector('input[aria-label="전체 크기"]') as HTMLInputElement
    const chatSlider = container.querySelector('input[aria-label="대화 글자 크기"]') as HTMLInputElement
    await act(async () => {
      fireEvent.input(scaleSlider, { target: { value: '1.2' } })
      fireEvent.input(chatSlider, { target: { value: '18' } })
    })
    expect(container.querySelector('[data-pref-value="uiScale"]')?.textContent).toBe('120%')
    expect(container.querySelector('[data-pref-value="chatFontSize"]')?.textContent).toBe('18px')
    expect(document.documentElement.style.getPropertyValue('--chat-font-size')).toBe('18px')

    // Density & Reduce Motion & High Contrast
    await act(async () => {
      choose('화면 간격', '좁게')
      choose('움직임 줄이기', '켜기')
      choose('대비', '높게')
    })
    expect(document.documentElement.dataset.density).toBe('compact')
    expect(document.documentElement.dataset.reduceMotion).toBe('on')
    expect(activeContrast.value).toBe('high')

    // Font family selectors
    await act(async () => {
      choose('화면 글꼴', '명조')
      choose('코드 글꼴', '고딕')
    })
    expect(userPrefs.value.uiFont).toBe('serif')
    expect(userPrefs.value.codeFont).toBe('sans')
    expect(document.documentElement.dataset.uiFont).toBe('serif')
    expect(document.documentElement.dataset.codeFont).toBe('sans')
    expect(document.documentElement.style.getPropertyValue('--ui-font-family')).toContain('serif')
    expect(document.documentElement.style.getPropertyValue('--code-font-family')).toBe('var(--font-sans)')

    // Language selector via SegmentedControl reactively updates tCommon consumers
    expect(container.querySelector('[data-testid="reactive-copy-probe"]')?.textContent).toBe('적용')
    await act(async () => {
      choose('언어', 'English')
    })
    expect(userPrefs.value.language).toBe('en')
    expect(document.documentElement.dataset.lang).toBe('en')
    expect(document.documentElement.lang).toBe('en')
    expect(container.querySelector('[data-testid="reactive-copy-probe"]')?.textContent).toBe('Apply')
    expect(getByRole(container, 'slider', { name: 'Interface size' })).toBe(scaleSlider)
    const accents = getByRole(container, 'group', { name: 'Accent colour' })
    expect(getByRole(accents, 'button', { name: 'Green', pressed: true })).toBe(jadeBtn)
    expect(jadeBtn.querySelector('.up-accent-dot')).toBeNull()
    const follow = getByRole(accents, 'button', { name: 'Theme default', pressed: false })
    await act(async () => { fireEvent.click(follow) })
    expect(userPrefs.value).toMatchObject({
      theme: 'light', accent: DEFAULT_USER_PREFS.accent, language: 'en', uiScale: 1.2, contrast: 'high',
    })
    await act(async () => { choose('Contrast', 'Normal') })
    expect(jadeBtn.querySelector('.up-accent-dot')).not.toBeNull()
    await act(async () => { fireEvent.click(getByRole(accents, 'button', { name: 'Purple' })) })
    await act(async () => { choose('Language', '한국어') })
    expect(getByRole(container, 'button', { name: '보라', pressed: true }).getAttribute('data-accent-option')).toBe('iris')
    expect(userPrefs.value).toMatchObject({ theme: 'light', accent: 'iris', language: 'ko', contrast: 'normal' })
    await act(async () => { choose('언어', 'English') })

    // Reset button restores defaults
    await act(async () => {
      fireEvent.click(getByRole(container, 'button', { name: 'Reset appearance' }))
    })
    expect(userPrefs.value.theme).toBe('dark')
    expect(userPrefs.value.accent).toBe('brass')
    expect(userPrefs.value.language).toBe('ko')
    expect(document.documentElement.dataset.lang).toBe('ko')
    expect(container.querySelector('[data-testid="reactive-copy-probe"]')?.textContent).toBe('적용')
    expect(userPrefs.value.uiScale).toBe(1)
    expect(userPrefs.value.density).toBe('normal')
    expect(userPrefs.value.uiFont).toBe('system')
    expect(userPrefs.value.codeFont).toBe('mono')
  })

  it('updates and resets microphone processing settings', async () => {
    await act(async () => {
      render(h(MicrophonePanel, {}), { container })
    })

    const noiseSuppression = container.querySelector<HTMLInputElement>('input[aria-label="주변 소음 줄이기"]')!
    expect(noiseSuppression.checked).toBe(true)
    await act(async () => {
      // React reads a checkbox from its click, as a person changes it.
      fireEvent.click(noiseSuppression)
    })
    expect(userPrefs.value.noiseSuppression).toBe(false)

    await act(async () => {
      fireEvent.click(getByRole(container, 'button', { name: '마이크를 처음 값으로' }))
    })
    expect(userPrefs.value.noiseSuppression).toBe(true)
    expect(noiseSuppression.checked).toBe(true)
  })

  it('shows both to a member, with no tab or fold in between', async () => {
    vi.spyOn(globalThis, 'fetch').mockResolvedValue(
      new Response(JSON.stringify({ id: 'u-worker', role: 'worker' }), {
        status: 200,
        headers: { 'content-type': 'application/json' },
      }),
    )

    await act(async () => {
      render(
        h(ProfileSessionsTab, {
          session: makeSignedInSession({
            accountId: 'u-worker',
            email: 'worker@example.com',
            displayName: 'Worker User',
            role: 'worker',
            csrfToken: 'csrf-token',
          }),
        }),
        { container },
      )
    })

    expect(getByRole(container, 'region', { name: '이 브라우저의 화면' })).not.toBeNull()
    expect(getByRole(container, 'region', { name: '이 브라우저의 마이크' })).not.toBeNull()
  })
})
