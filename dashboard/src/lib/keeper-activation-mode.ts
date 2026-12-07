export const KEEPER_ACTIVATION_MODES = ['manual', 'on_demand', 'autonomous'] as const
export type KeeperActivationMode = typeof KEEPER_ACTIVATION_MODES[number]
