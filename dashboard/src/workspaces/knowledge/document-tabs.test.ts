// @vitest-environment jsdom

import { useState } from 'react'
import { html } from '../../lib/html'
import { cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { DocumentTabs, reorderDocumentTabs, type DocumentTabItem } from './document-tabs'

afterEach(() => {
  cleanup()
})

describe('DocumentTabs (overflow-tabs)', () => {
  const sampleTabs: readonly DocumentTabItem[] = [
    { id: 'doc-1', kind: 'wiki', title: 'Architecture', dirty: false },
    { id: 'doc-2', kind: 'wiki', title: 'Roadmap', dirty: true },
    { id: 'doc-3', kind: 'wiki', title: 'Runbook', dirty: false },
  ]

  it('shows dirty dot and requires inline confirmation before closing a dirty tab', () => {
    const onSelect = vi.fn()
    const onClose = vi.fn()
    const view = render(html`
      <${DocumentTabs}
        tabs=${sampleTabs}
        activeId="doc-2"
        onSelect=${onSelect}
        onClose=${onClose}
      />
    `)

    expect(view.queryByTestId('doc-tab-dirty-doc-2')).not.toBeNull()
    expect(view.queryByTestId('doc-tab-dirty-doc-1')).toBeNull()

    // Closing clean tab closes immediately
    fireEvent.click(view.getByTestId('doc-tab-close-doc-1'))
    expect(onClose).toHaveBeenCalledWith('doc-1')
    expect(view.queryByTestId('doc-tab-close-confirm')).toBeNull()

    // Closing dirty tab opens accessible inline alertdialog instead of closing immediately
    fireEvent.click(view.getByTestId('doc-tab-close-doc-2'))
    expect(onClose).toHaveBeenCalledTimes(1)
    expect(view.queryByTestId('doc-tab-close-confirm')).not.toBeNull()

    // Confirming closes the dirty tab
    fireEvent.click(view.getByTestId('doc-tab-close-confirm-btn'))
    expect(onClose).toHaveBeenCalledWith('doc-2')
  })

  it('supports ARIA keyboard navigation, Alt+Arrow reorder, and overflow menu', () => {
    const onSelect = vi.fn()
    const onClose = vi.fn()
    const onReorder = vi.fn()
    const view = render(html`
      <${DocumentTabs}
        tabs=${sampleTabs}
        activeId="doc-1"
        maxVisible=${2}
        onSelect=${onSelect}
        onClose=${onClose}
        onReorder=${onReorder}
      />
    `)

    expect(view.queryByTestId('doc-tabs-overflow-trigger')).not.toBeNull()
    const firstTab = view.getByTestId('doc-tab-doc-1')
    fireEvent.keyDown(firstTab, { key: 'ArrowRight' })
    expect(onSelect).toHaveBeenCalledWith('doc-2')

    fireEvent.keyDown(firstTab, { key: 'ArrowRight', altKey: true })
    expect(onReorder).toHaveBeenCalledWith(0, 1)
    expect(reorderDocumentTabs(['a', 'b', 'c'], 0, 2)).toEqual(['b', 'c', 'a'])
  })

  it('restores focus to the tab close button on Escape/cancel and moves focus to a surviving tab on confirm close', async () => {
    function ControlledTabs() {
      const [tabs, setTabs] = useState<readonly DocumentTabItem[]>(sampleTabs)
      const [activeId, setActiveId] = useState<string | null>('doc-2')
      return html`
        <${DocumentTabs}
          tabs=${tabs}
          activeId=${activeId}
          onSelect=${setActiveId}
          onClose=${(id: string) => {
            setTabs((prev) => prev.filter((t) => t.id !== id))
          }}
        />
      `
    }

    const view = render(html`<${ControlledTabs} />`)

    // Open dirty-tab alertdialog and dismiss via Escape -> focus returns to that tab's close button
    fireEvent.click(view.getByTestId('doc-tab-close-doc-2'))
    const dialog = view.getByTestId('doc-tab-close-confirm')
    const cancelBtn = view.getByTestId('doc-tab-close-cancel')
    expect(document.activeElement).toBe(cancelBtn)

    fireEvent.keyDown(dialog, { key: 'Escape' })
    expect(view.queryByTestId('doc-tab-close-confirm')).toBeNull()
    await waitFor(() => {
      expect(document.activeElement).toBe(view.getByTestId('doc-tab-close-doc-2'))
    })

    // Open again and dismiss via cancel button -> focus returns to that tab's close button
    fireEvent.click(view.getByTestId('doc-tab-close-doc-2'))
    fireEvent.click(view.getByTestId('doc-tab-close-cancel'))
    expect(view.queryByTestId('doc-tab-close-confirm')).toBeNull()
    await waitFor(() => {
      expect(document.activeElement).toBe(view.getByTestId('doc-tab-close-doc-2'))
    })

    // Open again and confirm close -> focus moves to surviving neighbor tab (doc-3), not document.body
    fireEvent.click(view.getByTestId('doc-tab-close-doc-2'))
    fireEvent.click(view.getByTestId('doc-tab-close-confirm-btn'))
    expect(view.queryByTestId('doc-tab-doc-2')).toBeNull()
    await waitFor(() => {
      expect(document.activeElement).toBe(view.getByTestId('doc-tab-doc-3'))
    })
  })
})
