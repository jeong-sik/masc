/**
 * The Keeper status popover in one sentence: whether the Keeper is fine and,
 * when a person has to act, the one thing to do next.
 *
 * Every reading comes from a field the Keeper row already carries. Each wire
 * word is read against the closed set the server writes
 * (`Keeper_state_machine_phase`, `Keeper_status_runtime.keeper_health`,
 * `Keeper_execution_receipt.operator_disposition_kind` and its reasons). A
 * word outside that set reads as unknown, never as fine.
 */

import { EFFECT_REVIEW, EFFECT_REVIEW_STEP, keeperOperatorAction, NO_MODEL_SETTINGS, NO_MODEL_SETTINGS_STEP } from '../../api/keeper-diagnostics'
import type { Observed } from '../../core/resource-cache'
import type { KeeperDeclaration, KeeperRosterItem } from './types'
import { resolveCopy } from '../../lib/copy'
import { isPersonKeeper } from './keeper-access'
import { KEEPER_ACTION } from './keeper-action-words'
import { parseKeeperHealth, parseKeeperPhase, type KeeperHealth } from './keeper-health'

export const DEBUG_FOLD_LABEL = '디버깅용 세부 정보'

/** `ok` and `pending` need nobody; `warn` waits on a person's choice;
 *  `bad` is a fault; `unknown` is a reading the dashboard could not make. */
export type KeeperStatusTone = 'ok' | 'pending' | 'warn' | 'bad' | 'unknown'

export interface KeeperStatusSentence {
  readonly tone: KeeperStatusTone
  readonly says: string
  readonly next: string | null
}

/** The lifecycle button the header shows this viewer, if any. */
export type KeeperRestartButton = 'boot' | 'resume' | 'none'

export interface KeeperStatusReading {
  readonly keeper: Pick<
    KeeperRosterItem,
    | 'ownership'
    | 'phase'
    | 'health'
    | 'paused'
    | 'declaration'
    | 'directory_issue'
    | 'boot_refusal'
    | 'runtime_blocker_summary'
    | 'runtime_path_rest'
    | 'last_failure'
    | 'operator_disposition'
    | 'operator_disposition_reason'
    | 'active_turn'
    | 'waiting_summary'
  >
  /** How the running-turn read went. `undefined` when the caller gave no
   *  separate read, so `active_turn` is the whole reading. */
  readonly turnStatus: Observed<unknown>['kind'] | undefined
  readonly restartButton: KeeperRestartButton
}

const DISPOSITIONS = [
  'pass',
  'fail_open_next_runtime',
  'retry_later',
  'pass_next_model',
  'operator_action_required',
  EFFECT_REVIEW,
  'user_cancelled',
  'skipped',
  'unknown',
] as const
type Disposition = (typeof DISPOSITIONS)[number]

/** The reasons the server pairs with `operator_action_required`. */
const ACTION_REASONS = [
  'config_invalid',
  'authorization_refused',
  'transcript_corruption',
  'official_client_session_refused',
] as const
type ActionReason = (typeof ACTION_REASONS)[number]

const READ_ERROR_STEP = `아래 ${DEBUG_FOLD_LABEL}에서 최근 오류를 읽어 주세요.`
const PAUSED_SAYS = '일시정지돼 있습니다.'
const STATE_UNREAD_SAYS = '지금 상태를 읽지 못했습니다.'

function oneOf<T extends string>(words: readonly T[], raw: string | null | undefined): T | null {
  if (raw == null) return null
  const word = raw.trim().toLowerCase()
  return words.find((known) => known === word) ?? null
}

function sentence(tone: KeeperStatusTone, says: string, next: string | null = null): KeeperStatusSentence {
  return { tone, says, next }
}

/** A server due time as local time; the text as sent when it does not parse. */
export function formatDueAt(iso: string): string {
  const date = new Date(iso)
  return Number.isNaN(date.getTime()) ? iso : date.toLocaleString()
}

function restartStep(button: KeeperRestartButton): string | null {
  switch (button) {
    case 'boot': return `「${resolveCopy(KEEPER_ACTION.start)}」를 눌러 주세요.`
    case 'resume': return `「${resolveCopy(KEEPER_ACTION.resume)}」를 눌러 주세요.`
    case 'none': return null
  }
}

// A Keeper that has never run is switched on, not back on.
function firstBootStep(button: KeeperRestartButton): string | null {
  switch (button) {
    case 'boot': return `「${resolveCopy(KEEPER_ACTION.start)}」를 눌러 주세요.`
    case 'resume':
    case 'none':
      return restartStep(button)
  }
}

/** The server lists the model and the sandbox as unchecked for every Keeper that never started, whatever their state,
 *  so only a declaration that does not read stands in the way of the start button. */
function notStarted(declaration: KeeperDeclaration, button: KeeperRestartButton): KeeperStatusSentence {
  return declaration.requirements.includes('declaration_invalid')
    ? sentence('warn', '설정 파일에 틀린 곳이 있어 켤 수 없습니다.', 'Keeper 설정 파일을 고쳐 주세요.')
    : sentence('warn', '아직 한 번도 켜지 않았습니다.', firstBootStep(button))
}

function actionRequired(reason: ActionReason | null, isPersonal: boolean): KeeperStatusSentence {
  if (reason === null) return sentence('bad', '사람이 처리해야 하는 실패가 있습니다.', READ_ERROR_STEP)
  switch (reason) {
    case 'config_invalid':
      return sentence('bad', 'Keeper 설정이 잘못돼서 턴을 시작하지 못했습니다.', 'Keeper 설정을 고쳐 주세요.')
    case 'authorization_refused':
      return sentence('bad', '모델 제공자가 권한을 이유로 요청을 거절했습니다.', isPersonal
        ? '이 Keeper의 소유자가 「개인 Keeper」의 「이 Keeper의 모델」에서 다른 모델을 골라야 합니다.'
        : '「설정」의 「모델 순서」에서 다른 순서를 고르세요.')
    case 'transcript_corruption':
      return sentence('bad', '대화 기록이 깨져서 다음 턴도 같은 곳에서 실패합니다.', '저장된 대화 기록 체크포인트를 지워 주세요.')
    case 'official_client_session_refused':
      return sentence('bad', '공식 클라이언트 세션이 바뀌어서 이어 하던 작업을 계속할 수 없습니다.', '그 작업을 어떻게 할지 정해 주세요.')
  }
}

/** A current effect review takes precedence over an older receipt. */
function operatorFault(
  disposition: Disposition | null,
  reasonRaw: string | null | undefined,
  isPersonal: boolean,
): KeeperStatusSentence | null {
  if (disposition === null) return null
  switch (disposition) {
    case 'operator_action_required':
      return actionRequired(oneOf(ACTION_REASONS, reasonRaw), isPersonal)
    case EFFECT_REVIEW:
      return sentence('bad', '이전 턴의 도구 실행 결과를 확인해야 합니다.', EFFECT_REVIEW_STEP)
    case 'pass':
    case 'fail_open_next_runtime':
    case 'retry_later':
    case 'pass_next_model':
    case 'user_cancelled':
    case 'skipped':
    case 'unknown':
      return null
  }
}

function resting(releaseAt: string | null): KeeperStatusSentence {
  return releaseAt === null
    ? sentence('warn', '부를 수 있는 모델이 모두 휴식 중이며, 해제 시각을 알 수 없습니다.')
    : sentence('warn', `부를 수 있는 모델이 모두 휴식 중이라 ${formatDueAt(releaseAt)}까지 작업을 받을 수 없습니다.`)
}

function ready(reading: KeeperStatusReading, health: 'healthy' | 'idle'): KeeperStatusSentence {
  if (reading.keeper.active_turn !== null) return sentence('ok', '작업 중입니다.')
  switch (reading.turnStatus) {
    case 'loading':
      return sentence('pending', '지금 일하는지 확인하는 중입니다.')
    case 'failed':
    case 'absent':
    case 'unreported':
      return sentence('unknown', '켜져 있지만 지금 일하는지는 읽지 못했습니다.')
    case 'value':
    case undefined: {
      const waiting = reading.keeper.waiting_summary
      if (waiting && 'diagnostics' in waiting && (waiting.diagnostics?.runtime_quota_spent ?? 0) > 0) {
        return sentence('warn', '켜져 있지만 지금 부를 수 있는 모델이 없습니다.')
      }
      return health === 'idle'
        ? sentence('ok', '켜져 있고, 아직 한 번도 일하지 않았습니다.')
        : sentence('ok', '켜져 있고 다음 일을 기다립니다.')
    }
  }
}

function running(reading: KeeperStatusReading): KeeperStatusSentence {
  const { keeper } = reading
  const action = keeperOperatorAction(keeper)
  const disposition = action === null ? null : (oneOf(DISPOSITIONS, action.kind) ?? 'unknown')
  const isPersonal = isPersonKeeper(keeper.ownership)
  const fault = operatorFault(disposition, action?.reason, isPersonal)
  if (fault !== null) return fault
  // No turn opens before the owner picks a model, however the last one ended.
  if (isPersonal && keeper.runtime_path_rest?.status === 'unassigned') {
    return sentence('warn', '고른 모델이 없어서 새 일을 시작하지 못합니다.', '이 Keeper의 주인이 「Personal」의 「이 Keeper의 모델」에서 모델을 골라야 합니다.')
  }
  const health: KeeperHealth | null = parseKeeperHealth(keeper.health)
  if (health === 'failing' || keeper.runtime_blocker_summary !== null) {
    return sentence('bad', '최근 턴이 실패하고 있습니다.', READ_ERROR_STEP)
  }
  if (keeper.runtime_path_rest?.status === 'resting') return resting(keeper.runtime_path_rest.release_at)
  if (disposition === 'unknown') return sentence('unknown', '마지막 턴이 어떻게 끝났는지 알 수 없습니다.')
  if (health === null) return sentence('unknown', STATE_UNREAD_SAYS)
  switch (health) {
    // A running phase never reads offline on the server; the two reads disagree.
    case 'offline': return sentence('unknown', STATE_UNREAD_SAYS)
    // The server could not read the Keeper's health itself (KH_unknown).
    case 'unknown': return sentence('unknown', '서버도 지금 상태를 알지 못합니다.')
    case 'healthy':
    case 'idle':
      return ready(reading, health)
  }
}

export function keeperStatusSentence(reading: KeeperStatusReading): KeeperStatusSentence {
  const { keeper } = reading
  // A config file that does not read stops the Keeper whatever its phase says.
  if (keeper.directory_issue !== null) {
    return sentence('bad', 'Keeper 설정 파일을 읽지 못해서 일을 할 수 없습니다.', 'Keeper 설정 파일을 고쳐 주세요.')
  }
  if (keeper.boot_refusal != null) return sentence('bad', '서버가 이 Keeper를 켜지 못했습니다.', READ_ERROR_STEP)
  if (keeper.declaration) return notStarted(keeper.declaration, reading.restartButton)
  // Until the server loads a runtime, no Keeper runs and no button starts one.
  if (keeper.runtime_path_rest?.status === 'not_loaded') return sentence('bad', NO_MODEL_SETTINGS, NO_MODEL_SETTINGS_STEP)
  const phase = parseKeeperPhase(keeper.phase)
  if (phase === null) return sentence('unknown', STATE_UNREAD_SAYS)
  switch (phase) {
    case 'offline':
    case 'stopped':
      return sentence('warn', '꺼져 있습니다.', restartStep(reading.restartButton))
    case 'crashed':
      return sentence('bad', '오류로 멈췄습니다.', restartStep(reading.restartButton))
    case 'draining':
      return sentence('pending', '하던 일을 마치고 멈추는 중입니다.')
    case 'restarting':
      return sentence('pending', '다시 켜지는 중입니다.')
    case 'paused':
      return sentence('warn', PAUSED_SAYS, restartStep(reading.restartButton))
    case 'running':
      return keeper.paused
        ? sentence('warn', PAUSED_SAYS, restartStep(reading.restartButton))
        : running(reading)
  }
}
