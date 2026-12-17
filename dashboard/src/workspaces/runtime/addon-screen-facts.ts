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
  const query = new URLSearchParams({
    run_id: runId, lane_id: `${instanceId}/${lane}`, instance_id: instanceId, latest: 'true',
  })
  return `/api/v1/lane-addons/slice?${query.toString()}`
}

/** The lines of the host-selected committed observation, top first. Its
 * structured identity and completeness cover this read; row ids and diagnostic
 * cursors are not a second generation model. */
export function decodeScreenLines(value: unknown, instanceId: string): ScreenLine[] {
  if (!isJsonRecord(value)) throw new Error('화면 행을 읽을 수 없습니다.')
  const committed = value.observation_seq
  if (value.instance_id !== instanceId || value.complete !== true
    || typeof committed !== 'number' || !Number.isSafeInteger(committed) || committed < 0
    || !Array.isArray(value.rows) || !Array.isArray(value.coverage)
    || (committed === 0 && value.rows.length > 0)) {
    throw new Error('화면 행을 읽을 수 없습니다.')
  }
  const lines = new Map<number, ScreenLine>()
  const seen = new Map<number, number>()
  for (const row of value.rows) {
    if (!isJsonRecord(row) || !isJsonRecord(row.fields)) continue
    const { line, text, ink } = row.fields
    const at = row.observed_at
    if (typeof line !== 'number' || !Number.isSafeInteger(line) || line < 1 || line > SCREEN_MAX_LINES) continue
    if (typeof text !== 'string' || typeof at !== 'number' || !Number.isFinite(at)) continue
    if (ink !== undefined && ink !== null && typeof ink !== 'string') continue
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
