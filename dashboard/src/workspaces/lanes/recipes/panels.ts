import { inJack, moduleAddrKey, outJack, panelPorts } from '../../../lib/patchbay-address'
import { collectionInputs, panelWirings, type PatchbayTemplate } from '../../../patchbay/patchbay-model'

/** Borrow one panel without copying any surrounding sources, recipients,
 * tools or controls. A draft may have unplugged seats. */
function choices({ templateId, patch }: PatchbayTemplate) {
  return panelWirings(patch.utilities, patch.cables).flatMap(graph => {
    const { preset, seats, inside, input, output, onPath } = graph
    if (!input || !output) return []
    const collections = seats.flatMap(step => {
      if (step.kind !== 'COLLECT') return []
      const { answers, original } = collectionInputs(step, seats, inside)
      return [{ id: step.id, minimum: step.minAnswered, answers, original }]
    })
    const address = moduleAddrKey({ kind: 'panel', id: preset })
    return [{
      // Opaque select value. The same panel name can occur in several templates.
      key: JSON.stringify([templateId, preset]), templateId, preset,
      label: patch.name.trim() || templateId, address, utilities: seats, inside,
      input: inJack(address, panelPorts.input),
      settled: outJack(address, panelPorts.settled),
      degraded: outJack(address, panelPorts.degraded),
      onPath, collections, outputId: output.id,
    }]
  })
}

export function panelsOf(templates: readonly PatchbayTemplate[]) {
  const panels = templates.flatMap(choices)
  const occurrences = new Map<string, number>()
  const owners = new Map<string, string | null>()
  for (const { preset, label, templateId } of panels) {
    occurrences.set(preset, (occurrences.get(preset) ?? 0) + 1)
    if (!owners.has(label)) owners.set(label, templateId)
    else if (owners.get(label) !== templateId) owners.set(label, null)
  }
  return panels.map(panel => {
    const { preset, label, templateId } = panel
    const shared = occurrences.get(preset) !== 1
    return {
      ...panel,
      option: shared ? `${preset} · 예제 ${templateId}` : preset,
      example: owners.get(label) === null && label !== templateId ? `${label} (${templateId})` : label,
    }
  })
}

export type Panel = ReturnType<typeof panelsOf>[number]

/** Group by server identity. A display name can belong to multiple templates. */
export function panelGroups(panels: readonly Panel[]) {
  const groups = new Map<string, { templateId: string; example: string; options: Panel[] }>()
  for (const panel of panels) {
    const { templateId, example } = panel
    const group = groups.get(templateId)
    if (group) group.options.push(panel)
    else groups.set(templateId, { templateId, example, options: [panel] })
  }
  return [...groups.values()]
}

export interface PanelChoice {
  readonly key: Panel['key']
  /** Several paths can carry the request. Wait for an explicit choice. */
  readonly route: number | null
  /** Null routes failures to the same recipient as successful outputs. */
  readonly failureTarget: string | null
}

export function selectedPanel(panels: readonly Panel[], choice: PanelChoice | null) {
  return choice && panels.find(panel => panel.key === choice.key)
}
