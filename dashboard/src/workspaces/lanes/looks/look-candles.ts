/**
 * What each Keeper's candle looks like, for the looks that draw the Keepers themselves.
 *
 * The server works the body out from the Keeper's name, so it is read once and stays here. What the candle wears is in
 * the roster and changes there. A server that does not know the field refuses the read: the look then goes on without
 * candles, as it does before they are read, and the read is tried again after a pause.
 */

import { signal, useSignal, type ReadonlySignal } from '@preact/signals-react'
import { useEffect, useLayoutEffect } from 'react'
import { graphql } from 'relay-runtime'
import type {
  KeeperPortraitEyes, KeeperPortraitFlame, KeeperPortraitHornColour, KeeperPortraitHorns, KeeperPortraitMouth,
  KeeperPortraitStyle as SentStyle, KeeperPortraitWax,
} from '../../../__generated__/LookCandles_portrait.graphql'
import type { LookCandlesQuery, LookCandlesQuery$data } from '../../../__generated__/LookCandlesQuery.graphql'
import { DEFAULT_GET_TIMEOUT_MS } from '../../../config/constants'
import { sessionEpoch } from '../../../core/auth'
import { fetchRelaySnapshot } from '../../../core/relay-environment'
import type { KeeperPortraitStyle } from '../../../lib/keeper-portrait'
import type { KeeperRosterItem } from '../../keepers/types'
import type { Candle, Eyes, Flame, HornColour, Horns, Mouth, Wax } from '../../../flow-views/candle'

const lookCandlesQuery = graphql`
  query LookCandlesQuery($offset: Int) {
    keepers(offset: $offset) {
      nextOffset
      members {
        name
        observation {
          __typename
          ... on KeeperRosterReady {
            portrait {
              ...LookCandles_portrait @relay(mask: false)
            }
          }
          ... on KeeperRosterDeclared {
            portrait {
              ...LookCandles_portrait @relay(mask: false)
            }
          }
          ... on KeeperRosterUnreadable {
            portrait {
              ...LookCandles_portrait @relay(mask: false)
            }
          }
        }
      }
    }
  }
`

void graphql`
  fragment LookCandles_portrait on KeeperPortraitReading {
    __typename
    ... on KeeperPortraitReady {
      style
      body {
        wax
        halfWidth
        halfHeight
        corner
        drips {
          x
          length
          width
        }
        flame
        flameSize
        flameLean
        twinFlame
        horns
        hornColour
        hornLength
        eyes
        mouth
        blush
      }
    }
  }
`

type Known<Sent extends string> = Exclude<Sent, '%future added value'>
type Body = Omit<Candle, 'wears'>
type Dressed = Pick<KeeperRosterItem, 'name' | 'portrait_equipment'>
type Member = LookCandlesQuery$data['keepers']['members'][number]

const STYLE: Readonly<Record<Known<SentStyle>, KeeperPortraitStyle>> = { CLASSIC: 'classic', GOTHIC: 'gothic', GORE: 'gore' }
const WAX: Readonly<Record<Known<KeeperPortraitWax>, Wax>> = {
  IVORY: 'ivory', PEACH: 'peach', MINT: 'mint', LAVENDER: 'lavender', SKY: 'sky', BUTTER: 'butter', ROSE: 'rose', CHARCOAL: 'charcoal',
}
const FLAME: Readonly<Record<Known<KeeperPortraitFlame>, Flame>> = {
  EMBER: 'ember', AZURE: 'azure', JADE: 'jade', VIOLET: 'violet', PINK: 'pink', GOLD: 'gold',
}
const HORNS: Readonly<Record<Known<KeeperPortraitHorns>, Horns>> = { NUB: 'nub', LONG: 'long', ONE: 'one', RAM: 'ram' }
const HORN_COLOUR: Readonly<Record<Known<KeeperPortraitHornColour>, HornColour>> = {
  CRIMSON: 'crimson', SOOT: 'soot', BRASS: 'brass', BONE: 'bone', BLOSSOM: 'blossom',
}
const EYES: Readonly<Record<Known<KeeperPortraitEyes>, Eyes>> = {
  BEAN: 'bean', DOT: 'dot', HAPPY: 'happy', SLEEPY: 'sleepy', SPARKLE: 'sparkle', WINK: 'wink',
}
const MOUTH: Readonly<Record<Known<KeeperPortraitMouth>, Mouth>> = { W: 'w', SMILE: 'smile', O: 'o', FLAT: 'flat', FANG: 'fang' }

/** Null for a trait a newer server added, which no look can draw. */
function named<T>(table: Readonly<Record<string, T>>, sent: string): T | null {
  return Object.hasOwn(table, sent) ? table[sent] ?? null : null
}

function bodyOf({ observation }: Member): Body | null {
  if (observation.__typename === '%other' || observation.portrait.__typename === '%other') return null
  const { style: sentStyle, body } = observation.portrait
  const style = named(STYLE, sentStyle)
  const wax = named(WAX, body.wax)
  const flame = named(FLAME, body.flame)
  const horns = named(HORNS, body.horns)
  const hornColour = named(HORN_COLOUR, body.hornColour)
  const eyes = named(EYES, body.eyes)
  const mouth = named(MOUTH, body.mouth)
  if (style === null || wax === null || flame === null || horns === null || hornColour === null || eyes === null || mouth === null) return null
  const { halfWidth, halfHeight, corner, drips, flameSize, flameLean, twinFlame, hornLength, blush } = body
  return {
    style, wax, halfWidth, halfHeight, corner, drips: drips.map(({ x, length, width }) => ({ x, length, width })),
    flame, flameSize, flameLean, twinFlame, horns, hornColour, hornLength, eyes, mouth, blush,
  }
}

/** A Keeper whose candle did not come is asked for again only after this long. */
const PAUSE_MS = 60_000

const bodies = signal<ReadonlyMap<string, Body>>(new Map())
/** When a read that did not bring this Keeper's candle ended. */
const missedAt = new Map<string, number>()

sessionEpoch.subscribe(() => {
  missedAt.clear()
  bodies.value = new Map()
})

async function readBodies(asked: readonly string[], stop: AbortSignal): Promise<void> {
  const found = new Map<string, Body>()
  const read = (offset: number) => fetchRelaySnapshot<LookCandlesQuery>(
    lookCandlesQuery, { offset }, { signal: stop, timeoutMs: DEFAULT_GET_TIMEOUT_MS },
  )
  let offset: number | null = 0
  while (offset !== null) {
    const page: Awaited<ReturnType<typeof read>> = await read(offset)
    if (stop.aborted) return
    if (!page.ok) break
    for (const member of page.value.keepers.members) {
      const body = bodyOf(member)
      if (body !== null) found.set(member.name, body)
    }
    const next: number | null = page.value.keepers.nextOffset ?? null
    offset = next !== null && next > offset ? next : null
  }
  for (const name of asked) if (!found.has(name)) missedAt.set(name, Date.now())
  // What was here stays the very same object.
  if (found.size > 0) bodies.value = new Map([...found, ...bodies.peek()])
}

/** The candles the looks see: the same map while nothing changed, and the same candle while its Keeper did not. */
function dressed(before: ReadonlyMap<string, Candle>, keepers: readonly Dressed[], known: ReadonlyMap<string, Body>): ReadonlyMap<string, Candle> {
  const next = new Map<string, Candle>()
  for (const { name, portrait_equipment: wears } of keepers) {
    const body = known.get(name)
    if (body === undefined) continue
    const candle: Candle = { ...body, wears }
    const was = before.get(name)
    next.set(name, was !== undefined && JSON.stringify(was) === JSON.stringify(candle) ? was : candle)
  }
  return next.size === before.size && [...next].every(([name, candle]) => before.get(name) === candle) ? before : next
}

/** The candles of the Keepers in the roster, read while a look is open. */
export function useCandles(keepers: readonly Dressed[]): ReadonlySignal<ReadonlyMap<string, Candle>> {
  const known = bodies.value
  const candles = useSignal<ReadonlyMap<string, Candle>>(new Map())
  useLayoutEffect(() => { candles.value = dressed(candles.peek(), keepers, known) }, [candles, keepers, known])

  const missing = keepers.flatMap(({ name }) => (known.has(name) ? [] : [name])).sort().join('\n')
  useEffect(() => {
    if (missing === '') return undefined
    const names = missing.split('\n')
    const end = new AbortController()
    let timer: ReturnType<typeof setTimeout>
    const wait = () => {
      const due = Math.min(...names.map((name) => (missedAt.get(name) ?? Number.NEGATIVE_INFINITY) + PAUSE_MS))
      timer = setTimeout(() => {
        void readBodies(names, end.signal).then(() => { if (!end.signal.aborted) wait() })
      }, Math.max(0, due - Date.now()))
    }
    wait()
    return () => { clearTimeout(timer); end.abort() }
  }, [missing])
  return candles
}
