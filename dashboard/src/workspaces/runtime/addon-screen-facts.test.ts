import { describe, expect, it } from 'vitest'
import {
  CELL_HEIGHT, CELL_WIDTH, SCREEN_COLUMNS, SCREEN_MAX_LINES, SCREEN_ROWS,
  decodeScreenLines, screenLane, screenSize, screenSlicePath,
} from './addon-screen-facts'

function row(line: unknown, text: unknown, ink: unknown = null, observedAt: unknown = 1): Record<string, unknown> {
  return { id: `host-row-${String(line)}`, lane_id: 'inst-1/trpg/screen', fields: { campaign: 'c-1', line, text, ink }, observed_at: observedAt }
}

function decode(rows: unknown[], coverage: unknown[] = [], complete = true, observationSeq = 1): ReturnType<typeof decodeScreenLines> {
  return decodeScreenLines({ instance_id: 'inst-1', observation_seq: observationSeq, complete, coverage, rows }, 'inst-1')
}

function coverage(sourceId: string, incarnation: string, cursor: string): Record<string, unknown> {
  return { source_id: sourceId, incarnation, cursor, complete: true, detail: null }
}

describe('screenLane', () => {
  it('names the lane a package declares as its screen, and nothing for any other package', () => {
    type Row = Parameters<typeof screenLane>[0]
    // The wire can carry anything in the place of a screen; the reader says what it keeps.
    const presentation = (screen: unknown): Row =>
      ({ package: { presentation: { description: null, readings: [], screen } } }) as Row
    expect(screenLane(presentation({ lane: 'trpg/screen' }))).toBe('trpg/screen')
    expect(screenLane(presentation(null))).toBeNull()
    expect(screenLane(presentation({ lane: ' ' }))).toBeNull()
    expect(screenLane(presentation({ package: { presentation: { description: null, readings: [] } } }))).toBeNull()
    expect(screenLane({ package: {} })).toBeNull()
    expect(screenLane({})).toBeNull()
  })
})

describe('screenSlicePath', () => {
  it('reads only the latest committed observation under the instance that recorded it', () => {
    expect(screenSlicePath('inst-1', 'trpg-table', 'trpg/screen'))
      .toBe('/api/v1/lane-addons/slice?run_id=trpg-table&lane_id=inst-1%2Ftrpg%2Fscreen&instance_id=inst-1&latest=true')
  })
})

describe('decodeScreenLines', () => {
  it('reads the lines of a screen, top first', () => {
    expect(decode([
      row(3, 'c', 'green'), row(1, 'a', 'cyan'), row(2, '', 'grey'),
    ])).toEqual([
      { line: 1, text: 'a', ink: 'cyan' },
      { line: 2, text: '', ink: 'grey' },
      { line: 3, text: 'c', ink: 'green' },
    ])
    expect(decode([])).toEqual([])
  })

  it('uses the host committed generation instead of reconstructing one from row ids or cursors', () => {
    const current = row(1, '현재 화면', null, 20)
    current.id = 'inst-1/1/an-old-looking-row'
    expect(decode(
      [current], [coverage('retained:inst-1', 'inst-1', 'scanned:1/of:1')], true, 2,
    )).toEqual([{ line: 1, text: '현재 화면', ink: null }])
  })

  it('clears the old lines when the committed observation has no screen rows', () => {
    expect(decode([], [], true, 0)).toEqual([])
  })

  it('refuses rows when the host says no observation has committed', () => {
    expect(() => decode([row(1, '과거 화면')], [], true, 0)).toThrow('화면 행을 읽을 수 없습니다.')
  })

  it('does not let unrelated runtime or binding coverage veto a complete committed screen', () => {
    const unrelated = [
      { source_id: 'inst-1', incarnation: 'inst-1', cursor: '2', complete: false, detail: 'observing' },
      { source_id: 'unreadable-retained-bindings', incarnation: 'unreadable-retained-bindings', cursor: null, complete: false, detail: 'other binding' },
    ]
    expect(decode([row(1, '현재 화면')], unrelated, true, 2))
      .toEqual([{ line: 1, text: '현재 화면', ink: null }])
  })

  it('refuses a missing or mismatched host generation', () => {
    const answer = { instance_id: 'inst-1', observation_seq: 2, complete: true, coverage: [], rows: [] }
    for (const value of [
      { ...answer, instance_id: 'other' },
      { ...answer, observation_seq: -1 },
      { ...answer, observation_seq: 1.5 },
      { ...answer, observation_seq: '2' },
      { complete: true, coverage: [], rows: [] },
    ]) {
      expect(() => decodeScreenLines(value, 'inst-1')).toThrow('화면 행을 읽을 수 없습니다.')
    }
  })

  it('leaves out what is not a line, and keeps a line that names an ink this console does not know', () => {
    const notLines: unknown[] = [
      { fields: { line: 1, text: 'no time' } },
      row(0, 'before the top'), row(-1, 'below'), row(1.5, 'between'), row(SCREEN_MAX_LINES + 1, 'too far down'),
      row(2, 7, null), row(3, 'an ink that is not text', 4), row('4', 'a number as text'),
      { fields: 'not an object', observed_at: 1 }, 'not a row', null,
    ]
    expect(decode([...notLines, row(5, 'a line', 'purple', 1), row(6, 'another', undefined, 1)]))
      .toEqual([{ line: 5, text: 'a line', ink: null }, { line: 6, text: 'another', ink: null }])
  })

  it('refuses an answer that is not a slice', () => {
    for (const value of [null, undefined, 'rows', [], { rows: {} }, { rows: null }, {}]) {
      expect(() => decodeScreenLines(value, 'inst-1')).toThrow('화면 행을 읽을 수 없습니다.')
    }
  })
})

describe('screenSize', () => {
  it('is a text mode of 80 columns, and no shorter than 25 lines', () => {
    expect(screenSize([])).toEqual({ width: SCREEN_COLUMNS * CELL_WIDTH, height: SCREEN_ROWS * CELL_HEIGHT })
    expect(screenSize([{ line: 1, text: 'a', ink: null }])).toEqual({ width: SCREEN_COLUMNS * CELL_WIDTH, height: SCREEN_ROWS * CELL_HEIGHT })
    expect(screenSize([{ line: 1, text: 'a', ink: null }, { line: 31, text: 'b', ink: null }]))
      .toEqual({ width: SCREEN_COLUMNS * CELL_WIDTH, height: 31 * CELL_HEIGHT })
  })
})
