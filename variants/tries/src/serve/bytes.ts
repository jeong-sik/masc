// The two folders of bytes. The add-on writes what was said into `kept`, and
// this program what it made of it into `drawn`. A question names both alike.
import type { Sha } from '../protocol.ts'
import { openStore } from '../store.ts'
import { refuse } from './refused.ts'

export interface Bytes {
  /** `what` tells whoever asked which of the things that they named is not there. */
  find(name: Sha, what: string): Promise<Buffer>
  put(data: Buffer | string): Promise<Sha>
}

export function openBytes(kept: string, drawn: string): Bytes {
  const theirs = openStore(kept), ours = openStore(drawn)
  return {
    find: async (name, what) => await theirs.get(name) ?? await ours.get(name) ?? refuse('bytes_differ', `the bytes of ${what} are gone or were changed: neither folder has any with the SHA-256 ${name}`),
    put: data => ours.put(data),
  }
}
