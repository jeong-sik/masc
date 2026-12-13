import type { PatchbayPendingDelivery } from './patchbay-model'

export const deliveryStatusInfo = {
  READY: { label: '전달 준비', attention: false },
  RECEIVER_REFUSED: { label: '수신 거절', attention: true },
  AWAITING_RECEIPT: { label: '접수 확인 중', attention: false },
  OUTCOME_UNKNOWN: { label: '결과 미확인', attention: true },
  AUTHORITY_UNVERIFIED: { label: '권한 기록 없음', attention: true },
  AUTHORITY_UNAVAILABLE: { label: '권한 확인 대기', attention: true },
  AUTHORITY_CHANGED: { label: '연결 변경 보류', attention: true },
  WORKER_NOT_READY: { label: '워커 준비 중', attention: false },
  REQUEST_TARGET_CONFLICT: { label: '요청 충돌', attention: true },
} satisfies Record<PatchbayPendingDelivery['status'], { label: string; attention: boolean }>
