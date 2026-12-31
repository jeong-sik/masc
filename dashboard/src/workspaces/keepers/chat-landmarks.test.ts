import { describe, expect, it } from 'vitest'
import { PICTURE_IDS, type PictureId } from '../../lib/picture-names'
import {
  DEFAULT_CHAT_BLOCK_PREFS, groupTranscriptEntries, parseChatMessageBlocks, shouldRenderChatEntry,
  type ChatBlockPrefs,
} from './chat-blocks'
import { chatLandmark, type VisibleChat } from './chat-landmarks'
import type { ChatTranscriptEntry } from './types'

type Row = Partial<ChatTranscriptEntry>
const same = '전달 실패 · 방송 · 도구 실행 · 메모리 · Operator'

function visible(rows: readonly Row[], prefs: ChatBlockPrefs = DEFAULT_CHAT_BLOCK_PREFS): VisibleChat {
  const entries = rows.map((row, index) => {
    const msg: ChatTranscriptEntry = { id: String(index), role: 'assistant', content: same, ts: 1_800_000_000, ...row }
    return { msg, blocks: parseChatMessageBlocks(msg) }
  }).filter(({ msg, blocks }) => shouldRenderChatEntry(msg, blocks, prefs))
  return {
    items: groupTranscriptEntries(entries), prefs, canReadPrivate: false,
    activeTurn: null, failedCard: false, hasQueue: false,
  }
}

describe('destinations within the visible conversation', () => {
  it('keeps an empty window empty and never derives a destination from the display text', () => {
    const chat = visible([{ role: 'user', speakerLabel: 'Operator' }])
    for (const id of PICTURE_IDS) expect(chatLandmark(id, visible([])).target).toBeUndefined()
    for (const id of ['glass', 'lodge', 'news', 'metro', 'najeon', 'city', 'btop', 'stitch'] as const) {
      expect(chatLandmark(id, chat).target).toBeUndefined()
    }
  })

  it('navigates by typed authority, transport, channel and delivery outcome with identical content and timestamps', () => {
    const chat = visible([
      { role: 'user', speakerAuthority: 'owner' },
      { role: 'user', surface: { kind: 'broadcast' }, mentions: ['keeper'] },
      { role: 'user', speakerAuthority: 'external', surface: { kind: 'webhook', source: null } },
      { deliveryState: 'Failed' },
      { deliveryState: 'Delivered' },
      { deliveryState: 'Streaming' },
    ])
    const targets: readonly [PictureId, number][] = [
      ['glass', 0], ['news', 1], ['metro', 2], ['lodge', 3], ['ink', 4], ['dusk', 5], ['quiet', 5], ['cloud', 5], ['carbon', 5],
    ]
    for (const [id, index] of targets) {
      expect(chat.items[index]).toBeDefined()
      expect(chatLandmark(id, chat).target).toBe(chat.items[index])
    }
    expect(chatLandmark('lodge', visible([{ stoppedTurn: true }])).target).toBeUndefined()
    expect(chatLandmark('cult', { ...chat, activeTurn: 'live-card' }).target).toBe('live-card')
    expect(chatLandmark('cult', { ...chat, activeTurn: 'progress' }).target).toBe(chat.items[5])
    expect(chatLandmark('cult', { ...visible([]), activeTurn: 'progress' }).target).toBe('progress')
    expect(chatLandmark('lodge', { ...chat, failedCard: true }).target).toBe('live-card')
    expect(chatLandmark('machine', { ...chat, hasQueue: true }).target).toBe('queue')
  })

  it('targets the actual tool group while ignoring a pasted example and hidden tools', () => {
    const content = JSON.stringify({ tool_name: 'Read', args: { path: 'file' } })
    expect(chatLandmark('btop', visible([{ content }])).target).toBeUndefined()
    const calls: Row[] = [{ role: 'tool', toolName: 'Read', content }, { role: 'tool', toolName: 'Write' }]
    const chat = visible(calls)
    expect(chat.items[0]?.kind).toBe('tool_group')
    expect(chatLandmark('btop', chat).target).toBe(chat.items[0])
    expect(chatLandmark('btop', visible(calls, { ...chat.prefs, tools: 'hidden' })).target).toBeUndefined()
  })

  it('uses only attachments actually available for the message', () => {
    const chat = visible([{ attachments: [{
      id: 'x', attachment_id: 'x', sha256: '', url: '/example', mime_type: 'image/png', bytes: 10, kind: 'image',
    }] }, { attachments: [] }])
    expect(chatLandmark('stitch', chat).target).toBe(chat.items[0])
  })

  it('cannot reveal hidden history, internal cards or private reply evidence', () => {
    const rows: Row[] = [
      { memoryItems: ['a memory'] }, { kind: 'autonomous', autonomousTurn: true },
      { role: 'user', surface: { kind: 'broadcast' }, mentions: [] }, { deliveryState: 'Delivered' },
    ]
    const hidden = visible(rows)
    const shown = visible(rows, { ...hidden.prefs, internal: 'shown', broadcast: 'shown' })
    for (const id of ['news', 'najeon', 'city'] as const) {
      expect(chatLandmark(id, hidden).target).toBeUndefined()
      expect(chatLandmark(id, shown).target).toBeDefined()
    }
    expect(chatLandmark('samguk', shown).target).toBeUndefined()
    expect(chatLandmark('samguk', { ...shown, canReadPrivate: true }).target).toBe(shown.items.at(-1))
  })
})
