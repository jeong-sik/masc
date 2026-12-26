/**
 * What ends and what stays on the server when an Admin disables or deletes a person, for the confirmation of both.
 *
 * What the person has comes from the access read. What becomes of it is what lib/auth/authz_state.ml does: the
 * sessions, the tokens and the invitations of the person end with either and never come back (`cut_off`); a deletion
 * also ends their Slack links and the guests of the Keepers whose Slack owner they are. Everything else that asks for a
 * person who acts waits while they are disabled and goes on when they are enabled. Neither touches a file, a key or an
 * allowlist entry.
 */

import { html } from '../../lib/html'
import type { ReactElement, ReactNode } from 'react'
import { accessPath, useAccessRead, type MemberAccess } from './member-access'

export type Leaving = 'disable' | 'delete'

/** The line of a list, when there is something to count. */
function counted(count: number, words: string): readonly string[] {
  return count === 0 ? [] : [words]
}

function endingLines(access: MemberAccess, leaving: Leaving): readonly string[] {
  const wait = leaving === 'disable' ? ' (다시 켤 때까지)' : ''
  const guests = access.slackGuests.reduce((sum, keeper) => sum + keeper.guests, 0)
  const lent = access.runtimes.reduce((sum, runtime) => sum + runtime.lentTo.length, 0)
  return [
    // Those of a disabled person ended when they were disabled.
    ...(access.status === 'disabled' ? [] : ['로그인 모두']),
    ...counted(access.openPats, `토큰(PAT) ${access.openPats}개`),
    ...counted(access.openInvitations, `이 사람이 낸 초대 ${access.openInvitations}개`),
    ...counted(guests, `이 사람이 Slack 주인인 Keeper의 손님 ${guests}명${wait}`),
    ...counted(lent, `남에게 빌려준 모델 ${lent}건${wait}`),
    ...counted(access.slackAccounts, `연결한 Slack 계정 ${access.slackAccounts}개${wait}`),
    // The server counts neither the guests nor the Slack accounts of a person who does not act. They have stopped
    // already, and a deletion ends them for good.
    ...(leaving === 'delete' && !access.acts
      ? ['연결한 Slack 계정과 Slack 손님 모두 (비활성이거나 보류 중인 사람의 것은 서버가 세지 않습니다)']
      : []),
  ]
}

function stayingLines(access: MemberAccess): readonly string[] {
  // An account whose removal began is on its way out, or gone.
  const accounts = access.accounts.filter(({ removal }) => removal !== 'begun').length
  const keepers = access.keepers.map(({ engineName }) => engineName)
  return [
    ...counted(keepers.length, `Keeper ${keepers.length}개의 파일과 대화 (${keepers.join(', ')})`),
    ...counted(accounts, `모델 계정 ${accounts}개의 로그인 정보와 API 키`),
    ...(access.patches === null
      ? ['패치 (서버가 몇 개인지 읽지 못했습니다)']
      : counted(access.patches.length, `패치 ${access.patches.length}개`)),
    ...counted(
      access.openRegistrations,
      `이 사람이 올린 허용 목록 ${access.openRegistrations}개 (여기 적힌 사람은 계속 들어올 수 있습니다)`,
    ),
  ]
}

function lines(shown: readonly string[]): ReactNode {
  return shown.length === 0 ? '없음' : shown.map((line) => html`<div key=${line}>${line}</div>`)
}

/** The two lists. They inform and decide nothing, so the confirmation works while they are read and without them. */
export function MemberLeavingLists({ userId, leaving }: {
  readonly userId: string
  readonly leaving: Leaving
}): ReactElement {
  const shown = useAccessRead(accessPath(userId))
  switch (shown.kind) {
    case 'reading':
      return html`<p className="ap-muted" data-testid="member-leaving">무엇이 끝나고 무엇이 남는지 읽는 중…</p>`
    case 'failed':
      return html`
        <div className="ap-inline-alert ap-inline-alert--warn" role="alert" data-testid="member-leaving">
          무엇이 끝나고 무엇이 남는지 읽지 못했습니다: ${shown.message}
        </div>
      `
    case 'read':
      return html`
        <dl className="ap-kv-grid" data-testid="member-leaving">
          <div><dt>지금 끝나는 것</dt><dd data-testid="member-leaving-ends">${lines(endingLines(shown.access, leaving))}</dd></div>
          <div><dt>서버에 남는 것</dt><dd data-testid="member-leaving-stays">${lines(stayingLines(shown.access))}</dd></div>
        </dl>
      `
  }
}
