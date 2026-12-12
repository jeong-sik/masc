import { useId, useLayoutEffect, useState, type FocusEvent, type KeyboardEvent, type RefObject } from 'react'
import { focusNavigationControl } from '../../lib/keyboard'

// Direction keys only move focus. A native button click (including Enter
// and Space) commits the change, so looking around cannot discard a draft.
export function useRovingButtons(selected: string, fallback?: RefObject<HTMLElement | null>) {
  const [focused, setFocused] = useState<{
    button: HTMLButtonElement
    group: Element | null
    value: string
  } | null>(null)
  // Removing a tab during a refresh or replacing the roster on Back can
  // detach the focused node without dispatching blur. Restore a Tab stop.
  useLayoutEffect(() => {
    if (!focused) return
    const { button, group } = focused
    const doc = button.ownerDocument
    if (button === doc.activeElement) return
    setFocused(null)
    if (!button.isConnected && group?.isConnected && doc.activeElement === doc.body) {
      const target = fallback?.current ?? group.querySelector<HTMLButtonElement>('[aria-selected="true"], [aria-pressed="true"]')
      target?.focus()
    }
  })
  return (value: string) => ({
    tabIndex: (focused?.value ?? selected) === value ? 0 : -1,
    onFocus: (event: FocusEvent<HTMLButtonElement>) => {
      const button = event.currentTarget
      setFocused({ button, group: button.closest('[role="tablist"], [role="toolbar"]'), value })
    },
    onBlur: () => setFocused(null),
  })
}

function navigate(event: KeyboardEvent<HTMLElement>) {
  focusNavigationControl(event, 'button:not(:disabled):not([hidden]):not([aria-disabled="true"])', 'horizontal', true)
}

/** The selected tab renders into a single, stable panel. */
export function useManualTabs(selected: string, panelId?: string) {
  const id = useId()
  const panel = panelId ?? id
  const button = useRovingButtons(selected)
  return {
    list: { role: 'tablist', onKeyDown: navigate },
    tab: (value: string) => ({
      ...button(value),
      id: `${panel}-tab-${value}`,
      role: 'tab',
      'aria-selected': value === selected,
      'aria-controls': panel,
    }),
    panel: { id: panel, role: 'tabpanel', 'aria-labelledby': `${panel}-tab-${selected}` },
  }
}

/** A group of toggles affecting the same content rather than separate panels. */
export function useToggleToolbar(selected: string) {
  const button = useRovingButtons(selected)
  return {
    list: { role: 'toolbar', onKeyDown: navigate },
    toggle: (value: string) => ({ ...button(value), 'aria-pressed': value === selected }),
  }
}
