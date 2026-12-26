/**
 * The looks a person can choose, each with its name, its three colours and its code.
 *
 * The colours are here and not in the look's own folder, because the screen wears them before that folder has
 * arrived: on the empty stage, on the cards and in the picker. Each `load` is an `import()` with a literal path,
 * which makes the look a file of its own.
 */

import { THEMES } from '../../../lib/appearance-names'
import type { LanesLookPref } from '../../../lib/user-prefs'
import btop from './btop/small.webp'
import cult from './cult/small.webp'
import glass from './glass/small.webp'
import ink from './ink/small.webp'
import type { LookModule } from './look'
import machine from './machine/small.webp'

export type LookId = Exclude<LanesLookPref, 'list'>

export interface LookEntry {
  readonly name: string
  readonly ground: string
  /** Readable on `ground`, also at 70% of its strength. */
  readonly ink: string
  /** For what a hand can press and for the number that counts. `ground` is readable on it. */
  readonly accent: string
  /** A small picture of it with made-up names, 16:9 and about 400 px wide. */
  readonly small: string
  readonly load: () => Promise<LookModule>
}

export const LOOKS: Readonly<Record<LookId, LookEntry>> = {
  glass: {
    name: THEMES.glass.name.ko,
    ground: 'oklch(0.17 0.032 325)',
    ink: 'oklch(0.92 0.03 82)',
    accent: 'oklch(0.83 0.14 78)',
    small: glass,
    load: () => import('./glass/index'),
  },
  cult: {
    name: THEMES.cult.name.ko,
    ground: 'oklch(0.202 0.063 325)',
    ink: 'oklch(0.937 0.046 82)',
    accent: 'oklch(0.717 0.181 13)',
    small: cult,
    load: () => import('./cult/index'),
  },
  btop: {
    name: THEMES.btop.name.ko,
    ground: 'oklch(0.141 0.002 17)',
    ink: 'oklch(0.907 0.021 79)',
    accent: 'oklch(0.894 0.072 85)',
    small: btop,
    load: () => import('./btop/index'),
  },
  machine: {
    name: THEMES.machine.name.ko,
    ground: 'oklch(0.977 0.013 87)',
    ink: 'oklch(0.323 0.018 67)',
    accent: 'oklch(0.513 0.197 30)',
    small: machine,
    load: () => import('./machine/index'),
  },
  ink: {
    name: THEMES.ink.name.ko,
    ground: 'oklch(0.926 0.017 88)',
    ink: 'oklch(0.235 0.011 61)',
    accent: 'oklch(0.476 0.164 30)',
    small: ink,
    load: () => import('./ink/index'),
  },
}
