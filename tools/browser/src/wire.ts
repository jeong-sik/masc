// What goes between a script's process and the browser's: one JSON object a
// line, over a Unix socket in a folder that only this user can enter.
import type { Socket } from 'node:net'
import type { Code, Json, WireError } from './errors.ts'
import type { Message } from './protocol.ts'

/**
 * A script asks this process for something, or speaks to the browser. An update
 * reaches a browser that runs by `stepAside` and `quit`, so these two keep their form.
 */
export type Asked = { id: number; method: string; args: Json[] } | { cdp: Message }
/** An answer, what the browser said, or why a message did not go to the browser. */
export type Told = { id: number; ok: true; value?: Json } | { id: number; ok: false; error: WireError } | { cdp: Message } | { refused: { message: string; code: Code } }

export function lines(socket: Socket, heard: (line: string) => void): void {
  let rest: string[] = []
  socket.setEncoding('utf8')
  socket.on('data', (chunk: string) => {
    const parts = chunk.split('\n'), last = parts.pop() ?? ''
    for (const part of parts) { heard(rest.length === 0 ? part : rest.join('') + part); rest = [] }
    if (last !== '') rest.push(last)
  })
}
