/** The pictures of the drafts, and the files of the releases: fetched in pieces, checked and kept while the page is open. */

import { signal, type ReadonlySignal, type Signal } from '@preact/signals-react'
import type { Piece } from './design-answers'
import type { Line, Reply, Wanted } from './design-line'

export type Picture =
  /** `share` is how much of the file is here, from 0 to 1. */
  | { readonly kind: 'coming'; readonly share: number }
  | { readonly kind: 'here'; readonly url: string }
  | { readonly kind: 'failed'; readonly say: string }

export interface Shelf {
  /** The picture whose bytes have this SHA-256. Looking at it does not fetch it: `want` does. */
  picture(sha: string): ReadonlySignal<Picture>
  /**
   * Fetches these, in this order, until the returned function is called. What was wanted last goes first, so the
   * screen on top is served before the one below it.
   */
  want(shas: readonly string[]): () => void
  /** Fetches the wanted pictures that failed once more. */
  retry(): void
  close(): void
}

/** A picture under way. The pieces that are here stay when something more wanted goes first. */
interface Coming {
  readonly parts: Uint8Array<ArrayBuffer>[]
  got: number
  /** Nothing is left to fetch: the bytes are checked and decoded. */
  whole: boolean
}

const broken: Picture = { kind: 'failed', say: '받은 파일이 온전하지 않습니다.' }

function bytesOf(base64: string): Uint8Array<ArrayBuffer> | null {
  let text: string
  try {
    text = atob(base64)
  } catch {
    return null
  }
  const bytes = new Uint8Array(text.length)
  for (let i = 0; i < text.length; i++) bytes[i] = text.charCodeAt(i)
  return bytes
}

async function sha256(file: Blob): Promise<string> {
  const hash = new Uint8Array(await crypto.subtle.digest('SHA-256', await file.arrayBuffer()))
  return Array.from(hash, byte => byte.toString(16).padStart(2, '0')).join('')
}

/** A picture is decoded before it is shown, so that it is there in the very next frame. The element keeps it decoded. */
async function decoded(file: Blob): Promise<{ readonly url: string; readonly element?: HTMLImageElement }> {
  const url = URL.createObjectURL(file)
  if (!file.type.startsWith('image/')) return { url }
  const element = new Image()
  element.src = url
  try {
    await element.decode()
  } catch (error) {
    URL.revokeObjectURL(url)
    throw error
  }
  return { url, element }
}

export function openShelf(line: Line, decode: (file: Blob) => Promise<{ readonly url: string }> = decoded): Shelf {
  const pictures = new Map<string, Signal<Picture>>()
  const shown: { readonly url: string }[] = []
  const coming = new Map<string, Coming>()
  const wants = new Set<readonly string[]>()
  let closed = false

  function pictureOf(sha: string): Signal<Picture> {
    const had = pictures.get(sha)
    if (had !== undefined) return had
    const picture = signal<Picture>({ kind: 'coming', share: 0 })
    pictures.set(sha, picture)
    return picture
  }

  function fetch(sha: string): void {
    const picture = pictureOf(sha)
    if (coming.has(sha) || picture.peek().kind === 'here') return
    picture.value = { kind: 'coming', share: 0 }
    coming.set(sha, { parts: [], got: 0, whole: false })
  }

  function settle(sha: string, picture: Picture): void {
    coming.delete(sha)
    if (!closed) pictureOf(sha).value = picture
  }

  async function open(sha: string, file: Coming, type: string): Promise<void> {
    const whole = new Blob(file.parts, { type })
    try {
      if (await sha256(whole) !== sha) { settle(sha, broken); return }
      const one = await decode(whole)
      if (closed) { URL.revokeObjectURL(one.url); return }
      shown.push(one)
      settle(sha, { kind: 'here', url: one.url })
    } catch (error) {
      console.error('[design-board] A picture could not be opened:', error)
      // Without a safe connection the browser has nothing to check the bytes with.
      const say = globalThis.isSecureContext === false ? 'HTTPS 또는 localhost에서만 열 수 있습니다.' : '그림을 열지 못했습니다.'
      settle(sha, { kind: 'failed', say })
    }
  }

  function take(sha: string, file: Coming, reply: Reply<Piece>): void {
    if (!reply.ok) { settle(sha, { kind: 'failed', say: reply.error }); return }
    const { from, bytes, base64, next, type } = reply.value
    const part = bytesOf(base64)
    const got = file.got + (part?.length ?? 0)
    if (part === null || part.length === 0 || reply.value.sha !== sha || from !== file.got
      || (next === undefined ? got !== bytes : next !== got || got >= bytes)) { settle(sha, broken); return }
    file.parts.push(part)
    file.got = got
    file.whole = next === undefined
    pictureOf(sha).value = { kind: 'coming', share: got / bytes }
    if (file.whole) void open(sha, file, type)
  }

  line.fetchBetween((): Wanted | undefined => {
    for (const sha of [...wants].reverse().flat()) {
      const file = coming.get(sha)
      if (file !== undefined && !file.whole) return { sha, from: file.got, take: reply => take(sha, file, reply) }
    }
    return undefined
  })

  return {
    picture: pictureOf,
    want(shas) {
      const list = [...shas]
      wants.add(list)
      for (const sha of list) if (pictureOf(sha).peek().kind === 'coming') fetch(sha)
      line.wake()
      return () => { wants.delete(list) }
    },
    retry() {
      for (const sha of [...wants].flat()) if (pictureOf(sha).peek().kind === 'failed') fetch(sha)
      line.wake()
    },
    close() {
      closed = true
      coming.clear()
      for (const { url } of shown) URL.revokeObjectURL(url)
    },
  }
}
