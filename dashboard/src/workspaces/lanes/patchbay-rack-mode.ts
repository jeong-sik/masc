/** 보기 or 편집 for the patch on the rack. */

import { useState } from 'react'
import { defaultRackMode, type RackMode } from './patchbay-rack-scope'

/** A saved patch opens for reading. Its first edit keeps only wired modules in sight.
 *  Empty patches and practice racks need the full shelves to find their first jack. */
export function useRackMode(input: {
  /** Names what is on the rack: the patch, and the preset or walkthrough it is seen in. */
  readonly shownKey: string
  readonly patch: Parameters<typeof defaultRackMode>[0]
  /** A worked example or a stored patch the server does not let this reader edit. */
  readonly viewOnly: boolean
}) {
  const { shownKey } = input
  const ownDefault = defaultRackMode(input.patch)
  const initial = {
    key: shownKey, mode: ownDefault,
    connected: { view: false, edit: !input.patch.isNew && input.patch.cableCount > 0 },
  }
  const [chosen, setChosen] = useState(initial)
  const current = chosen.key === shownKey ? chosen : initial
  if (chosen.key !== shownKey) setChosen(initial)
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
