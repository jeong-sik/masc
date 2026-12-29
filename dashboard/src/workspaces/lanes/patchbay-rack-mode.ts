/** 보기 or 편집 for the patch on the rack. */

import { useState } from 'react'
import { defaultRackMode, type RackMode } from './patchbay-rack-scope'

/** A patch opened for reading keeps its wired ends in sight on the first edit.
 *  A restored draft can have unfinished modules, so it resumes on the full shelves. */
export function useRackMode(input: {
  /** No document is on the rack until its contents arrive, even for a deep link. */
  readonly shownKey: string | null
  readonly patch: Parameters<typeof defaultRackMode>[0]
  /** A worked example or a stored patch the server does not let this reader edit. */
  readonly viewOnly: boolean
}) {
  const { shownKey } = input
  const ownDefault = defaultRackMode(input.patch)
  const initial = {
    key: shownKey, mode: ownDefault,
    connected: { view: false, edit: ownDefault === 'view' },
  }
  const [chosen, setChosen] = useState(initial)
  const current = chosen.key === shownKey ? chosen : initial
  if (chosen.key !== shownKey) setChosen(initial)
  else if (input.patch.cableCount === 0 && (current.connected.edit || current.connected.view)) {
    // Removing the last cable opens the shelves. Stay there when the next cable is plugged in.
    setChosen({ ...current, connected: { view: false, edit: false } })
  }
  const mode = input.viewOnly ? 'view' : current.mode
  const canFocus = !input.patch.sandbox && input.patch.cableCount > 0
  return {
    mode,
    choose: (next: RackMode) => setChosen(prev => ({ ...prev, mode: next })),
    canFocus,
    connected: canFocus && current.connected[mode],
    showConnected: (connected: boolean, forMode: RackMode = mode) =>
      setChosen(prev => ({ ...prev, connected: { ...prev.connected, [forMode]: connected } })),
  }
}
