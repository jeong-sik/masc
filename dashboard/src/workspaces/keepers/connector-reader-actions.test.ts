import { cleanup, fireEvent, render, within } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { ConnectorOutput } from './connector-result-cards'
import { connectorResult } from './connector-results'

function open(tool: string, data: unknown) {
  const result = connectorResult(tool, JSON.stringify(data))
  if (!result) throw new Error('missing result')
  return render(html`<${ConnectorOutput} result=${result}><pre>original</pre><//>`)
}

afterEach(() => {
  cleanup()
  vi.unstubAllGlobals()
})

describe('Local and external reading', () => {
  it('expands only the chosen record and leaves navigation to its verified link', () => {
    const fetch = vi.fn()
    vi.stubGlobal('fetch', fetch)
    const view = open('atlassian_searchConfluence', { data: {
      results: [
        { content: { id: '1', title: 'Intro' }, url: '/wiki/p/1', excerpt: 'Scene one', lastModified: '2026-06-01' },
        { content: { id: '2', title: 'End' }, excerpt: 'Scene two' },
      ], _links: { base: 'https://studio.atlassian.net/wiki' },
    } })
    const read = view.getByRole('button', { name: 'Intro 여기서 보기' })
    fireEvent.click(read)
    expect(view.getByText('날짜')).toBeTruthy()
    expect(view.getByRole('button', { name: 'End 여기서 보기' }).getAttribute('aria-expanded')).toBe('false')
    expect(view.getByRole('link', { name: 'Intro' }).getAttribute('href')).toBe('https://studio.atlassian.net/wiki/p/1')
    expect(view.queryByRole('link', { name: 'End' })).toBeNull()
    fireEvent.click(view.getByRole('button', { name: 'Intro 접기' }))
    expect(view.queryByText('날짜')).toBeNull()
    expect(fetch).not.toHaveBeenCalled()
  })

  it('preserves a chosen page through wide mode, Escape and unmount', () => {
    const view = open('hwp_read_document', { title: 'Workshop', pages: [{ text: 'Intro' }, { text: 'Notes' }] })
    fireEvent.click(view.getByRole('button', { name: '다음 페이지' }))
    const wide = view.getByRole('button', { name: /넓게 보기/ })
    fireEvent.click(wide)
    const dialog = within(view.getByRole('dialog'))
    expect(dialog.getByText('Notes')).toBeTruthy()
    fireEvent.keyDown(document, { key: 'Escape' })
    expect(view.queryByRole('dialog')).toBeNull()
    expect(view.getByText('Notes')).toBeTruthy()
    fireEvent.click(wide)
    view.unmount()
    expect(document.querySelector('[role=dialog]')).toBeNull()
  })

  it('restores focus to the opener and blocks repeated Enter from reopening the reader', () => {
    const view = open('hwp_read_document', { title: 'Handout', pages: [{ text: 'Notes' }] })
    const wide = view.getByRole('button', { name: /넓게 보기/ })
    const held = { key: 'Enter', repeat: true, cancelable: true }
    fireEvent.click(wide)
    const close = within(view.getByRole('dialog')).getByRole('button', { name: '닫기' })
    expect(document.activeElement).toBe(close)
    expect(fireEvent.keyDown(close, held)).toBe(false)
    fireEvent.click(close)
    expect(document.activeElement).toBe(wide)
    expect(fireEvent.keyDown(wide, held)).toBe(false)
    expect(fireEvent.keyDown(wide, { ...held, repeat: false })).toBe(true)
    expect(fireEvent.keyDown(wide, { ...held, isComposing: true })).toBe(true)
  })
})
