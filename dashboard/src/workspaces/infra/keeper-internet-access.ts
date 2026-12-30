/**
 * A Keeper's internet access, changed where it is read: on the list of sandboxes and on the Keeper's own page. The
 * choice is written to the Keeper's file, as its settings do, and holds from the Keeper's next turn.
 */

import { signal } from '@preact/signals-react'
import { useEffect, useMemo } from 'react'
import {
  KEEPER_NETWORK_FIELD, fetchConfigSchemaApi, patchOpForField, postConfigPatchApi,
} from '../../api/config-schema'
import { apiMutateV2, currentSessionEpoch, isEpochCurrent, sessionEpoch } from '../../core'
import { configChoiceWord } from '../../lib/config-choice-words'
import { err, ok, type Result } from '../../lib/result'
import { isRecord } from '../../lib/type-guards'
import { dismissShellToast, pushShellToast } from '../../shell/shell-state'
import { NETWORK_MODES, type NetworkMode } from './sandboxes-model'

/** What the file says by now. A screen shows it until it has a measurement that began after the save: one that was
 *  already running may still have read the file from before it. */
type Choice =
  | { readonly to: NetworkMode; readonly stage: 'saving' | 'saved' }
  /** `after` is the newest measurement that a screen had when a later one began. */
  | { readonly to: NetworkMode; readonly stage: 'measuring'; readonly after: number }

type Choices = ReadonlyMap<string, Choice>

const NO_CHOICES: Choices = new Map()

/** Longer than a plain notice: this one can be answered. */
const UNDO_MS = 10_000

/** A failure stays until it is closed: it may be answered from another screen, where nothing shows the old value. */
const UNTIL_CLOSED = 0

/** One memory for every screen: a choice made on one holds on the next, whose measurement may be an older one. */
const held = signal(NO_CHOICES)
/** The notice of how each Keeper's last choice went. The next one takes its place, and its way back with it. */
const notices = new Map<string, number>()
/** Unix seconds of the newest measurement that a screen had. */
let newest = 0

sessionEpoch.subscribe(() => {
  held.value = NO_CHOICES
  notices.clear()
  newest = 0
})

export interface InternetAccess {
  /** What the measurement of this screen does not have yet, by Keeper. */
  readonly choices: Choices
  readonly choose: (keeper: string, from: NetworkMode, to: NetworkMode) => void
}

interface NotWritten {
  readonly why: string
  /** What the file says instead of what was read here, where that is why. */
  readonly found?: NetworkMode
}

/** Reads the file as the server does, which takes a "None" written by hand for `none`. */
function modeIn(written: unknown): NetworkMode | undefined {
  const word = typeof written === 'string' ? written.trim().toLowerCase() : null
  return NETWORK_MODES.find((mode) => mode === word)
}

/** Writes only over the value that was read here, so that a row from before someone else's change does not undo it. */
async function writeInternetAccess(keeper: string, from: NetworkMode, to: NetworkMode): Promise<Result<true, NotWritten>> {
  const target = `keeper:${keeper}`
  const file = await fetchConfigSchemaApi(target)
  if (!file.ok) return err({ why: file.error.message })
  const field = file.value.categories.flatMap(({ fields }) => fields)
    .find(({ full_key }) => full_key === KEEPER_NETWORK_FIELD)
  const change = field?.writable ? patchOpForField(field, to) : null
  if (!field || change === null) return err({ why: '이 Keeper의 설정 파일에서는 바꿀 수 없습니다.' })
  const now = modeIn(field.current_value)
  if (now !== from) return err({ why: '그사이 다른 값으로 바뀌었습니다.', found: now })
  const written = await postConfigPatchApi({
    target, expectedSha256: file.value.file_sha256, dryRun: false, changes: [change],
  })
  return written.ok ? ok(true) : err({ why: written.error.message })
}

function set(keeper: string, choice: Choice | undefined): void {
  const next = new Map(held.peek())
  if (choice) next.set(keeper, choice)
  else next.delete(keeper)
  held.value = next
}

/** Has the server measure what was saved so far. It starts nothing while a measurement runs. */
async function measure(): Promise<void> {
  const asked = [...held.peek()].filter(([, { stage }]) => stage === 'saved')
  if (asked.length === 0) return
  const mine = currentSessionEpoch()
  const answer = await apiMutateV2<unknown>('POST', '/api/v1/infra/sandboxes/probe', {})
  if (!isEpochCurrent(mine) || !answer.ok || !isRecord(answer.value) || answer.value.refresh_started !== true) return
  for (const [keeper, choice] of asked) {
    if (held.peek().get(keeper) === choice) set(keeper, { to: choice.to, stage: 'measuring', after: newest })
  }
}

function tell(keeper: string, ...notice: Parameters<typeof pushShellToast>): void {
  const earlier = notices.get(keeper)
  if (earlier !== undefined) dismissShellToast(earlier)
  notices.set(keeper, pushShellToast(...notice))
}

function choose(keeper: string, from: NetworkMode, to: NetworkMode): void {
  const before = held.peek().get(keeper)
  if (before?.stage === 'saving') return
  const mine = currentSessionEpoch()
  set(keeper, { to, stage: 'saving' })
  void (async () => {
    const written = await writeInternetAccess(keeper, from, to)
    if (!isEpochCurrent(mine)) return
    if (written.ok) {
      set(keeper, { to, stage: 'saved' })
      // One press is easily made by mistake.
      tell(
        keeper,
        `${keeper}의 인터넷 접근: ${configChoiceWord(KEEPER_NETWORK_FIELD, to)}. 다음 턴부터 적용됩니다.`,
        'success', UNDO_MS, { label: '되돌리기', run: () => choose(keeper, to, from) },
      )
    } else {
      const { why, found } = written.error
      set(keeper, found ? { to: found, stage: 'saved' } : before)
      tell(keeper, `${keeper}의 인터넷 접근을 바꾸지 못했습니다: ${why}`, 'error', UNTIL_CLOSED)
    }
    await measure()
  })()
}

/** `measuredAt` is when the measurement that the screen shows was done, in Unix seconds. */
export function useInternetAccess(measuredAt: number | null): InternetAccess {
  const all = held.value
  const epoch = sessionEpoch.value

  // A screen was opened or has a new measurement. What was saved while another one ran still waits for its own.
  useEffect(() => {
    if (measuredAt !== null) newest = Math.max(newest, measuredAt)
    void measure()
  }, [epoch, measuredAt])

  return useMemo(() => ({
    // A choice that is measured by now stays in the memory: the next screen may still show an older measurement.
    choices: new Map([...all].filter(([, choice]) =>
      choice.stage !== 'measuring' || measuredAt === null || measuredAt <= choice.after)),
    choose,
  }), [all, measuredAt])
}
