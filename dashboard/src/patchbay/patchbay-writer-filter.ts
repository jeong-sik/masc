import { channelWriterLabels, isChannelWriter, type ChannelWriter } from '../lib/patchbay-channel-writers'
import {
  CHANNEL_FILTER_PREFIX, channelFilterLabel, parseChannelFilter, type ChannelNames,
} from './patchbay-channel-filter'

type WriterFilter =
  | { readonly kind: 'any' }
  | { readonly kind: 'writer'; readonly writers: readonly ChannelWriter[] }
  | { readonly kind: 'unsupported' }

/** An unrecognized or empty selection must never become an unrestricted cable. */
function parseSelection(raw: string): WriterFilter {
  const value = raw.trim()
  if (value === 'any') return { kind: 'any' }
  if (!value.startsWith('writer:')) return { kind: 'unsupported' }
  const writers = value.slice('writer:'.length).split(',')
  if (!writers.every(isChannelWriter) || new Set(writers).size !== writers.length) {
    return { kind: 'unsupported' }
  }
  return { kind: 'writer', writers }
}

// Patchbay_slack_mentions. Keep unfinished edits on the cable, including
// an empty selection. A draft can be inspected and corrected before save.
const MENTIONS = ';slack_mention:'

export interface SlackMentionList {
  readonly channelFilter: string
  readonly members: string
}

export function writerDraft(raw: string) {
  const [selection = '', ...parts] = raw.trim().split(MENTIONS)
  const filter = parseSelection(selection)
  if (parts.length === 0) return { selection, filter, mentions: null, error: null }
  const [ids = '', members = '', ...extra] = parts.join(MENTIONS).split(':')
  const mentions = { channelFilter: CHANNEL_FILTER_PREFIX + ids, members }
  const users = members.split(',')
  const error = parts.length > 1 || extra.length > 0
    ? 'Slack 멘션 허용 목록 형식을 확인하세요.'
    : filter.kind === 'unsupported' || (filter.kind === 'writer' && !filter.writers.includes('guest'))
      ? '작성자 조건에 손님을 포함하세요.'
      : parseChannelFilter(mentions.channelFilter).kind !== 'these'
        ? '멘션을 받을 Slack 채널을 한 개 이상 고르세요.'
        : !users.every((id) => /^[UW][A-Z0-9]+$/.test(id)) || new Set(users).size !== users.length
          ? 'U 또는 W로 시작하는 Slack 멤버 ID를 중복 없이 입력하세요.'
          : null
  return { selection, filter, mentions, error }
}

export function joinWriterFilter(selection: string, mentions: SlackMentionList | null): string {
  if (mentions === null) return selection
  return selection + MENTIONS + mentions.channelFilter.slice(CHANNEL_FILTER_PREFIX.length) + ':' + mentions.members
}

export function parseWriterFilter(raw: string): WriterFilter {
  const { filter, error } = writerDraft(raw)
  return error === null ? filter : { kind: 'unsupported' }
}

export function writerFilterLabel(raw: string, names?: ChannelNames): string {
  const { filter, mentions, error } = writerDraft(raw)
  if (error) return error
  if (filter.kind === 'unsupported') return raw
  const label = filter.kind === 'any' ? '모든 작성자'
    : filter.writers.map((writer) => channelWriterLabels[writer]).join(' 또는 ')
  return mentions === null ? label
    : `${label} · Slack 직접 멘션 · ${channelFilterLabel(mentions.channelFilter, names)} · 멤버 ${mentions.members.split(',').length}명`
}
