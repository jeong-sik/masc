/** What a transcript row says about itself: when, who, how its delivery stands, and which files it carries. */

import { decodeAttachmentRef, dedupeAttachments, type AttachmentRef } from '../../api/attachments'
import type { ChatDeliveryState, ChatTranscriptEntry } from './types'

export function chatInstant(ts: number): Date | null {
  if (!Number.isFinite(ts) || ts <= 0) return null
  const ms = ts < 1_000_000_000_000 ? ts * 1000 : ts
  const instant = new Date(ms)
  return Number.isFinite(instant.getTime()) ? instant : null
}

export function formatChatTime(ts: number): string | null {
  const d = chatInstant(ts)
  if (d === null) return null
  const hh = String(d.getHours()).padStart(2, '0')
  const mm = String(d.getMinutes()).padStart(2, '0')
  return `${hh}:${mm}`
}

export function formatChatSpeakerLabel(
  msg: ChatTranscriptEntry,
  keeperName: string,
  autonomousSummary: string | null,
  memoryOnly: boolean,
): string {
  if (msg.role === 'user') {
    const actor = msg.speakerName ?? msg.speakerId ?? null
    if (msg.speakerAuthority === 'keeper') {
      return `Keeper · ${actor ?? 'keeper'}`
    }
    if (msg.speakerAuthority === 'external') {
      return actor ? `${actor} (외부)` : '외부 발신자'
    }
    if (msg.speakerAuthority === 'agent_session') {
      return actor ? `${actor} (에이전트 세션)` : '에이전트 세션'
    }
    if (msg.speakerAuthority === 'owner') {
      return actor && actor.toLowerCase() !== 'operator' ? `Operator (${actor})` : 'Operator'
    }
    return actor ?? msg.speakerLabel ?? '사용자'
  }
  // The Keeper's account sent it; an operator wrote it from the Dashboard.
  if (msg.deliveryProvenance?.delivery_key.kind === 'operator_reply') return `Operator 답장 · ${keeperName} 계정`
  if (autonomousSummary !== null) return `${keeperName} · Autonomous Turn`
  if (memoryOnly) return `${keeperName} · Memory Recall`
  if (msg.toolName) return `Tool · ${msg.toolName}`
  return keeperName
}

export function deliveryBadgeLabel(state: ChatDeliveryState | undefined): string | null {
  switch (state) {
    case 'Queued':
      return '전송 대기'
    case 'Sending':
      return '전송 중'
    case 'Pending_processing':
      return '응답 대기'
    case 'Confirming_delivery':
      return '전송 확인 중'
    case 'Streaming':
      return '생성 중'
    case 'Cut_recovered':
      return '복구됨'
    case 'Failed':
      return '전송 실패'
    case 'Delivered':
    default:
      return null
  }
}

export function deliveryBadgeTone(
  state: ChatDeliveryState | undefined,
): 'ok' | 'warn' | 'bad' | 'info' | 'brass' | undefined {
  switch (state) {
    case 'Queued':
    case 'Pending_processing':
      return 'warn'
    case 'Sending':
    case 'Confirming_delivery':
      return 'info'
    case 'Streaming':
      return 'brass'
    case 'Delivered':
    case 'Cut_recovered':
      return 'ok'
    case 'Failed':
      return 'bad'
    default:
      return undefined
  }
}

export function entryDisplayAttachments(msg: ChatTranscriptEntry): readonly AttachmentRef[] {
  const fromCanonical = msg.attachments ?? []
  const fromLegacy = (msg.retainedImages ?? [])
    .map((img) => decodeAttachmentRef({ t: 'image', src: img.path, cap: img.caption }))
    .filter((ref): ref is AttachmentRef => ref !== null)
  if (fromCanonical.length === 0) return fromLegacy
  if (fromLegacy.length === 0) return fromCanonical
  return dedupeAttachments([...fromCanonical, ...fromLegacy])
}
