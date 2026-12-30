// Requests and answers between a script's process and the browser's: one JSON
// object a line, over a Unix socket in a folder that only this user can enter.
import type { Socket } from 'node:net'
import type { Json, WireError } from './errors.ts'

/** What a method is called on. A page is named by its label, and by its target while it has none. */
export type Place =
  | { on: 'browser' }
  | { on: 'space'; space: number }
  | { on: 'page'; space: number; label?: string; targetId?: string }
  | { on: 'handle'; handle: number }
export interface Request { id: number; place: Place; method: string; args: Json[] }
export type Answer = { id: number; ok: true; value?: Json } | { id: number; ok: false; error: WireError }

export function lines(socket: Socket, heard: (line: string) => void): void {
  let rest = ''
  socket.setEncoding('utf8')
  socket.on('data', (chunk: string) => {
    const parts = (rest + chunk).split('\n')
    rest = parts.pop() ?? ''
    for (const line of parts) heard(line)
  })
}
