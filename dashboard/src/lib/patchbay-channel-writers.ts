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
