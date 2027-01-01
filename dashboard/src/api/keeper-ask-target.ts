/** An Ask ID belongs to one Keeper's journal. Keep its exact spelling on the wire. */
export interface AskTarget {
  readonly keeper: string
  readonly askId: string
}

export function askTarget(ask: AskTarget): string {
  return JSON.stringify(['keeper_ask', ask.keeper, ask.askId])
}
