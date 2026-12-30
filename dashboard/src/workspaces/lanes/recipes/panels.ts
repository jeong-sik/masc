import { inJack, moduleAddrKey, outJack, panelPorts } from '../../../lib/patchbay-address'
import { panelWirings, type PatchbayTemplate } from '../../../patchbay/patchbay-model'

/** Borrow one panel without copying any surrounding sources, recipients,
 * tools or controls. A draft may have unplugged seats. */
function choices({ templateId, patch }: PatchbayTemplate) {
  return panelWirings(patch.utilities, patch.cables).flatMap(graph => {
    const { preset, seats, inside, input, output, final, onPath, capacity } = graph
    if (!final || !input || !output) return []
    const address = moduleAddrKey({ kind: 'panel', id: preset })
    return [{
      // Opaque select value. The same panel name can occur in several templates.
      key: JSON.stringify([templateId, preset]), templateId, preset,
      label: patch.name || templateId, address, utilities: seats, inside,
      input: inJack(address, panelPorts.input),
      settled: outJack(address, panelPorts.settled),
      degraded: outJack(address, panelPorts.degraded),
      onPath, capacity, minimum: final.modelSeat.minAnswered,
    }]
  })
}

export function panelsOf(templates: readonly PatchbayTemplate[]) {
  const panels = templates.flatMap(choices)
  const occurrences = new Map<string, number>()
  for (const { preset } of panels) occurrences.set(preset, (occurrences.get(preset) ?? 0) + 1)
  return panels.map(panel => {
    const { preset, label, templateId } = panel
    const shared = occurrences.get(preset) !== 1
    return {
      ...panel,
      option: shared ? `${preset} · 예제 ${templateId}` : preset,
      example: shared && label !== templateId ? `${label} (${templateId})` : label,
    }
  })
}

export type Panel = ReturnType<typeof panelsOf>[number]
export interface PanelChoice {
  readonly key: Panel['key']
  /** Several paths can carry the request. Wait for an explicit choice. */
  readonly route: number | null
  /** Null sends a missing synthesis to the original recipient. */
  readonly failureTarget: string | null
}

export function selectedPanel(panels: readonly Panel[], choice: PanelChoice | null) {
  return choice && panels.find(panel => panel.key === choice.key)
}
