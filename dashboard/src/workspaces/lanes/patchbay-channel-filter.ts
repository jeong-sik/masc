// A cable from `out.owner_mention` says which channels it takes posts from. The server reads the same words
// (`Patchbay_toml.parse_filter`) and saves no such cable without them.
export const CHANNEL_FILTER_PREFIX = 'channel:'
export const EVERY_CHANNEL = `${CHANNEL_FILTER_PREFIX}any`
const CHANNEL_ID = /^[CG][A-Z0-9]+$/

type ChannelFilter =
  | { readonly kind: 'every' }
  | { readonly kind: 'these'; readonly channels: readonly string[] }
  | { readonly kind: 'unreadable' }

export function isChannelFilter(raw: string): boolean {
  return raw.trim().startsWith(CHANNEL_FILTER_PREFIX)
}

export function parseChannelFilter(raw: string): ChannelFilter {
  const value = raw.trim()
  if (value === EVERY_CHANNEL) return { kind: 'every' }
  if (!isChannelFilter(value)) return { kind: 'unreadable' }
  const channels = value.slice(CHANNEL_FILTER_PREFIX.length).split(',')
  if (!channels.every((id) => CHANNEL_ID.test(id)) || new Set(channels).size !== channels.length) {
    return { kind: 'unreadable' }
  }
  return { kind: 'these', channels }
}

export function channelFilterLabel(raw: string): string {
  const filter = parseChannelFilter(raw)
  switch (filter.kind) {
    case 'every':
      return '모든 채널'
    case 'these':
      return `채널 ${filter.channels.join(', ')}`
    case 'unreadable':
      return raw
  }
}
