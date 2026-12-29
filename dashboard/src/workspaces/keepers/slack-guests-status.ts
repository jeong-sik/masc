import { refusedReasonLabel } from '../../lib/patchbay-refused-reason'
import type { SlackGuestPath, SlackGuests } from './slack-guests-wire'

export interface SlackGuestStatus {
  readonly tone: 'ok' | 'warn' | 'neutral'
  /** Whom the app answers now. */
  readonly now: string
  /** The one thing to do next, or null when nothing is left to do. */
  readonly next: string | null
}

const reinvite = (count: number) =>
  count === 0 ? '' : ` 전에 허락한 ${count}명은 등록한 뒤 다시 초대해야 합니다.`

/** What stops guests at the patches, and what opens them. Null when they pass. */
function shutPath(path: SlackGuestPath | null): string | null {
  if (path === null) return null
  switch (path.state) {
    case 'open':
    // The active-owner branch handles missing paths with existing guests.
    case 'not_wired':
      return null
    case 'off':
      return `Patchbay에서 패치 ${path.patchId}를 켜세요. 꺼져 있어서 초대 사용자 메시지가 Keeper에 닿지 않습니다.`
    case 'writer_filtered':
      return `Patchbay에서 패치 ${path.patchId}의 받는 케이블과 답장 케이블을 확인하세요. 작성자 조건에 초대 사용자가 빠져 있습니다.`
    case 'not_vouched':
      return `Patchbay에서 패치 ${path.patchId}의 소유자와 게이트를 확인하세요. 지금은 이 Keeper의 초대 사용자 메시지를 통과시키지 않습니다.`
    case 'unreadable': {
      const files = path.files.map(file => `${file.patch}(${refusedReasonLabel(file.reason)})`).join(', ')
      return files === ''
        ? '패치를 읽지 못했습니다. 잠시 뒤에 새로고침을 누르세요.'
        : `서버가 읽지 못한 패치가 있습니다: ${files}. Patchbay의 「설정 오류」를 보고 고치세요. 고칠 때까지 초대 사용자 메시지와 새 초대가 막힙니다.`
    }
  }
}

const invitedCount = (guests: SlackGuests) => guests.grants.filter(grant => !grant.revocationPending).length

/** The status while `waiting` approvals hold this Keeper's work. Null when none does, or when no guest gets an
 *  answer anyway. An approval does not say who asked, so this names no guest. */
export function heldGuestStatus(guests: SlackGuests, waiting: number): SlackGuestStatus | null {
  const invited = invitedCount(guests)
  if (waiting === 0 || guests.owner.state !== 'active' || guests.guestPath?.state !== 'open') return null
  if (invited === 0 && !guests.guestPath.mentionList) return null
  return {
    tone: 'warn',
    now: `승인을 기다리는 일이 ${waiting}건 있습니다.`,
    next: `${slackGuestStatus(guests).now} 대기 중인 일은 승인하거나 거절해야 이어집니다.`,
  }
}

export function slackGuestStatus(guests: SlackGuests): SlackGuestStatus {
  const { owner, formerGuestCount: former } = guests
  const nobody = '아무에게도 답하지 않습니다.'
  switch (owner.state) {
    case 'unregistered':
      return { tone: 'warn', now: nobody, next: `아래에서 주인을 등록하세요. 관리자가 등록한 전용 봇이 먼저 연결되어 있어야 합니다.${reinvite(former)}` }
    case 'suspended':
      return { tone: 'warn', now: nobody, next: `처음 등록한 Slack 계정으로 주인을 다시 등록하세요.${reinvite(former)}` }
    case 'app_changed':
      return { tone: 'warn', now: nobody, next: '바뀐 앱에 주인을 다시 등록하세요. 손님은 그 뒤에 다시 초대합니다.' }
    case 'workspace_changed':
      return { tone: 'warn', now: nobody, next: `주인을 등록한 워크스페이스(${owner.teamId})에 설치한 앱을 연결하세요. 기존 초대와 손님은 취소할 수 있습니다.` }
    case 'disconnected':
      return { tone: 'warn', now: nobody, next: 'Slack 앱 연결을 확인할 수 없습니다. 앱을 다시 연결하고 새로고침을 누르세요. 기존 초대와 손님은 취소할 수 있습니다.' }
    case 'another':
      // The server compares MASC account IDs before checking whether
      // the bot can reply. It withholds the guest list for this viewer.
      return {
        tone: 'neutral',
        now: '지금 로그인한 MASC 계정과 Slack 주인을 등록한 계정이 다릅니다.',
        next: '손님 목록은 처음 주인을 등록한 MASC 계정으로 로그인하면 보입니다. Slack MCP를 연결해도 주인과 손님 등록은 그대로 유지됩니다.',
      }
    case 'active': {
      const invited = invitedCount(guests)
      if (guests.guestPath?.state === 'not_wired' && invited > 0) {
        return {
          tone: 'warn',
          now: '주인에게만 답합니다.',
          next: 'Patchbay에서 초대 사용자 배선을 복구하거나 초대 코드를 발급해 새 배선을 만드세요.',
        }
      }
      const shut = shutPath(guests.guestPath)
      if (shut !== null) return { tone: 'warn', now: '주인에게만 답합니다.', next: shut }
      const mentions = guests.guestPath?.state === 'open' && guests.guestPath.mentionList
      const now = mentions
        ? `주인${invited === 0 ? '' : `과 초대 손님 ${invited}명`}에게 답합니다. 지정한 채널에서는 허용 목록의 사람과 봇이 직접 멘션해도 답합니다.`
        : invited === 0 ? '주인에게만 답합니다.' : `주인과 손님 ${invited}명에게 답합니다.`
      if (former > 0) return { tone: 'warn', now, next: `전에 허락한 ${former}명에게 새 코드를 보내 다시 초대하세요.` }
      return { tone: 'ok', now, next: invited === 0 && !mentions ? '다른 사람도 쓰게 하려면 손님 코드를 만들어 보내세요.' : null }
    }
  }
}
