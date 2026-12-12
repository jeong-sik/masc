import { act, cleanup, fireEvent, render } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { KeeperDetailTabs } from './keeper-detail-tabs'

describe('Keeper detail navigation', () => {
  afterEach(cleanup)

  it('moves a single tab stop without navigating until activation and returns to the selected tab on reentry', () => {
    const select = vi.fn()
    const view = render(html`
      <${KeeperDetailTabs} activeTab="config" onSelectTab=${select} panelId="detail" />
      <div id="detail"><button>Apply</button></div>
    `)
    const config = view.getByRole('tab', { name: 'Config' })
    const chat = view.getByRole('tab', { name: 'Chat' })
    const last = view.getByRole('tab', { name: 'Prompt' })
    act(() => { config.focus() })
    expect(fireEvent.keyDown(config, { key: 'ArrowLeft', altKey: true })).toBe(true)
    expect(fireEvent.keyDown(config, { key: 'Home', keyCode: 229 })).toBe(true)
    expect(document.activeElement).toBe(config)
    fireEvent.keyDown(config, { key: 'Home' })
    expect(document.activeElement).toBe(chat)
    fireEvent.keyDown(chat, { key: 'ArrowLeft' })
    expect(document.activeElement).toBe(last)
    expect(config.getAttribute('aria-selected')).toBe('true')
    expect(view.getAllByRole('tab').filter(tab => tab.tabIndex === 0)).toEqual([last])
    expect(select).not.toHaveBeenCalled()
    act(() => { view.getByText('Apply').focus() })
    expect(view.getAllByRole('tab').filter(tab => tab.tabIndex === 0)).toEqual([config])
    fireEvent.click(chat)
    expect(select).toHaveBeenCalledWith('chat')
  })

  it('uses the same destination and selected value in the compact selector', () => {
    const select = vi.fn()
    const view = render(html`<${KeeperDetailTabs} activeTab="config" onSelectTab=${select} panelId="detail" />`)
    const compact = view.getByRole('combobox') as HTMLSelectElement
    expect(compact.value).toBe('config')
    expect(compact.getAttribute('aria-controls')).toBe(view.getByRole('tab', { selected: true }).getAttribute('aria-controls'))
    fireEvent.change(compact, { target: { value: 'work-sandbox' } })
    expect(select).toHaveBeenCalledWith('work-sandbox')
  })
})
