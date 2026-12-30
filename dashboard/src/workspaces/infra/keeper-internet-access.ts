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
import { isRecord } from '../../lib/type-guards'
import { dismissShellToast, pushShellToast } from '../../shell/shell-state'
import type { NetworkMode } from './sandboxes-model'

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
  readonly choose: (keeper: string, from: NetworkMode, to: NetworkMode) => void
}

/** Null when it is written, or else what went wrong. `onlyFrom` is what the file has to say still, or null when any
 *  value may be replaced. */
async function writeInternetAccess(keeper: string, to: NetworkMode, onlyFrom: NetworkMode | null): Promise<string | null> {
  const target = `keeper:${keeper}`
  const file = await fetchConfigSchemaApi(target)
  if (!file.ok) return file.error.message
  const field = file.value.categories.flatMap(({ fields }) => fields)
    .find(({ full_key }) => full_key === KEEPER_NETWORK_FIELD)
  if (field && onlyFrom !== null && field.current_value !== onlyFrom) return '그사이 다른 값으로 바뀌었습니다.'
  const change = field?.writable ? patchOpForField(field, to) : null
  if (change === null) return '이 Keeper의 설정 파일에서는 바꿀 수 없습니다.'
  const written = await postConfigPatchApi({
    target, expectedSha256: file.value.file_sha256, dryRun: false, changes: [change],
  })
  return written.ok ? null : written.error.message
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

  // Taking a change back replaces that change only, and not what someone else has chosen since.
  const choose = useCallback(function choose(
    keeper: string, from: NetworkMode, to: NetworkMode, takingBack = false,
  ): void {
    const before = latest.current.get(keeper)
    if (before?.stage === 'saving') return
    const mine = currentSessionEpoch()
    set(keeper, { to, stage: 'saving' })
    void (async () => {
      const trouble = await writeInternetAccess(keeper, to, takingBack ? from : null)
      if (!isEpochCurrent(mine)) return
      if (trouble !== null) {
        set(keeper, before)
        tell(keeper, `${keeper}의 인터넷 접근을 바꾸지 못했습니다: ${trouble}`, 'error', UNTIL_CLOSED)
        return
      }
      set(keeper, { to, stage: 'saved' })
      // Arrow keys change a closed picker in some browsers, and the row does not offer the allowed list once it is left.
      tell(
        keeper,
        `${keeper}의 인터넷 접근: ${configChoiceWord(KEEPER_NETWORK_FIELD, to)}. 다음 턴부터 적용됩니다.`,
        'success', UNDO_MS, { label: '되돌리기', run: () => choose(keeper, to, from, true) },
      )
      await measure()
    })()
  }, [measure, set, tell])

  return useMemo(() => ({ choices, choose }), [choices, choose])
}
