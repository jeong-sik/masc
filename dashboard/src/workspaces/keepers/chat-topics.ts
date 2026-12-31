import type { PictureId } from '../../lib/picture-names'

/** The same picture asks for the same subject in each kind of conversation.
 * Each source can only link to the subjects its own protocol reports. */
export const chatTopics = {
  glass: 'ownerInput', cult: 'runningTurn', btop: 'tools', machine: 'queue', ink: 'answer',
  news: 'broadcast', metro: 'external', stitch: 'attachment', najeon: 'memory',
  city: 'autonomous', samguk: 'evidence', lodge: 'interruption',
  quiet: 'utterance', dusk: 'pending', cloud: 'utterance', carbon: 'utterance',
} as const satisfies Readonly<Record<PictureId, string>>

export type ChatTopic = typeof chatTopics[PictureId]
