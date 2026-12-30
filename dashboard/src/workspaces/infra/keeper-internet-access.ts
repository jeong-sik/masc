/**
 * Infra > Sandboxes: a Keeper's internet access, changed from its row. The choice is written to the Keeper's file, as
 * its settings do, and holds from the Keeper's next turn.
 */

import { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import {
  KEEPER_NETWORK_FIELD, fetchConfigSchemaApi, patchOpForField, postConfigPatchApi,
} from '../../api/config-schema'
import { apiMutateV2, currentSessionEpoch, isEpochCurrent, sessionEpoch } from '../../core'
import { configChoiceWord } from '../../lib/config-choice-words'
import { err, ok, type Result } from '../../lib/result'
import { isRecord } from '../../lib/type-guards'
import { dismissShellToast, pushShellToast } from '../../shell/shell-state'
import { NETWORK_MODES, type NetworkMode } from './sandboxes-model'

/** A choice made here. The row shows it until a measurement that began after the save has arrived: one that was already
 *  running may still have read the file from before it. */
interface Choice {
  readonly to: NetworkMode
  readonly stage: 'saving' | 'saved' | 'measuring'
}

type Choices = ReadonlyMap<string, Choice>

const NO_CHOICES: Choices = new Map()

/** Longer than a plain notice: this one can be answered. */
const UNDO_MS = 10_000

/** A failure stays until it is closed: it may be answered from another screen, where no row shows the old value. */
const UNTIL_CLOSED = 0

export interface InternetAccess {
  /** The choices that the last measurement does not have yet, by Keeper. */
  readonly choices: Choices
  readonly choose: (keeper: string, to: NetworkMode) => void
}

/** What the file said before, null when that was no mode, or else what went wrong. `over` is the only value that may be
 *  replaced, or null when any may. */
async function writeInternetAccess(
  keeper: string, to: NetworkMode, over: NetworkMode | null,
): Promise<Result<NetworkMode | null, string>> {
  const target = `keeper:${keeper}`
  const file = await fetchConfigSchemaApi(target)
  if (!file.ok) return err(file.error.message)
  const field = file.value.categories.flatMap(({ fields }) => fields)
    .find(({ full_key }) => full_key === KEEPER_NETWORK_FIELD)
  const was = NETWORK_MODES.find((mode) => mode === field?.current_value) ?? null
  if (over !== null && was !== over) return err('그사이 다른 값으로 바뀌었습니다.')
  const change = field?.writable ? patchOpForField(field, to) : null
  if (change === null) return err('이 Keeper의 설정 파일에서는 바꿀 수 없습니다.')
  const written = await postConfigPatchApi({
    target, expectedSha256: file.value.file_sha256, dryRun: false, changes: [change],
  })
  return written.ok ? ok(was) : err(written.error.message)
}

export function useInternetAccess(measuredAt: number | null): InternetAccess {
  const epoch = sessionEpoch.value
  const [choices, setChoices] = useState(NO_CHOICES)
  const latest = useRef(NO_CHOICES)
  /** The notice of how each Keeper's last choice went. The next one takes its place, and its way back with it. */
  const notices = useRef(new Map<string, number>())

  const put = useCallback((next: Choices) => {
    latest.current = next
    setChoices(next)
  }, [])
  const set = useCallback((keeper: string, choice: Choice | undefined) => {
    const next = new Map(latest.current)
    if (choice) next.set(keeper, choice)
    else next.delete(keeper)
    put(next)
  }, [put])

  /** Has the server measure what was saved so far. It starts nothing while a measurement runs. */
  const measure = useCallback(async () => {
    const asked = [...latest.current].filter(([, { stage }]) => stage === 'saved')
    if (asked.length === 0) return
    const mine = currentSessionEpoch()
    const answer = await apiMutateV2<unknown>('POST', '/api/v1/infra/sandboxes/probe', {})
    if (!isEpochCurrent(mine) || !answer.ok || !isRecord(answer.value) || answer.value.refresh_started !== true) return
    for (const [keeper, choice] of asked) {
      if (latest.current.get(keeper) === choice) set(keeper, { ...choice, stage: 'measuring' })
    }
  }, [set])

  useEffect(() => {
    put(NO_CHOICES)
  }, [epoch, put])

  // A new measurement is here.
  useEffect(() => {
    const kept = [...latest.current].filter(([, { stage }]) => stage !== 'measuring')
    if (kept.length < latest.current.size) put(new Map(kept))
    void measure()
  }, [measuredAt, measure, put])

  const tell = useCallback((keeper: string, ...notice: Parameters<typeof pushShellToast>) => {
    const earlier = notices.current.get(keeper)
    if (earlier !== undefined) dismissShellToast(earlier)
    notices.current.set(keeper, pushShellToast(...notice))
  }, [])

  const choose = useCallback(function choose(keeper: string, to: NetworkMode, over: NetworkMode | null = null): void {
    const before = latest.current.get(keeper)
    if (before?.stage === 'saving') return
    const mine = currentSessionEpoch()
    set(keeper, { to, stage: 'saving' })
    void (async () => {
      const written = await writeInternetAccess(keeper, to, over)
      if (!isEpochCurrent(mine)) return
      if (!written.ok) {
        set(keeper, before)
        tell(keeper, `${keeper}의 인터넷 접근을 바꾸지 못했습니다: ${written.error}`, 'error', UNTIL_CLOSED)
        return
      }
      set(keeper, { to, stage: 'saved' })
      // Arrow keys change a closed picker in some browsers, and the row does not offer the allowed list once it is left.
      // The way back is to what the file said, which the row may not have shown yet, and over this change only.
      const was = written.value
      tell(
        keeper,
        `${keeper}의 인터넷 접근: ${configChoiceWord(KEEPER_NETWORK_FIELD, to)}. 다음 턴부터 적용됩니다.`,
        'success', UNDO_MS,
        was === null || was === to ? undefined : { label: '되돌리기', run: () => choose(keeper, was, to) },
      )
      await measure()
    })()
  }, [measure, set, tell])

  return useMemo(() => ({ choices, choose }), [choices, choose])
}
