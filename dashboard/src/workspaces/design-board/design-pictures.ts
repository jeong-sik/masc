/** The pictures and the pages of the drafts, and the files of the releases: fetched in pieces, checked, and kept while the board is open. */

import { signal, type ReadonlySignal, type Signal } from '@preact/signals-react'
import type { Piece } from './design-answers'
import type { Line, Reply, Wanted } from './design-line'

/** What this browser made of a file. */
interface Opened {
  readonly url: string
  /** How many points a picture has from left to right. */
  readonly points?: number
  /** A page as it was written. */
  readonly text?: string
}

export type Picture =
  /** `share` is how much of the file is here, from 0 to 1. */
  | { readonly kind: 'coming'; readonly share: number }
  | { readonly kind: 'here' } & Opened
  | { readonly kind: 'failed'; readonly say: string }

/** The page that the pictures of a draft show. The worker gives it by the draft, and not to whoever has only its name. */
export interface DraftPage { readonly sha: string; readonly design: string; readonly draft: number }

export interface Shelf {
  /** The file whose bytes have this SHA-256, most often a picture. Looking at it does not fetch it: `want` does. */
  picture(sha: string): ReadonlySignal<Picture>
  /**
   * Fetches these, in this order, until the returned function is called. What was wanted last goes first, so the
   * screen on top is served before the one below it.
   */
  want(files: readonly (string | DraftPage)[]): () => void
  /** Forgets which pictures failed. Those that are wanted are fetched once more, now or as soon as somebody wants them. */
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
const WORDS = 'text/plain;charset=utf-8'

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

/** Offsets, including next, are always relative to the whole stored file. */
export function pieceAt(piece: Piece, sha: string, offset: number): Uint8Array<ArrayBuffer> | null {
  const { from, bytes, base64, next } = piece
  if (piece.sha !== sha || from !== offset) return null
  const part = bytesOf(base64)
  if (part === null || part.length === 0) return null
  const end = from + part.length
  if (next === undefined ? end !== bytes : next !== end || end >= bytes) return null
  return part
}

export async function sha256(file: Blob): Promise<string> {
  const hash = new Uint8Array(await crypto.subtle.digest('SHA-256', await file.arrayBuffer()))
  return Array.from(hash, byte => byte.toString(16).padStart(2, '0')).join('')
}

/** A picture is decoded before it is shown, so that it is there in the very next frame. The element keeps it decoded. */
async function decoded(file: Blob): Promise<Opened & { readonly element?: HTMLImageElement }> {
  const url = URL.createObjectURL(file)
  if (file.type === WORDS) return { url, text: await file.text() }
  if (!file.type.startsWith('image/')) return { url }
  const element = new Image()
  element.src = url
  try {
    await element.decode()
  } catch (error) {
    URL.revokeObjectURL(url)
    throw error
  }
  return { url, element, points: element.naturalWidth }
}

export function openShelf(line: Line, decode: (file: Blob) => Promise<Opened> = decoded): Shelf {
  const pictures = new Map<string, Signal<Picture>>()
  /** Those that are pages, by their SHA-256. */
  const pages = new Map<string, DraftPage>()
  const shown: Opened[] = []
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
    // A browser that opened a page by its address would take it for one of the dashboard's own.
    const whole = new Blob(file.parts, { type: pages.has(sha) ? WORDS : type })
    try {
      if (await sha256(whole) !== sha) { settle(sha, broken); return }
      const one = await decode(whole)
      if (closed) { URL.revokeObjectURL(one.url); return }
      shown.push(one)
      settle(sha, { kind: 'here', url: one.url, points: one.points, text: one.text })
    } catch (error) {
      console.error('[design-board] A picture could not be opened:', error)
      // Without a safe connection the browser has nothing to check the bytes with.
      const say = globalThis.isSecureContext === false ? 'HTTPS 또는 localhost에서만 열 수 있습니다.' : '그림을 열지 못했습니다.'
      settle(sha, { kind: 'failed', say })
    }
  }

  function take(sha: string, file: Coming, reply: Reply<Piece>): void {
    if (!reply.ok) { settle(sha, { kind: 'failed', say: reply.error }); return }
    const { bytes, next, type } = reply.value
    const part = pieceAt(reply.value, sha, file.got)
    if (part === null) { settle(sha, broken); return }
    const got = file.got + part.length
    file.parts.push(part)
    file.got = got
    file.whole = next === undefined
    pictureOf(sha).value = { kind: 'coming', share: got / bytes }
    if (file.whole) void open(sha, file, type)
  }

  line.fetchBetween((): Wanted | undefined => {
    for (const sha of [...wants].reverse().flat()) {
      const file = coming.get(sha)
      if (file === undefined || file.whole) continue
      const from = file.got
      const page = pages.get(sha)
      const asked = page === undefined ? { kind: 'picture', fields: { sha, from } } as const
        : { kind: 'page', fields: { design: page.design, draft: page.draft, from } } as const
      return { ...asked, take: reply => take(sha, file, reply) }
    }
    return undefined
  })

  return {
    picture: pictureOf,
    want(files) {
      const list = files.map(file => {
        if (typeof file === 'string') return file
        pages.set(file.sha, file)
        return file.sha
      })
      wants.add(list)
      for (const sha of list) if (pictureOf(sha).peek().kind === 'coming') fetch(sha)
      line.wake()
      return () => { wants.delete(list) }
    },
    retry() {
      for (const picture of pictures.values()) if (picture.peek().kind === 'failed') picture.value = { kind: 'coming', share: 0 }
      for (const sha of [...wants].flat()) fetch(sha)
      line.wake()
    },
    close() {
      closed = true
      coming.clear()
      for (const { url } of shown) URL.revokeObjectURL(url)
    },
  }
}
