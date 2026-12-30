import { inJack, moduleAddrKey, outJack } from '../../lib/patchbay-address'
import {
  createEmptyPatch, newCable, renderPatchToml,
  type PatchbayCable, type PatchbayTemplate, type PatchbayUtility,
} from '../../patchbay/patchbay-model'

type Flow = { readonly preset: string; readonly order?: string } & (
  | { readonly output: 'model' }
  | { readonly output: 'collect' | 'compare'; readonly connected: boolean }
)

/** A control comes before the calls. Different templates may use the same
 * preset and the order of declarations does not determine execution. */
export function panelTemplate(templateId: string, definitions: readonly Flow[]): PatchbayTemplate {
  const utilities: PatchbayUtility[] = [{ id: 'outside', kind: 'GATE', gate: 'approval_clear', branches: [] }]
  const cables: PatchbayCable[] = []
  const add = (from: string, to: string) => cables.push(newCable(cables, from, to))
  for (const flow of definitions) {
    const { preset, order = null } = flow
    const fields = { branches: [], gate: null, panelPreset: preset }
    const modelSeat = {
      order: null, instructions: `${templateId} · ${preset}`, webTools: false, maxOutputTokens: null, timeoutS: null,
    }
    const id = (role: string) => `${preset}-${role}`
    utilities.push(
      { ...fields, kind: 'PANEL_OUTPUT', id: id('out') },
      { ...fields, kind: 'MODEL', id: id('left'), modelSeat: { ...modelSeat, order } },
      { ...fields, kind: 'PANEL_INPUT', id: id('in') },
    )
    const wire = (from: string, to: string) => add(
      outJack(moduleAddrKey({ kind: 'utility', id: id(from) }), 'fire'),
      inJack(moduleAddrKey({ kind: 'utility', id: id(to) }), 'trigger'),
    )
    wire('in', 'left')
    if (flow.output === 'model') {
      wire('left', 'out')
    } else {
      utilities.push(
        { ...fields, kind: 'MODEL', id: id('right'), modelSeat },
        { ...fields, kind: 'COLLECT', id: id('answers'), minAnswered: 2 },
      )
      wire('in', 'right')
      wire('in', 'answers')
      wire('left', 'answers')
      if (flow.connected) wire('right', 'answers')
      if (flow.output === 'compare') {
        utilities.push({ ...fields, kind: 'COMPARE', id: id('end'), modelSeat })
        wire('answers', 'end')
        wire('end', 'out')
      } else {
        wire('answers', 'out')
      }
    }
    const address = moduleAddrKey({ kind: 'panel', id: preset })
    add(outJack('board:sample', 'post_published'), inJack(address, 'deliberate'))
    add(outJack(address, 'all'), inJack('keeper:sample', 'inbox'))
  }
  const patch = { ...createEmptyPatch(templateId, '교차 검토'), operatorAuthority: true, utilities, cables }
  return { templateId, patch: { ...patch, toml: renderPatchToml(patch) }, groups: [], card: null }
}
