/** Plugs and tags on the keys: what a hand can take hold of at the end of a cable. */

import { branchKey } from '../scene'
import { el, keyed, put } from '../kit/elements'
import type { Lighting } from '../kit/lighting'
import type { Lead, Trunk } from './cables'
import type { Plan } from './plan'
import { hueFor } from './wires'

interface Plug { readonly trunk: Trunk; readonly lead: Lead }

export interface Plugs {
  readonly place: (plan: Plan) => void
  /** `without` is the end in the hand, `under` the plug the hand is on. */
  readonly shine: (light: Lighting, without: { readonly flow: string; readonly end: string } | null) => void
}

export function plugsIn(layer: HTMLElement): Plugs {
  const colours = (part: HTMLElement, { trunk }: Plug) => { const hue = hueFor(trunk); for (const [name, value] of [['--main', hue.main], ['--deep', hue.deep], ['--light', hue.light]] as const) part.style.setProperty(name, value) }
  const key = ({ trunk, lead }: Plug) => JSON.stringify([branchKey(lead.flow, lead.end, lead.keeper), trunk.laying])
  const caps = keyed<Plug>(layer, key, () => el('i', 'plug'), (plug, cap) => {
    const { lead } = plug, size = `${lead.r * 2}px`
    cap.className = `plug${lead.torn ? ' torn' : lead.idle || lead.quiet ? ' faint' : ''}`
    cap.style.cssText = `left:${lead.x}px;top:${lead.y}px;width:${size};height:${size}`
    colours(cap, plug)
  })
  const tags = keyed<Plug>(layer, key, () => el('b', 'tag'), (plug, tag) => {
    const { lead } = plug
    tag.classList.toggle('torn', lead.torn)
    tag.style.cssText = `left:${lead.x + lead.r - 3}px;top:${lead.y}px`
    colours(tag, plug)
    put(tag, lead.tag)
  })
  return {
    place(plan) {
      const all = plan.cables.trunks.flatMap((trunk) => trunk.leads.map((lead) => ({ trunk, lead })))
      caps.sync(all)
      tags.sync(all.filter(({ lead }) => lead.tag !== ''))
    },
    shine(light, without) {
      const set = ({ trunk, lead }: Plug, part: HTMLElement) => {
        part.classList.toggle('dim', !light.whole && !light.line(trunk.flow, [lead.keeper]))
        part.hidden = without !== null && without.flow === lead.flow && without.end === lead.end
      }
      caps.each(set)
      tags.each(set)
    },
  }
}
