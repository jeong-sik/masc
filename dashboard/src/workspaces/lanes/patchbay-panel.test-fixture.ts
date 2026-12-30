import { inJack, moduleAddrKey, outJack } from '../../lib/patchbay-address'
import {
  createEmptyPatch, newCable, renderPatchToml,
  type PatchbayCable, type PatchbayTemplate, type PatchbayUtility,
} from '../../patchbay/patchbay-model'

/** A control comes before the seats. Panel names can recur in a different
 * template, and the order of the seats has no bearing on which one runs. */
export function panelTemplate(templateId: string, definitions: readonly {
  readonly preset: string
  readonly connected: boolean
  readonly order?: string
}[]): PatchbayTemplate {
  const utilities: PatchbayUtility[] = [{ id: 'outside', kind: 'GATE', gate: 'approval_clear', branches: [] }]
  const cables: PatchbayCable[] = []
  const add = (from: string, to: string) => cables.push(newCable(cables, from, to))
  for (const { preset, connected, order = null } of definitions) {
    const fields = { branches: [], gate: null, panelPreset: preset }
    const modelSeat = {
      order: null, instructions: `${templateId} · ${preset}`, webTools: false, maxOutputTokens: null, timeoutS: null,
    }
    const id = (role: string) => `${preset}-${role}`
    utilities.push(
      { ...fields, kind: 'PANEL_OUTPUT', id: id('out') },
      { ...fields, kind: 'PANEL_ANSWER', id: id('left'), panelMember: 'left', modelSeat: { ...modelSeat, order } },
      { ...fields, kind: 'PANEL_FINAL', id: id('end'), modelSeat: { ...modelSeat, minAnswered: 2 } },
      { ...fields, kind: 'PANEL_ANSWER', id: id('right'), panelMember: 'right', modelSeat },
      { ...fields, kind: 'PANEL_INPUT', id: id('in') },
    )
    const wire = (from: string, to: string) => add(
      outJack(moduleAddrKey({ kind: 'utility', id: id(from) }), 'fire'),
      inJack(moduleAddrKey({ kind: 'utility', id: id(to) }), 'trigger'),
    )
    wire('in', 'left')
    wire('left', 'end')
    wire('in', 'right')
    if (connected) wire('right', 'end')
    wire('end', 'out')
    const address = moduleAddrKey({ kind: 'panel', id: preset })
    add(outJack('board:sample', 'post_published'), inJack(address, 'deliberate'))
    add(outJack(address, 'all'), inJack('keeper:sample', 'inbox'))
  }
  const patch = { ...createEmptyPatch(templateId, '교차 검토'), operatorAuthority: true, utilities, cables }
  return { templateId, patch: { ...patch, toml: renderPatchToml(patch) }, groups: [], card: null }
}
