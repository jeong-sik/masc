/**
 * Runtime → Add-ons: Layer 4 package catalog grouping and module-scoped detail card helpers.
 */

import type { RackModule } from './addon-rack'
import type { MachineStreamSource } from './machine-spectator'
import type { LaneAddonAskRow, LaneAddonInstanceRow } from './types'

export interface CatalogPackageGroup<T extends { readonly id: string }> {
  readonly id: string
  readonly primary: T
  readonly older: readonly T[]
}

/**
 * Group ready catalog packages by package `id`, preserving server order.
 * The first entry per `id` is rendered directly (`primary`); additional revisions fold into `older`.
 */
export function groupCatalogPackages<T extends { readonly id: string }>(
  entries: readonly T[],
): readonly CatalogPackageGroup<T>[] {
  const groups = new Map<string, { readonly primary: T; readonly older: T[] }>()
  for (const entry of entries) {
    const existing = groups.get(entry.id)
    if (existing === undefined) {
      groups.set(entry.id, { primary: entry, older: [] })
    } else {
      existing.older.push(entry)
    }
  }
  return Array.from(groups, ([id, group]): CatalogPackageGroup<T> => ({
    id,
    primary: group.primary,
    older: group.older,
  }))
}

/** Whether the picked module or worker record represents a Browser Lane Add-on. */
export function isBrowserAddonSelection(
  module: Pick<RackModule, 'uiCategory' | 'wiring'> | null,
  instance: Pick<LaneAddonInstanceRow, 'addon_id' | 'package'> | null,
): boolean {
  if (module?.uiCategory === 'browser') return true
  if (module?.wiring !== null && module?.wiring !== undefined && module.wiring.ok && module.wiring.value.browserService) {
    return true
  }
  if (instance?.package?.service === 'browser') return true
  const addonId = instance?.addon_id
  return addonId === 'browser-ego' || addonId === 'browser'
}

export interface ScopedAsks {
  readonly visible: readonly LaneAddonAskRow[]
  readonly otherCount: number
}

/** Filter open Lane-Addon asks to the picked declaration when `installationId` is non-null. */
export function scopeAsksForModule(
  asks: readonly LaneAddonAskRow[],
  installationId: string | null,
): ScopedAsks {
  if (installationId === null) return { visible: asks, otherCount: 0 }
  const visible = asks.filter((ask) => ask.declaration_id === installationId)
  return { visible, otherCount: asks.length - visible.length }
}

/** Machine stream buttons shown inside the `Machine 스트림` card for the current selection. */
export function visibleMachineStreamSources(
  hasSelection: boolean,
  allSources: readonly MachineStreamSource[],
  selectedSource: MachineStreamSource | undefined,
  spectator: MachineStreamSource | null,
): readonly MachineStreamSource[] {
  if (!hasSelection) return allSources
  if (selectedSource !== undefined) {
    return spectator !== null && spectator.id !== selectedSource.id
      ? [selectedSource, spectator]
      : [selectedSource]
  }
  return spectator !== null ? [spectator] : []
}
