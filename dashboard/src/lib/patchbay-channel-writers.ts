// These are the writer standings that a channel message can carry. The
// server's outsideTextWriters also names sources such as files and web pages.
export const channelWriterLabels = {
  linked_person: '연결된 사람',
  guest: '초대받은 손님',
  stranger: '연결되지 않은 사람',
  bot: '봇',
  unknown: '글쓴이 미확인',
} as const

export type ChannelWriter = keyof typeof channelWriterLabels

export function isChannelWriter(value: string): value is ChannelWriter {
  return Object.hasOwn(channelWriterLabels, value)
}

type WriterFilter =
  | { readonly kind: 'any' }
  | { readonly kind: 'writer'; readonly writers: readonly ChannelWriter[] }
  | { readonly kind: 'unsupported' }

/** An unrecognized or empty selection must never become an unrestricted cable. */
export function parseWriterFilter(raw: string): WriterFilter {
  const value = raw.trim()
  if (value === 'any') return { kind: 'any' }
  if (!value.startsWith('writer:')) return { kind: 'unsupported' }
  const writers = value.slice('writer:'.length).split(',')
  if (!writers.every(isChannelWriter) || new Set(writers).size !== writers.length) {
    return { kind: 'unsupported' }
  }
  return { kind: 'writer', writers }
}

export function writerFilterLabel(raw: string): string {
  const filter = parseWriterFilter(raw)
  if (filter.kind === 'any') return '모든 작성자'
  if (filter.kind === 'unsupported') return raw
  return filter.writers.map((writer) => channelWriterLabels[writer]).join(' 또는 ')
}
