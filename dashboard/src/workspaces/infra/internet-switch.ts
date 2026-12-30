/** A Keeper's internet access, opened or closed with one press wherever it is read. */

import type { ReactNode } from 'react'
import { KEEPER_NETWORK_FIELD } from '../../api/config-schema'
import { configChoiceWord } from '../../lib/config-choice-words'
import { html } from '../../lib/html'
import type { CodeRead } from '../../lib/wire-decode'
import type { InternetAccess } from './keeper-internet-access'
import type { MicroVmBackend, NetworkMode } from './sandboxes-model'
import { networkWord, type Word } from './sandboxes-words'

/** Whether a press can change the internet access. Of these the server tells what the Keeper's file says. Of Firecracker
 *  it tells what the running guest has, and opening that one needs a network that the operator made first.
 *  Microsandbox starts with no internet only. */
const SWITCHES: Record<MicroVmBackend, boolean> = {
  apple_container: true,
  nerdctl_kata: true,
  firecracker: false,
  microsandbox: false,
  unresolved: false,
}

export function InternetSwitch(props: {
  readonly keeper: string | null
  readonly network: CodeRead<NetworkMode>
  /** Null for Docker. */
  readonly backend: CodeRead<MicroVmBackend> | null
  /** Null where the person may only read. */
  readonly access: InternetAccess | null
  /** Draws the word where there is nothing to press. */
  readonly tell: (word: Word) => ReactNode
}) {
  const { keeper, network, backend, access, tell } = props
  const chosen = keeper === null ? undefined : access?.saving.get(keeper)
  const now: CodeRead<NetworkMode> = chosen ? { kind: 'known', code: chosen } : network
  const switches = backend === null || (backend.kind === 'known' && SWITCHES[backend.code])
  // An allowed list is neither on nor off: closed and opened again, it would be gone.
  if (keeper === null || access === null || !switches || now.kind !== 'known' || now.code === 'policy') {
    return tell(networkWord(now))
  }
  const open = now.code === 'inherit'
  const other = open ? 'none' : 'inherit'
  const saving = chosen !== undefined
  return html`
    <button
      type="button"
      role="switch"
      className="ap-switch"
      aria-checked=${open}
      aria-disabled=${saving}
      aria-busy=${saving}
      aria-label=${`${keeper} 인터넷 접근`}
      onClick=${() => { if (!saving) access.choose(keeper, now.code, other) }}
    >
      <span className="ap-switch-word" data-other=${configChoiceWord(KEEPER_NETWORK_FIELD, other)}>
        ${configChoiceWord(KEEPER_NETWORK_FIELD, now.code)}
      </span>
    </button>
  `
}
