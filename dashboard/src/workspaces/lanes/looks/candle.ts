/**
 * What a Keeper's candle looks like, for a look that draws the Keepers itself.
 *
 * The body comes from the Keeper's name (`lib/keeper_portrait/keeper_portrait_look.mli`), and what it wears from what
 * it owns, so the candle in a look is the one in its portrait. Lengths are in the portrait's own units: it spans -1 to 1.
 */

import type { KeeperEquipment, KeeperPortraitStyle } from '../../../lib/keeper-portrait'

export type Wax = 'ivory' | 'peach' | 'mint' | 'lavender' | 'sky' | 'butter' | 'rose' | 'charcoal'
export type Flame = 'ember' | 'azure' | 'jade' | 'violet' | 'pink' | 'gold'
/** Two short knobs, two tall horns, one on the left corner, or two hooks that curl outward and back down. */
export type Horns = 'nub' | 'long' | 'one' | 'ram'
export type HornColour = 'crimson' | 'soot' | 'brass' | 'bone' | 'blossom'
/** Tall ovals, small dots, closed in an arc, half-lidded, bigger ovals with two sparkles, or the right one closed. */
export type Eyes = 'bean' | 'dot' | 'happy' | 'sleepy' | 'sparkle' | 'wink'
export type Mouth = 'w' | 'smile' | 'o' | 'flat' | 'fang'

/** Wax that ran down the front. */
export interface Drip {
  /** From the middle. */
  readonly x: number
  /** Down from the top edge. */
  readonly length: number
  /** Its radius where it leaves the edge. */
  readonly width: number
}

export interface Candle {
  /** How its portrait is painted: plain, solemn, or bloody. */
  readonly style: KeeperPortraitStyle
  readonly wax: Wax
  /** 0.25 to 0.34. */
  readonly halfWidth: number
  /** 0.33 to 0.46. */
  readonly halfHeight: number
  /** Rounding of the wax block's corners, 0.05 to 0.13. */
  readonly corner: number
  /** None to three. */
  readonly drips: readonly Drip[]
  readonly flame: Flame
  /** 0.85 to 1.25. */
  readonly flameSize: number
  /** How far the tip stands to the side, -0.07 to 0.07. */
  readonly flameLean: number
  readonly twinFlame: boolean
  readonly horns: Horns
  readonly hornColour: HornColour
  /** 0.8 to 1.2. */
  readonly hornLength: number
  readonly eyes: Eyes
  readonly mouth: Mouth
  readonly blush: boolean
  /** Null when it could not be read. */
  readonly wears: KeeperEquipment | null
}
