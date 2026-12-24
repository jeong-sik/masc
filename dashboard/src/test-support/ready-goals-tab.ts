import { workTabs } from '../workspaces/work/subroutes'

// The evidence, verification and keyboard fixtures exercise an open tab.
// Load its code during module setup. The real tab still starts the reads.
await workTabs.goals.preload()

export { GoalsTab } from '../workspaces/work'
