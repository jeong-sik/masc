/** The sixteen plastics of the cables: print on a plate, jacket, light inside, and the top of a meter. */

import { FLOW_TINTS } from '../scene'

export interface Hue {
  /** Print and tags. White words on it and it on cream can both be read. */
  readonly deep: string
  /** The jacket of the cable. */
  readonly main: string
  readonly light: string
  /** The highest dots of the meter. */
  readonly top: string
}

const hue = (deep: string, main: string, light: string, top: string): Hue => ({ deep, main, light, top })

/** Neighbours in this list are far apart in colour: flows made one after another get neighbouring numbers. */
const HUES: readonly Hue[] = [
  hue('#AE0D5F', '#DF1C7C', '#FFB4D7', '#FFB35C'),
  hue('#5D27C4', '#7F47F0', '#CDB5FF', '#FF9BF5'),
  hue('#22639F', '#68B4FF', '#D6ECFF', '#B8F1FF'),
  hue('#1838C4', '#2450F2', '#9DB8FF', '#4FD0FF'),
  hue('#5F640F', '#858B14', '#E0E584', '#E9F06A'),
  hue('#8A5A00', '#EDA900', '#FFE49A', '#FFF07A'),
  hue('#7D4715', '#B56C28', '#F2C08A', '#FFD36B'),
  hue('#08705F', '#2FD0B4', '#C2FFF2', '#CFF8A0'),
  hue('#A03A2C', '#FF948C', '#FFDAD4', '#FFD9A0'),
  hue('#2E2822', '#4A4239', '#C9BFB1', '#A79E92'),
  hue('#00734C', '#08A066', '#93F0C4', '#C6F24B'),
  hue('#C43A00', '#FF5B0A', '#FFC27A', '#FFD23F'),
  hue('#00687F', '#0698B6', '#A0ECFA', '#9BF7D0'),
  hue('#6C4FB4', '#A78BEA', '#E2D6FF', '#FFC2F0'),
  hue('#437000', '#85CC1E', '#D8F5A0', '#F4F56A'),
  hue('#650D33', '#92194A', '#F0A0C0', '#FF8A7A'),
]

/** A cable whose flow is off carries no colour. */
export const UNLIT: Hue = hue('#6D6455', '#9A907F', '#CFC6B5', '#CFC6B5')

export function hueOf(tint: number): Hue {
  const found = HUES[tint]
  if (found === undefined) throw new RangeError(`tint ${tint} of ${FLOW_TINTS}`)
  return found
}
