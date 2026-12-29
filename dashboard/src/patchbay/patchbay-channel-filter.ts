import { isSlackChannelId, SLACK_ID_LIMIT } from '../lib/slack-identifier'

// A cable from `out.owner_mention` says which channels it takes posts from. The server reads the same words
// (`Patchbay_toml.parse_filter`) and saves no such cable without them.
export const CHANNEL_FILTER_PREFIX = 'channel:'
export const EVERY_CHANNEL = `${CHANNEL_FILTER_PREFIX}any`
/** A cable whose channels nobody has chosen. The server refuses it, so answering everywhere is always a choice. */
export const NO_CHANNEL_YET = CHANNEL_FILTER_PREFIX

/** Keep whitespace inside an ID invalid. Pasting two IDs without a comma
 *  must never select another channel or member by concatenating them. */
export function normalizeSlackIdList(text: string): string {
  return text.split(',').map((id) => id.trim().replace(/[a-z]/g, (letter) => letter.toUpperCase())).join(',')
}

type ChannelFilter =
  | { readonly kind: 'every' }
  | { readonly kind: 'none_yet' }
  | { readonly kind: 'these'; readonly channels: readonly string[] }
  | { readonly kind: 'unreadable' }

export function isChannelFilter(raw: string): boolean {
  return raw.trim().startsWith(CHANNEL_FILTER_PREFIX)
}

export function parseChannelFilter(raw: string): ChannelFilter {
  const value = raw.trim()
  if (value === EVERY_CHANNEL) return { kind: 'every' }
  if (value === NO_CHANNEL_YET) return { kind: 'none_yet' }
  if (!isChannelFilter(value)) return { kind: 'unreadable' }
  const channels = value.slice(CHANNEL_FILTER_PREFIX.length).split(',')
  if (!channels.every(isSlackChannelId) || new Set(channels).size !== channels.length) {
    return { kind: 'unreadable' }
  }
  return { kind: 'these', channels }
}

export function channelSelectionError(raw: string, purpose: 'owner' | 'guest'): string | null {
  const { kind } = parseChannelFilter(raw)
  if (kind === 'these' || (kind === 'every' && purpose === 'owner')) return null
  if (kind === 'unreadable') {
    return `C 또는 G로 시작하는 채널 ID를 중복 없이 입력하세요. ID 하나당 최대 ${SLACK_ID_LIMIT}자입니다.`
  }
  return purpose === 'guest'
    ? '멘션을 받을 Slack 채널을 한 개 이상 고르세요.'
    : '주인을 부른 글을 받을 채널을 고르세요. 채널 ID를 적거나 「모든 채널」을 누르면 됩니다.'
}

/** What follows `channel:`, as it stands while someone types it. Empty when the cable takes every channel. */
export function typedChannels(raw: string): string {
  const value = raw.trim()
  return value === EVERY_CHANNEL || !isChannelFilter(value) ? '' : value.slice(CHANNEL_FILTER_PREFIX.length)
}

/** The channels already chosen, an id still being typed left out. */
export function chosenChannels(raw: string): ReadonlySet<string> {
  return new Set(typedChannels(raw).split(',').filter(isSlackChannelId))
}

/** The filter after a press on one channel: it is added, or taken out when it was chosen. */
export function toggleChannel(raw: string, id: string): string {
  // Preserve unedited entries, including malformed and repeated IDs, so
  // choosing one channel cannot silently drop a different one.
  const text = typedChannels(raw)
  const entries = text === '' ? [] : text.split(',')
  const next = entries.includes(id) ? entries.filter((other) => other !== id) : [...entries, id]
  return `${CHANNEL_FILTER_PREFIX}${next.join(',')}`
}

/** Channel names by id, as far as the reader may know them. */
export type ChannelNames = ReadonlyMap<string, string>

/** `#name`, or the id of a channel whose name is not known. */
export function channelText(id: string, names?: ChannelNames): string {
  const name = names?.get(id)
  return name === undefined ? id : `#${name}`
}

export function channelFilterLabel(raw: string, names?: ChannelNames): string {
  const filter = parseChannelFilter(raw)
  switch (filter.kind) {
    case 'every':
      return '모든 채널'
    case 'none_yet':
      return '채널을 고르지 않음'
    case 'these':
      return `채널 ${filter.channels.map((id) => channelText(id, names)).join(', ')}`
    case 'unreadable':
      return raw
  }
}
