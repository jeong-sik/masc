import type { ApiError } from '../../core/transport'
import { say } from '../models/words'
import { failureOutcome } from '../runtime/write-outcome'
import { keeperPhaseLabel } from './keeper-health'
import type { KeeperReceipt } from './keeper-lifecycle-receipt'

export type KeeperActionNotice = {
  readonly tone: 'success' | 'info' | 'warn' | 'bad'
  readonly text: string
}

export function failedAction(label: string, error?: ApiError): KeeperActionNotice {
  if (error && failureOutcome(error.kind) === 'refused') {
    return { tone: 'bad', text: say(`「${label}」 요청 거절 · ${error.message}`, `${label} refused · ${error.message}`) }
  }
  return { tone: 'warn', text: say(`「${label}」 결과 미확인 · 다시 요청하기 전에 상태를 확인하세요.`,
    `${label} unconfirmed · check the current state before trying again.`) }
}

export function actionNotice(label: string, result: KeeperReceipt): KeeperActionNotice {
  const notice = (tone: KeeperActionNotice['tone'], ko: string, en: string) =>
    ({ tone, text: `${label} · ${say(ko, en)}` })
  switch (result.kind) {
    case 'applied':
      return notice('success', '서버가 처리했습니다.', 'Applied.')
    case 'already_live':
      return notice('info', '이미 실행 중이라 깨우기 신호를 보냈습니다.', 'Already running. Wake signal sent.')
    case 'already_absent':
      return notice('info', '등록된 실행이 없습니다.', 'No registered runtime.')
    case 'submitted':
      return notice('info', `종료 요청 접수 · ${result.operation}`, `Shutdown submitted · ${result.operation}`)
    case 'already_pending':
      return notice('info', `이미 종료 진행 중 · ${result.operation}`, `Shutdown already pending · ${result.operation}`)
    case 'projection_failed':
      return notice('warn', `설정 저장됨 · 실행 상태 반영 실패 · ${result.reason}`,
        `Saved · runtime update failed · ${result.reason}`)
    case 'pause':
    case 'resume': {
      if (result.phase === 'unregistered') return notice('info', '설정 저장됨 · 등록된 실행 없음', 'Saved · no registered runtime')
      const applied = result.phase === (result.kind === 'pause' ? 'paused' : 'running')
      return notice(applied ? 'success' : 'info',
        `설정 저장됨 · 실행 상태 ${keeperPhaseLabel(result.phase)}`, `Saved · runtime ${result.phase}`)
    }
    case 'signalled':
      return notice('info', '중단 신호를 보냈습니다. 턴이 끝났는지 확인하세요.', 'Signal sent. Check whether the turn has ended.')
    case 'observed_turn_changed':
      return notice('warn', '화면에 보인 턴이 바뀌어 중단하지 않았습니다.', 'Turn changed. No signal sent.')
    case 'settling':
      return notice('warn', '이미 턴을 마무리하고 있습니다.', 'The turn is settling.')
    case 'maintenance_running':
      return notice('warn', '유지보수 턴은 중단할 수 없습니다.', 'A maintenance turn cannot be interrupted.')
    case 'slot_held_by_autonomous_turn':
      return notice('warn', '다른 자율 턴이 실행 중이라 중단하지 않았습니다.', 'Another autonomous turn is running. No signal sent.')
    case 'interrupt_failed':
      return notice('bad', `${result.detail} · 사건 ${result.incident}`, `${result.detail} · incident ${result.incident}`)
  }
}
