/** Where the design studio runs, and the way from one of its questions to the board. */

import { designAskLink } from '../../routes/paths'
import { installationAddressOf } from '../runtime/addon-address'
import {
  isServingWorker,
  type AskPlace,
  type LaneAddonAskRow,
  type LaneAddonInstanceRow,
  type LaneAddonsPayload,
} from '../runtime/types'

/** The package whose worker keeps the designs. */
const DESIGN_STUDIO = 'design-studio'

/** The running worker of this installation, when the installation is a design studio. */
export function designStudioAt(addons: LaneAddonsPayload, installationId: string): LaneAddonInstanceRow | undefined {
  return addons.instances.find(one => one.addon_id === DESIGN_STUDIO && isServingWorker(one)
    && installationAddressOf(addons, one.instance_id) === installationId)
}

/** Whether the list says that this installation is switched off, or no more. A list that could not be read whole does not
 *  say so, nor does one with a file that may be the declaration of this installation and cannot be read. */
export function isTakenAway({ configuration }: LaneAddonsPayload, installationId: string): boolean {
  return configuration?.complete === true
    && !configuration.issues.some(({ id }) => id === null || id === installationId)
    && !configuration.declarations.some(({ id, enabled }) => id === installationId && enabled)
}

/** The board opened at this question, when a running design studio asks it. */
export function boardOfAsk(addons: LaneAddonsPayload, { declaration_id, ask_id }: LaneAddonAskRow): AskPlace | undefined {
  if (designStudioAt(addons, declaration_id) === undefined) return undefined
  return { path: designAskLink(declaration_id, ask_id), label: '그림 보고 고르기' }
}
