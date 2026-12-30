/**
 * A Keeper's internet access, changed where it is read: on the list of sandboxes and on the Keeper's own page. The
 * choice is written to the Keeper's file, as its settings do, and holds from the Keeper's next turn. The server reads
 * that file for every answer, so a screen shows the choice by reading again.
 */

import { useMemo, useState, type Dispatch, type SetStateAction } from 'react'
import {
  KEEPER_NETWORK_FIELD, fetchConfigSchemaApi, patchOpForField, postConfigPatchApi,
} from '../../api/config-schema'
import { currentSessionEpoch, isEpochCurrent } from '../../core'
import { configChoiceWord } from '../../lib/config-choice-words'
import { err, ok, type Result } from '../../lib/result'
import { dismissShellToast, pushShellToast } from '../../shell/shell-state'
import { NETWORK_MODES, type NetworkMode } from './sandboxes-model'

/** Longer than a plain notice: this one can be answered. */
const UNDO_MS = 10_000

/** A failure stays until it is closed: it may be answered from another screen, where nothing shows the old value. */
const UNTIL_CLOSED = 0

/** What is being written, by Keeper, until the screen has read it back. */
type Saving = ReadonlyMap<string, NetworkMode>

const NOTHING: Saving = new Map()

export interface InternetAccess {
  readonly saving: Saving
  readonly choose: (keeper: string, from: NetworkMode, to: NetworkMode) => void
}

/** Reads the file as the server does, which takes a "None" written by hand for `none`. */
function modeIn(written: unknown): NetworkMode | undefined {
  const word = typeof written === 'string' ? written.trim().toLowerCase() : null
  return NETWORK_MODES.find((mode) => mode === word)
}

/** Writes only over the value that was read here, so that a row from before someone else's change does not undo it. */
async function writeInternetAccess(keeper: string, from: NetworkMode, to: NetworkMode): Promise<Result<true, string>> {
  const target = `keeper:${keeper}`
  const file = await fetchConfigSchemaApi(target)
  if (!file.ok) return err(file.error.message)
  const field = file.value.categories.flatMap(({ fields }) => fields)
    .find(({ full_key }) => full_key === KEEPER_NETWORK_FIELD)
  const change = field?.writable ? patchOpForField(field, to) : null
  if (!field || change === null) return err('이 Keeper의 설정 파일에서는 바꿀 수 없습니다.')
  if (modeIn(field.current_value) !== from) return err('그사이 다른 값으로 바뀌었습니다.')
  const written = await postConfigPatchApi({
    target, expectedSha256: file.value.file_sha256, dryRun: false, changes: [change],
  })
  return written.ok ? ok(true) : err(written.error.message)
}

/** The screen that a choice was made on. */
interface Screen {
  /** Reads what it shows of its Keepers. */
  readonly reread: () => Promise<unknown>
  readonly setSaving: Dispatch<SetStateAction<Saving>>
}

/** The notice of how each Keeper's last choice went, on whichever screen. The next one takes its place, and its way
 *  back with it. */
const notices = new Map<string, number>()

function tell(keeper: string, ...notice: Parameters<typeof pushShellToast>): void {
  const earlier = notices.get(keeper)
  if (earlier !== undefined) dismissShellToast(earlier)
  notices.set(keeper, pushShellToast(...notice))
}

async function change(screen: Screen, keeper: string, from: NetworkMode, to: NetworkMode): Promise<void> {
  const session = currentSessionEpoch()
  screen.setSaving((now) => new Map(now).set(keeper, to))
  const written = await writeInternetAccess(keeper, from, to)
  await screen.reread()
  screen.setSaving((now) => new Map([...now].filter(([name]) => name !== keeper)))
  if (!isEpochCurrent(session)) return
  if (written.ok) {
    // One press is easily made by mistake.
    tell(
      keeper,
      `${keeper}의 인터넷 접근: ${configChoiceWord(KEEPER_NETWORK_FIELD, to)}. 다음 턴부터 적용됩니다.`,
      'success', UNDO_MS, { label: '되돌리기', run: () => { void change(screen, keeper, to, from) } },
    )
  } else {
    tell(keeper, `${keeper}의 인터넷 접근을 바꾸지 못했습니다: ${written.error}`, 'error', UNTIL_CLOSED)
  }
}

export function useInternetAccess(reread: () => Promise<unknown>): InternetAccess {
  const [saving, setSaving] = useState(NOTHING)
  return useMemo(() => ({
    saving,
    choose: (keeper, from, to) => { void change({ reread, setSaving }, keeper, from, to) },
  }), [reread, saving])
}
