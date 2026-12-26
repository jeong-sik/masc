/** 보기 or 편집 for the patch on the rack. */

import { useState } from 'react'
import { defaultRackMode, type RackMode } from './patchbay-rack-scope'

/** 보기 shows what the patch does; 편집 shows every module to wire it. Each patch put on the rack
 *  opens in its own default mode, and the reader's choice holds until another one is put there. */
export function useRackMode(input: {
  /** Names what is on the rack: the patch, and the preset or walkthrough it is seen in. */
  readonly shownKey: string
  readonly patch: Parameters<typeof defaultRackMode>[0]
  /** A worked example or a stored patch the server does not let this reader edit. */
  readonly viewOnly: boolean
}): { readonly mode: RackMode; readonly choose: (mode: RackMode) => void } {
  const { shownKey } = input
  const ownDefault = defaultRackMode(input.patch)
  const [chosen, setChosen] = useState<{ readonly key: string; readonly mode: RackMode }>(
    () => ({ key: shownKey, mode: ownDefault }),
  )
  if (chosen.key !== shownKey) setChosen({ key: shownKey, mode: ownDefault })
  const mode = chosen.key === shownKey ? chosen.mode : ownDefault
  return { mode: input.viewOnly ? 'view' : mode, choose: (next) => setChosen({ key: shownKey, mode: next }) }
}
