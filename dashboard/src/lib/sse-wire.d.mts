export type EventHandler = (event: string, data: string, id: string | null) => void

export interface SseParserOptions {
  until?: () => boolean
  onCursor?: (id: string) => void
  onRetry?: (milliseconds: number) => void
}

export function createSseParser(onEvent: EventHandler, options?: SseParserOptions): (text: string) => void
export function isSseResponse(response: Response): response is Response & { body: ReadableStream<Uint8Array> }
