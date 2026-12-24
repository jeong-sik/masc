import { act, cleanup, fireEvent, render } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { setUiLang } from '../../lib/copy'
import { currentRoute, navigate, resetRouterForTests } from '../../routes/router'
import { KeeperDetailTabs } from './keeper-detail-tabs'

describe('Keeper detail navigation', () => {
  beforeEach(() => {
    setUiLang('ko')
    document.documentElement.dataset.lang = 'ko'
    resetRouterForTests('/keepers/alpha/config')
  })

  afterEach(() => {
    cleanup()
    delete document.documentElement.dataset.lang
    setUiLang(null)
  })

  it('moves a single tab stop across the 5 grouped L1 tabs without navigating until activation', () => {
    const select = vi.fn()
    const view = render(html`
      <${KeeperDetailTabs} activeTab="config" onSelectTab=${select} panelId="detail" />
      <div id="detail"><button>Apply</button></div>
    `)
    const settings = view.getByRole('tab', { name: '설정' })
    const chat = view.getByRole('tab', { name: '대화' })
    const workspace = view.getByRole('tab', { name: '작업공간' })
    expect(view.getAllByRole('tab')).toHaveLength(5)
    act(() => { settings.focus() })
    expect(fireEvent.keyDown(settings, { key: 'ArrowLeft', altKey: true })).toBe(true)
    expect(fireEvent.keyDown(settings, { key: 'Home', keyCode: 229 })).toBe(true)
    expect(document.activeElement).toBe(settings)
    fireEvent.keyDown(settings, { key: 'Home' })
    expect(document.activeElement).toBe(chat)
    fireEvent.keyDown(chat, { key: 'ArrowLeft' })
    expect(document.activeElement).toBe(settings)
    fireEvent.keyDown(chat, { key: 'ArrowRight' })
    fireEvent.keyDown(view.getByRole('tab', { name: '기억' }), { key: 'ArrowRight' })
    expect(document.activeElement).toBe(workspace)
    expect(settings.getAttribute('aria-selected')).toBe('true')
    expect(view.getAllByRole('tab').filter(tab => tab.tabIndex === 0)).toEqual([workspace])
    expect(select).not.toHaveBeenCalled()
    act(() => { view.getByText('Apply').focus() })
    expect(view.getAllByRole('tab').filter(tab => tab.tabIndex === 0)).toEqual([settings])
    fireEvent.click(chat)
    expect(select).toHaveBeenCalledWith('chat')
  })

  it('uses the same grouped destination in the compact selector and renders L2 segments for workspace/settings', () => {
    const select = vi.fn()
    const view = render(html`<${KeeperDetailTabs} activeTab="config" onSelectTab=${select} panelId="detail" />`)
    const compact = view.getByRole('combobox') as HTMLSelectElement
    expect(compact.value).toBe('settings')
    expect(compact.getAttribute('aria-controls')).toBe(view.getByRole('tab', { selected: true }).getAttribute('aria-controls'))

    const l2Bar = view.getByTestId('keeper-l2-bar')
    expect(l2Bar.textContent).toContain('Keeper 설정')
    expect(l2Bar.textContent).toContain('프롬프트')
    expect(l2Bar.textContent).toContain('외부 연결 · 시크릿')

    fireEvent.change(compact, { target: { value: 'workspace' } })
    expect(select).toHaveBeenCalledWith('work-sandbox')

    view.rerender(html`<${KeeperDetailTabs} activeTab="work-sandbox" onSelectTab=${select} panelId="detail" />`)
    expect(view.getByTestId('keeper-l2-work-sandbox').getAttribute('aria-checked')).toBe('true')
    expect(view.getByTestId('keeper-l2-files').getAttribute('aria-checked')).toBe('false')
  })

  it('updates labels reactively when switching UI language to English', () => {
    setUiLang('en')
    document.documentElement.dataset.lang = 'en'
    const view = render(html`<${KeeperDetailTabs} activeTab="prompt" onSelectTab=${vi.fn()} panelId="detail" />`)
    expect(view.getByRole('tab', { name: 'Settings' }).getAttribute('aria-selected')).toBe('true')
    expect(view.getByRole('tab', { name: 'Workspace' })).toBeTruthy()
    expect(view.getByTestId('keeper-l2-connections').textContent).toContain('Connections & Secrets')
  })

  it('tracks route query.section reactively when navigating between config and connections', async () => {
    const view = render(html`<${KeeperDetailTabs} activeTab="config" onSelectTab=${vi.fn()} panelId="detail" />`)
    expect(view.getByTestId('keeper-l2-config').getAttribute('aria-checked')).toBe('true')
    expect(view.getByTestId('keeper-l2-connections').getAttribute('aria-checked')).toBe('false')

    await act(async () => {
      navigate('/keepers/alpha/config?section=connections')
    })
    expect(view.getByTestId('keeper-l2-config').getAttribute('aria-checked')).toBe('false')
    expect(view.getByTestId('keeper-l2-connections').getAttribute('aria-checked')).toBe('true')

    await act(async () => {
      navigate('/keepers/alpha/config')
    })
    expect(view.getByTestId('keeper-l2-config').getAttribute('aria-checked')).toBe('true')
    expect(view.getByTestId('keeper-l2-connections').getAttribute('aria-checked')).toBe('false')
  })

  it('opens the prompt and the connections page from the switch in the header', async () => {
    const view = render(html`<${KeeperDetailTabs} activeTab="config" onSelectTab=${vi.fn()} panelId="detail" />`)
    await act(async () => { fireEvent.click(view.getByTestId('keeper-l2-connections')) })
    expect(currentRoute.value.path).toBe('/keepers/alpha/config')
    expect(currentRoute.value.query.section).toBe('connections')

    await act(async () => { fireEvent.click(view.getByTestId('keeper-l2-prompt')) })
    expect(currentRoute.value.path).toBe('/keepers/alpha/prompt')
    expect(currentRoute.value.query.section).toBeUndefined()
  })
})
