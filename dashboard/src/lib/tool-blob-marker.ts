/**
 * Blob marker parser for tool outputs externalized via Tool_blob_store.
 *
 * Produced by `lib/tool_bridge.ml::maybe_externalize` when a tool output
 * exceeds the threshold. The OCaml encoder uses:
 *
 *   [masc:blob sha256=... bytes=... mime=... [answer_sha256=...] preview=...]
 * The optional answer digest identifies semantic output; sha256 still locates
 * the full-output artifact.
 *
 * The preview is written in quotes. A valid UTF-8 sequence stands as it is,
 * so Korean text reads in the marker itself. A quote, a backslash, a control
 * byte and a byte outside any sequence are escaped (`\"`, `\\`, `\DDD`), so
 * a marker is ASCII or valid UTF-8 whatever the preview holds.
 * We decode by anchoring on the field separators rather than parsing the
 * full OCaml literal grammar: the preview may hold a `]`, and the match ends
 * at the `"]` that closes the whole marker.
 */

const MARKER_PREFIX = '[masc:blob '

export interface ToolBlobMarker {
  sha256: string
  bytes: number
  mime: string
  preview: string
  answerSha256?: string
}

const MARKER_RE =
  /^\[masc:blob sha256=([0-9a-fA-F]{64}) bytes=(\d+) mime=(\S+)(?: answer_sha256=([0-9a-fA-F]{64}))? preview="((?:[^"\\]|\\.)*)"\]$/

/**
 * Strict check: the WHOLE string is a marker. Returns null when it isn't.
 * Used by render code that needs to switch UI between inline and lazy modes.
 */
export function parseToolBlobMarker(text: string): ToolBlobMarker | null {
  if (!text.startsWith(MARKER_PREFIX)) return null
  const m = text.match(MARKER_RE)
  if (!m) return null
  const [, sha, bytes, mime, answerSha256, preview] = m
  if (sha === undefined || bytes === undefined || mime === undefined || preview === undefined) {
    return null
  }
  return {
    sha256: sha.toLowerCase(),
    bytes: Number(bytes),
    mime,
    preview: unescapeOcamlString(preview),
    ...(answerSha256 === undefined ? {} : { answerSha256: answerSha256.toLowerCase() }),
  }
}

/** Cheap precheck — useful in hot loops before allocating regex captures. */
export function isToolBlobMarker(text: string): boolean {
  return text.startsWith(MARKER_PREFIX) && text.endsWith(']')
}

/**
 * Reverse of the marker's quoting. Text that stands as it is passes through.
 * The writer now escapes a quote, a backslash and a control or stray byte as
 * `\"`, `\\` or a three-digit decimal `\DDD`. In a marker written before
 * 2026-12-19 a UTF-8 preview (Korean text, the em-dash in
 * `failure_class=<class> — <guidance>`) arrived one byte at a time, because
 * `%S` escaped every byte outside printable ASCII. Collect bytes and decode
 * once; the older escapes `\' \n \t \r \b` and `\xHH` are still read.
 */
function unescapeOcamlString(raw: string): string {
  const encoder = new TextEncoder()
  const bytes: number[] = []
  const pushText = (text: string): void => {
    for (const byte of encoder.encode(text)) bytes.push(byte)
  }
  let i = 0
  while (i < raw.length) {
    const slash = raw.indexOf('\\', i)
    if (slash === -1) {
      pushText(raw.slice(i))
      break
    }
    if (slash > i) pushText(raw.slice(i, slash))
    const next = raw[slash + 1]
    if (next === undefined) break // dangling backslash: nothing to decode
    const decimal = raw.slice(slash + 1, slash + 4)
    if (/^[0-9]{3}$/.test(decimal)) {
      bytes.push(Number(decimal) & 0xff)
      i = slash + 4
      continue
    }
    const hex = raw.slice(slash + 2, slash + 4)
    if (next === 'x' && /^[0-9a-fA-F]{2}$/.test(hex)) {
      bytes.push(parseInt(hex, 16))
      i = slash + 4
      continue
    }
    i = slash + 2
    switch (next) {
      case '\\': bytes.push(0x5c); break
      case '"': bytes.push(0x22); break
      case 'n': bytes.push(0x0a); break
      case 't': bytes.push(0x09); break
      case 'r': bytes.push(0x0d); break
      case 'b': bytes.push(0x08); break
      default: pushText(next) // unknown escape: keep the char
    }
  }
  return new TextDecoder().decode(Uint8Array.from(bytes))
}
