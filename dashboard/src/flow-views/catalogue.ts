/**
 * The looks a person can choose, each with its name, its three colours and its code.
 *
 * The colours are here and not in the look's own folder, because the screen wears them before that folder has
 * arrived: on the empty stage, on the cards and in the picker. Each `load` is an `import()` with a literal path,
 * which makes the look a file of its own.
 */

import { lineOrders, type LineOrder } from './line-order'
import { PICTURE_NAMES } from '../lib/picture-names'
import type { LookId } from '../lib/flow-view-ids'
import btop from './btop/small.webp'
import cult from './cult/small.webp'
import glass from './glass/small.webp'
import ink from './ink/small.webp'
import type { LookModule } from './look'
import machine from './machine/small.webp'
import news from './news/small.webp'
import metro from './metro/small.webp'
import stitch from './stitch/small.webp'
import najeon from './najeon/small.webp'
import city from './city/small.webp'
import samguk from './samguk/small.webp'
import { evening, paper, pine } from './kit/ambient-colours'
import lodge from './lodge/small.webp'
import quiet from './quiet/small.webp'
import dusk from './dusk/small.webp'
import cloud from './cloud/small.webp'
import carbon from './carbon/small.webp'

export type { LookId }

export interface LookEntry {
  readonly order: LineOrder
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
    name: PICTURE_NAMES.glass.ko,
    order: lineOrders.volume,
    ground: 'oklch(0.17 0.032 325)',
    ink: 'oklch(0.92 0.03 82)',
    accent: 'oklch(0.83 0.14 78)',
    small: glass,
    load: () => import('./glass/index'),
  },
  cult: {
    name: PICTURE_NAMES.cult.ko,
    order: lineOrders.unattended,
    ground: 'oklch(0.202 0.063 325)',
    ink: 'oklch(0.937 0.046 82)',
    accent: 'oklch(0.717 0.181 13)',
    small: cult,
    load: () => import('./cult/index'),
  },
  btop: {
    name: PICTURE_NAMES.btop.ko,
    order: lineOrders.oldest,
    ground: 'oklch(0.141 0.002 17)',
    ink: 'oklch(0.907 0.021 79)',
    accent: 'oklch(0.894 0.072 85)',
    small: btop,
    load: () => import('./btop/index'),
  },
  machine: {
    name: PICTURE_NAMES.machine.ko,
    order: lineOrders.silent,
    ground: 'oklch(0.977 0.013 87)',
    ink: 'oklch(0.323 0.018 67)',
    accent: 'oklch(0.513 0.197 30)',
    small: machine,
    load: () => import('./machine/index'),
  },
  ink: {
    name: PICTURE_NAMES.ink.ko,
    order: lineOrders.lowVolume,
    ground: 'oklch(0.926 0.017 88)',
    ink: 'oklch(0.235 0.011 61)',
    accent: 'oklch(0.476 0.164 30)',
    small: ink,
    load: () => import('./ink/index'),
  },
  news: {
    name: PICTURE_NAMES.news.ko,
    order: lineOrders.recent,
    ground: 'oklch(0.933 0.037 46)',
    ink: 'oklch(0.22 0.027 320)',
    accent: 'oklch(0.475 0.17 21)',
    small: news,
    load: () => import('./news/index'),
  },
  metro: {
    name: PICTURE_NAMES.metro.ko,
    order: lineOrders.missing,
    ground: 'oklch(0.968 0.016 112)',
    ink: 'oklch(0.216 0.014 214)',
    accent: 'oklch(0.51 0.195 24)',
    small: metro,
    load: () => import('./metro/index'),
  },
  stitch: {
    name: PICTURE_NAMES.stitch.ko,
    order: lineOrders.events,
    ground: 'oklch(0.24 0.034 300)',
    ink: 'oklch(0.966 0.06 82)',
    accent: 'oklch(0.82 0.15 68)',
    small: stitch,
    load: () => import('./stitch/index'),
  },
  najeon: {
    name: PICTURE_NAMES.najeon.ko,
    order: lineOrders.direct,
    ground: 'oklch(0.185 0.021 321)',
    ink: 'oklch(0.966 0.053 78)',
    accent: 'oklch(0.82 0.103 78)',
    small: najeon,
    load: () => import('./najeon/index'),
  },
  city: {
    name: PICTURE_NAMES.city.ko,
    order: lineOrders.waiting,
    ground: 'oklch(0.228 0.052 303)',
    ink: 'oklch(0.97 0.032 82)',
    accent: 'oklch(0.84 0.118 78)',
    small: city,
    load: () => import('./city/index'),
  },
  samguk: {
    name: PICTURE_NAMES.samguk.ko,
    order: lineOrders.groups,
    ground: 'oklch(0.225 0.06 282)',
    ink: 'oklch(0.959 0.05 83)',
    accent: 'oklch(0.864 0.135 78)',
    small: samguk,
    load: () => import('./samguk/index'),
  },
  lodge: {
    name: PICTURE_NAMES.lodge.ko,
    order: lineOrders.loss,
    ...pine,
    small: lodge,
    load: () => import('./lodge/index'),
  },
  quiet: {
    name: PICTURE_NAMES.quiet.ko,
    order: lineOrders.configured,
    ...paper,
    small: quiet,
    load: () => import('./quiet/index'),
  },
  dusk: {
    name: PICTURE_NAMES.dusk.ko,
    order: lineOrders.taken,
    ...evening,
    small: dusk,
    load: () => import('./dusk/index'),
  },
  cloud: {
    name: PICTURE_NAMES.cloud.ko,
    order: lineOrders.volume,
    ground: '#f8faff',
    ink: '#1f2a3d',
    accent: '#1a56c4',
    small: cloud,
    load: () => import('./cloud/index'),
  },
  carbon: {
    name: PICTURE_NAMES.carbon.ko,
    order: lineOrders.waiting,
    ground: '#171a21',
    ink: '#e8ecf4',
    accent: '#a9c8ff',
    small: carbon,
    load: () => import('./carbon/index'),
  },
}
