import { channelWriterLabels, isChannelWriter, type ChannelWriter } from '../lib/patchbay-channel-writers'
import { isSlackMemberId, SLACK_ID_LIMIT } from '../lib/slack-identifier'
import {
  CHANNEL_FILTER_PREFIX, channelFilterLabel, channelSelectionError, type ChannelNames,
} from './patchbay-channel-filter'

type WriterFilter =
  | { readonly kind: 'any' }
  | { readonly kind: 'writer'; readonly writers: readonly ChannelWriter[] }
  | { readonly kind: 'unsupported' }

/** A newer server can send conditions this editor cannot classify. */
export function selectsGuests(filter: WriterFilter): boolean | null {
  switch (filter.kind) {
    case 'any': return true
    case 'writer': return filter.writers.includes('guest')
    case 'unsupported': return null
  }
}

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

// Colons separate the two lists. Keep a malformed paste in its own
// field while editing. Neither ':' nor '%' can pass ID validation.
const draftField = (text: string) => text.replaceAll('%', '%25').replaceAll(':', '%3A')
const fieldText = (text: string) => text.replaceAll('%3A', ':').replaceAll('%25', '%')

export interface SlackMentionList {
  readonly channelFilter: string
  readonly members: string
}

export function writerDraft(raw: string) {
  const [selection = '', ...parts] = raw.trim().split(MENTIONS)
  const filter = parseSelection(selection)
  if (parts.length === 0) return { selection, filter, mentions: null, error: null, invalidMembers: false }
  const [ids = '', memberIds = '', ...extra] = parts.join(MENTIONS).split(':')
  const members = fieldText(memberIds)
  const mentions = { channelFilter: CHANNEL_FILTER_PREFIX + fieldText(ids), members }
  const users = members.split(',')
  const invalidMembers = !users.every(isSlackMemberId) || new Set(users).size !== users.length
  const memberError = invalidMembers
    ? `U 또는 W로 시작하는 Slack 멤버 ID를 중복 없이 입력하세요. ID 하나당 최대 ${SLACK_ID_LIMIT}자입니다.`
    : null
  const error = parts.length > 1 || extra.length > 0
    ? 'Slack 멘션 허용 목록 형식을 확인하세요.'
    : selectsGuests(filter) !== true
      ? '작성자 조건에 손님을 포함하세요.'
      : channelSelectionError(mentions.channelFilter, 'guest') ?? memberError
  return { selection, filter, mentions, error, invalidMembers }
}

export function joinWriterFilter(selection: string, mentions: SlackMentionList | null): string {
  if (mentions === null) return selection
  const channels = mentions.channelFilter.slice(CHANNEL_FILTER_PREFIX.length)
  return selection + MENTIONS + draftField(channels) + ':' + draftField(mentions.members)
}

/** As in Patchbay_toml.parse_filter, only a writer selection including
 * guests can declare a mention list. Keep its authority requirement while
 * the user corrects incomplete channel or member inputs. */
export function declaresGuestList(raw: string): boolean {
  const { filter, mentions } = writerDraft(raw)
  return mentions !== null && selectsGuests(filter) === true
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
