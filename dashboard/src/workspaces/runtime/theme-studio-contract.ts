import { isNonBlank, isRecord } from '../../lib/type-guards'
import { impactTarget } from './addon-impact'
import { configurationOf } from './addon-rack'
import { isServingWorker, type LaneAddonDeclaration, type LaneAddonInstanceRow } from './types'

/** Wire names shared by the installation editor and the gallery reader. */
export const THEME_STUDIO_PACKAGE = 'theme-studio'
export const THEME_STUDIO_OUTPUT = 'palette'
export const THEME_BRIEF_LIMIT = 400

export function canComposePalette(instance: LaneAddonInstanceRow): boolean {
  const outputs = instance.package?.exact_outputs
  return instance.package?.action_tool === 'lane_act' && isRecord(outputs) && isRecord(outputs[THEME_STUDIO_OUTPUT])
}

export function isPrivatePaletteSource({ binding, visibility }: Pick<LaneAddonInstanceRow, 'binding' | 'visibility'>): boolean {
  return isRecord(visibility) && visibility.kind === 'operator' && isRecord(binding)
    && Array.isArray(binding.sources) && binding.sources.length === 0
    && Array.isArray(binding.records) && binding.records.length === 0
}

/** The same installation may have an old worker while a new declaration is being applied. */
export function isLivePaletteStudio(declaration: LaneAddonDeclaration, instance: LaneAddonInstanceRow): boolean {
  if (declaration.package?.id !== THEME_STUDIO_PACKAGE || instance.addon_id !== THEME_STUDIO_PACKAGE
    || instance.package?.id !== THEME_STUDIO_PACKAGE || !isRecord(instance.phase)
    || !isNonBlank(instance.instance_id) || !isNonBlank(instance.incarnation) || !isServingWorker(instance)
    || !isPrivatePaletteSource(declaration) || !isPrivatePaletteSource(instance)) return false
  const target = impactTarget(declaration)
  const owner = configurationOf(instance)
  return target !== null && declaration.enabled && declaration.application.kind === 'applied'
    && declaration.application.instance_id === instance.instance_id && declaration.instance_id === instance.instance_id
    && declaration.applied_revision === target.desired_revision && owner?.id === target.installation_id
    && owner.revision === target.desired_revision
}
