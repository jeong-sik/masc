import { useId, useState, type KeyboardEvent } from 'react'
import { focusNavigationControl } from '../../lib/keyboard'

// Direction keys only move focus. A native button click (including Enter
// and Space) commits the change, so looking around cannot discard a draft.
function useRovingButtons(selected: string) {
  const [focused, setFocused] = useState<string | null>(null)
  return (value: string) => ({
    tabIndex: (focused ?? selected) === value ? 0 : -1,
    onFocus: () => setFocused(value),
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
