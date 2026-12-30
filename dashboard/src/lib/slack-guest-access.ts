// Both the Keeper card and the account administrator end an invitation.
// Neither action edits the sender list on a Patchbay cable.
export const SLACK_GUEST_INVITATION_END = '코드로 받은 손님 권한이 끝납니다.'
export const SLACK_GUEST_REVOKE_NOTICE =
  `${SLACK_GUEST_INVITATION_END} Patchbay의 Slack 멘션 허용 목록에 남아 있으면 지정한 채널에서 계속 부를 수 있습니다. 직접 멘션까지 막으려면 해당 목록에서도 멤버를 빼세요.`

export const SLACK_GUEST_MEMORY_NOTICE = '손님과 나눈 내용이 이 Keeper의 다른 대화에 쓰이거나, 이전 대화의 내용이 손님에게 보내는 답에 담길 수 있습니다.'
