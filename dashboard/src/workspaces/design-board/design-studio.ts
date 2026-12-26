/** Where the design studio runs. */

import { installationAddressOf } from '../runtime/addon-address'
import { isServingWorker, type LaneAddonInstanceRow, type LaneAddonsPayload } from '../runtime/types'

/** The package whose worker keeps the designs. */
const DESIGN_STUDIO = 'design-studio'

/** The running worker of this installation, when the installation is a design studio. */
export function designStudioAt(addons: LaneAddonsPayload, installationId: string): LaneAddonInstanceRow | undefined {
  return addons.instances.find(one => one.addon_id === DESIGN_STUDIO && isServingWorker(one)
    && installationAddressOf(addons, one.instance_id) === installationId)
}
