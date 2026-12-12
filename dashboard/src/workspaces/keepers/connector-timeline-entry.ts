import { createPreloadableLazy } from '../../lib/lazy-component'
import type { KeeperConnectorTimelineProps } from './keeper-connector-timeline'

// The shell and the Keeper list share one lazy request. Reading history starts on mount.
export const connectorTimeline = createPreloadableLazy<KeeperConnectorTimelineProps>(
  async () => (await import('./keeper-connector-timeline')).KeeperConnectorTimeline,
)
