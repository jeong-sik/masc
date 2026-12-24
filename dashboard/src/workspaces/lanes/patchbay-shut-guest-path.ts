import type { PatchbayShutGuestPath } from './patchbay-model'

/** What the rack says of a Keeper whose guests are not answered: how its path stands, and what opens it. A new
 *  guest code opens a path where no patch wires one, for an operator's Keeper and a person's alike. */
export function shutGuestPathWords(path: PatchbayShutGuestPath): { readonly state: string; readonly remedy: string } {
  switch (path.reason) {
    case 'NOT_WIRED':
      return { state: 'Slack 손님 길 없음', remedy: '이 Keeper의 손님 코드를 새로 만들면 길도 같이 생깁니다.' }
    case 'TURNED_OFF':
      return {
        state: 'Slack 손님 길 꺼짐',
        remedy: `패치 ${path.patchId}를 켜면 손님 말을 받습니다. 운영자 패치는 운영자가, 개인 패치는 그 주인이 켭니다.`,
      }
    case 'WRITER_FILTERED':
      return {
        state: 'Slack 초대 사용자 제외됨',
        remedy: `패치 ${path.patchId}에서 수신과 답장 양쪽 작성자 필터를 확인해 주세요.`,
      }
    case 'NOT_VOUCHED':
      return {
        state: 'Slack 손님 길 막힘',
        remedy: `패치 ${path.patchId}의 주인이 이 Keeper의 주인이 아니거나, 그 계정이 꺼져 있습니다. 패치 주인이나 운영자가 그 패치를 지운 뒤 손님 코드를 새로 만들면 길이 다시 생깁니다.`,
      }
  }
}
