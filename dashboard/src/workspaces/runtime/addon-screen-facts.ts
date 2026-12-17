// What a Lane Add-on that has a screen publishes, and how it is read.
//
// A package's `interface.presentation.screen` names one of its lanes. Each row
// of that lane is a line of the screen: `fields.line` is its place from 1,
// `fields.text` the line, and `fields.ink` one of the colour names below or
// null for the default. The package owns the lines and their layout. The
// Dashboard is the console: it reads the rows in their order and draws them.

import { isJsonRecord } from '../../lib/wire-decode'
import type { LaneAddonInstanceRow } from './types'

/** The screen is as wide as a text mode of 80 columns, and no shorter than 25 lines. */
export const SCREEN_COLUMNS = 80
export const SCREEN_ROWS = 25
export const CELL_WIDTH = 10
export const CELL_HEIGHT = 20
export const SCREEN_FONT = '16px "DungGeunMo", "Galmuri11", "Apple SD Gothic Neo", "Noto Sans KR", ui-monospace, monospace'
export const PAPER = '#000000'
/** The eight bright inks of a sixteen-colour text mode. */
export const INKS = {
  white: '#aaaaaa',
  grey: '#555555',
  cyan: '#55ffff',
  yellow: '#ffff55',
  green: '#55ff55',
  red: '#ff5555',
  magenta: '#ff55ff',
  blue: '#5555ff',
} as const
export type Ink = keyof typeof INKS
export const DEFAULT_INK: Ink = 'white'
/** The rows change with what the package observes, so the screen is read again this often. */
export const SCREEN_POLL_MS = 2000
/** A screen holds at most this many lines. */
export const SCREEN_MAX_LINES = 400

export interface ScreenLine {
  readonly line: number
  readonly text: string
  readonly ink: Ink | null
}

/** The lane a package declares as its screen, or null when it declares none. */
export function screenLane(row: Pick<LaneAddonInstanceRow, 'package'>): string | null {
  const lane = row.package?.presentation?.screen?.lane
  return typeof lane === 'string' && lane.trim() !== '' ? lane : null
}

/** The request that reads a screen. The host records a lane under its
 * instance, so the lane is the instance's and the run's. */
export function screenSlicePath(instanceId: string, runId: string, lane: string): string {
  const query = new URLSearchParams({ run_id: runId, lane_id: `${instanceId}/${lane}` })
  return `/api/v1/lane-addons/slice?${query.toString()}`
}

function observationSequence(id: unknown, instanceId: string): number | null {
  if (typeof id !== 'string') return null
  const prefix = `${instanceId}/`
  if (!id.startsWith(prefix)) return null
  const rest = id.slice(prefix.length)
  const ending = rest.indexOf('/')
  if (ending <= 0 || ending === rest.length - 1) return null
  const digits = rest.slice(0, ending)
  const sequence = Number(digits)
  return Number.isSafeInteger(sequence) && sequence > 0 && String(sequence) === digits ? sequence : null
}

function retainedObservationSequence(coverage: readonly unknown[], instanceId: string): number | null {
  let retained: number | null = null
  for (const entry of coverage) {
    if (!isJsonRecord(entry) || entry.source_id !== `retained:${instanceId}` || entry.incarnation !== instanceId) continue
    if (retained !== null || typeof entry.cursor !== 'string') throw new Error('화면 행을 읽을 수 없습니다.')
    const match = /^scanned:([0-9]+)\/of:([0-9]+)$/.exec(entry.cursor)
    if (match === null) throw new Error('화면 행을 읽을 수 없습니다.')
    const scanned = Number(match[1])
    const maximum = Number(match[2])
    if (!Number.isSafeInteger(scanned) || !Number.isSafeInteger(maximum) || scanned < 0 || maximum < 0
      || scanned !== maximum || String(scanned) !== match[1] || String(maximum) !== match[2]) {
      throw new Error('화면 행을 읽을 수 없습니다.')
    }
    retained = scanned
  }
  return retained
}

/** The lines of the newest complete observation, top first. The retained query
 * cursor names that observation even when it has no screen rows; without one,
 * the newest row generation is used. */
export function decodeScreenLines(value: unknown, instanceId: string): ScreenLine[] {
  if (!isJsonRecord(value) || value.complete !== true || !Array.isArray(value.rows)
    || !Array.isArray(value.coverage)
    || value.coverage.some((entry) => !isJsonRecord(entry) || entry.complete !== true)) {
    throw new Error('화면 행을 읽을 수 없습니다.')
  }
  const committed = retainedObservationSequence(value.coverage, instanceId)
  let newest = committed ?? 0
  const lines = new Map<number, ScreenLine>()
  const seen = new Map<number, number>()
  for (const row of value.rows) {
    if (!isJsonRecord(row) || !isJsonRecord(row.fields)) continue
    const { line, text, ink } = row.fields
    const at = row.observed_at
    const generation = observationSequence(row.id, instanceId)
    if (generation === null || (committed === null ? generation < newest : generation !== committed)) continue
    if (typeof line !== 'number' || !Number.isSafeInteger(line) || line < 1 || line > SCREEN_MAX_LINES) continue
    if (typeof text !== 'string' || typeof at !== 'number' || !Number.isFinite(at)) continue
    if (ink !== undefined && ink !== null && typeof ink !== 'string') continue
    if (committed === null && generation > newest) {
      newest = generation
      lines.clear()
      seen.clear()
    }
    if ((seen.get(line) ?? Number.NEGATIVE_INFINITY) > at) continue
    seen.set(line, at)
    lines.set(line, { line, text, ink: typeof ink === 'string' && ink in INKS ? (ink as Ink) : null })
  }
  return [...lines.values()].sort((left, right) => left.line - right.line)
}

/** The canvas a screen is drawn on, in its own pixels. */
export function screenSize(lines: readonly ScreenLine[]): { readonly width: number; readonly height: number } {
  const last = lines.length === 0 ? 0 : lines[lines.length - 1]!.line
  return { width: SCREEN_COLUMNS * CELL_WIDTH, height: Math.max(SCREEN_ROWS, last) * CELL_HEIGHT }
}
