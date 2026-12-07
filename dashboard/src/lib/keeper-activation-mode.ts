export const KEEPER_ACTIVATION_MODES = ['manual', 'on_demand', 'autonomous'] as const
export type KeeperActivationMode = typeof KEEPER_ACTIVATION_MODES[number]

export function parseKeeperActivationMode(value: unknown): KeeperActivationMode | null {
  switch (value) {
    case 'manual': case 'on_demand': case 'autonomous': return value
    default: return null
  }
}
