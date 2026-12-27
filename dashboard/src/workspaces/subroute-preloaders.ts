import type { WorkspaceId } from './types'

// A workspace that has loaded can register local tabs without importing
// the entire application registry or the other workspace loaders.
const subroutePreloaders = new Map<WorkspaceId, (subroute: string) => void>()

export function registerSubroutePreloader(
  id: WorkspaceId,
  preloader: (subroute: string) => void,
): void {
  subroutePreloaders.set(id, preloader)
}

export function preloadRegisteredSubroute(id: WorkspaceId, subroute: string): void {
  subroutePreloaders.get(id)?.(subroute)
}
