/** The pictures and the pages of the drafts, and the files of the releases: fetched in pieces, checked, and kept while the board is open. */

import { signal, type ReadonlySignal, type Signal } from '@preact/signals-react'
import type { Piece } from './design-answers'
import type { Errand, Line } from './design-line'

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
  /** Nothing of it is to be asked for now: a piece is on its way, or all of them are here and are checked and decoded. */
  busy: boolean
  /** It was among several that were asked for together, and no answer came in time. */
  alone: boolean
}

const failed = (say: string): Picture => ({ kind: 'failed', say })
const broken = failed('받은 파일이 온전하지 않습니다.')
const WORDS = 'text/plain;charset=utf-8'

/** So many are asked for in one go. The worker has room for them in one answer when they are of the usual size. */
const PICTURES_AT_ONCE = 8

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
    coming.set(sha, { parts: [], got: 0, busy: false, alone: false })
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
      settle(sha, failed(globalThis.isSecureContext === false ? 'HTTPS 또는 localhost에서만 열 수 있습니다.' : '그림을 열지 못했습니다.'))
    }
  }

  function take(sha: string, file: Coming, piece: Piece): void {
    const { bytes, next, type } = piece
    const part = pieceAt(piece, sha, file.got)
    if (part === null) { settle(sha, broken); return }
    const got = file.got + part.length
    file.parts.push(part)
    file.got = got
    file.busy = next === undefined
    pictureOf(sha).value = { kind: 'coming', share: got / bytes }
    if (next === undefined) void open(sha, file, type)
  }

  /** What is wanted and not under way, the most wanted first. */
  const idle = () => [...new Set([...wants].reverse().flat())].flatMap((sha) => {
    const file = coming.get(sha)
    return file === undefined || file.busy ? [] : [{ sha, file }]
  })

  line.fetchBeside((): Errand | undefined => {
    const waiting = idle()
    const [first] = waiting
    if (first === undefined) return undefined
    const page = pages.get(first.sha)
    if (page !== undefined) {
      const { sha, file } = first
      file.busy = true
      return async (ask) => {
        const became = await ask('page', { design: page.design, draft: page.draft, from: file.got })
        if (became.kind === 'done') take(sha, file, became.value)
        else settle(sha, failed(became.say))
      }
    }
    const asked = first.file.alone ? [first]
      : waiting.filter(({ sha, file }) => !pages.has(sha) && !file.alone).slice(0, PICTURES_AT_ONCE)
    for (const { file } of asked) file.busy = true
    return async (ask) => {
      const became = await ask('pictures', { of: asked.map(({ sha, file }) => ({ sha, from: file.got })) })
      if (became.kind !== 'done') {
        // Over a slow line a large answer can come too late where a small one still comes in time. Whoever was refused
        // several of them would be refused each.
        if (became.kind === 'lost' && became.isLate && asked.length > 1) for (const { file } of asked) { file.alone = true; file.busy = false }
        else for (const { sha } of asked) settle(sha, failed(became.say))
        return
      }
      const answers = new Map(became.value.pictures.map(one => [one.sha, one]))
      for (const { sha, file } of asked) {
        const answer = answers.get(sha)
        if (answer === undefined) {
          // The answer had no room for it. The first always has, so each answer gets on with one of them at least.
          if (sha === first.sha) settle(sha, broken)
          else file.busy = false
        } else if ('say' in answer) settle(sha, failed(answer.say))
        else take(sha, file, answer)
      }
    }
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
