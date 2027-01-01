export type PlayMachine = 'dos' | 'msx'
export type RoomSpeaker = 'keeper' | 'participant'

export type RoomMessage = {
  readonly id: number
  readonly at: number
  readonly who: string
  readonly speaker: RoomSpeaker
  readonly machine: PlayMachine
  readonly text: string
}

export type RoomMember = { readonly name: string; readonly speaker: RoomSpeaker; readonly machine: PlayMachine; readonly seen_at: number }

export type RoomSnapshot = {
  readonly viewer: string
  readonly messages: readonly RoomMessage[]
  readonly members: readonly RoomMember[]
  readonly has_more: boolean
}

export type RoomSend = {
  readonly client_id: string
  readonly message_id: string
  readonly text: string
  readonly machine: PlayMachine
}

export function validRoom(snapshot: unknown): snapshot is RoomSnapshot
export function roomMessageConfirmed(snapshot: RoomSnapshot, request: RoomSend): boolean
