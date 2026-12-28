const extensions = new Set(['wav', 'aiff', 'mp3', 'ogg', 'flac'])
const encoder = new TextEncoder()
const componentBytes = 255
const minDigits = 2
const maxTracks = 0xffff
const maxBytes = 0xffff_ffff
// Each stored member has a local header, a streaming data descriptor,
// and a central directory entry. Both headers carry the UTF-8 name.
const memberHeaders = 30 + 16 + 46
const endRecord = 22
const tooLarge = () => new Error('ZIP64가 필요한 크기입니다. 트랙 수나 구간 길이를 줄여 주세요.')

function filename(name, order, extension) {
  const prefix = order + '-', suffix = '.' + extension
  const safe = (name ?? '').normalize('NFC')
    .replace(/[\\/:*?"<>|\p{Cc}\p{Cs}\p{Zl}\p{Zp}\p{Bidi_Control}]+|\.{2,}/gu, '-')
    .replace(/^[\s.-]+/u, '')
  // encodeInto stops before an incomplete code point, including emoji.
  const room = new Uint8Array(componentBytes - prefix.length - suffix.length)
  const { read } = encoder.encodeInto(safe, room)
  const label = safe.slice(0, read).replace(/[\s.-]+$/u, '')
  return prefix + (label || '트랙') + suffix
}

function plan(tracks, extension) {
  if (!extensions.has(extension)) throw new Error('묶을 오디오 형식을 선택하세요.')
  if (!Array.isArray(tracks) || !tracks.length) throw new Error('내보낼 트랙을 하나 이상 선택하세요.')
  if (tracks.length > maxTracks) throw tooLarge()
  const digits = Math.max(minDigits, String(tracks.length).length)
  return Array.from(tracks, (track, index) => {
    const { id, name } = track ?? {}
    if (id === undefined || id === null || typeof (name ?? '') !== 'string')
      throw new Error((index + 1) + '번째 트랙의 번호와 이름을 확인하세요.')
    return { track: { id, name }, path: filename(name, String(index + 1).padStart(digits, '0'), extension) }
  })
}

// Rendering and reading may each wait for a producer that doesn't settle
// at cancellation time. A late resolution cannot start the next track.
async function whileActive(signal, run) {
  signal.throwIfAborted()
  let abort
  const stopped = new Promise((_, reject) => {
    abort = () => reject(signal.reason)
    signal.addEventListener('abort', abort, { once: true })
  })
  try {
    const work = Promise.resolve().then(() => {
      signal.throwIfAborted()
      return run()
    })
    const result = await Promise.race([work, stopped])
    signal.throwIfAborted()
    return result
  } finally {
    signal.removeEventListener('abort', abort)
  }
}

async function writeAudio(audio, entry, signal, check) {
  const reader = audio.stream().getReader()
  let size = 0
  try {
    await whileActive(signal, async () => {
      for (;;) {
        const { done, value } = await reader.read()
        check()
        if (done) break
        if (!ArrayBuffer.isView(value) || value.BYTES_PER_ELEMENT !== 1)
          throw new Error('오디오 파일을 바이트로 읽지 못했습니다.')
        size += value.byteLength
        if (size > audio.size) throw new Error('오디오가 표시된 파일 크기를 넘습니다.')
        entry.push(value)
        check()
      }
      if (size !== audio.size) throw new Error('오디오의 끝까지 읽지 못했습니다.')
      entry.push(new Uint8Array(), true)
      check()
    })
  } catch (error) {
    await reader.cancel(error)
    throw error
  } finally {
    reader.releaseLock()
  }
}

export async function renderStems({ tracks, extension, signal, progress, render, zip }) {
  signal.throwIfAborted()
  const parts = plan(tracks, extension)
  let expected = endRecord
  for (const { path } of parts) expected += memberHeaders + encoder.encode(path).length * 2
  const chunks = []
  let fault, finished = false, last = -1
  const archive = new zip.Zip((error, data, final) => {
    if (error) fault = error
    if (fault || signal.aborted) return
    if (finished || !data) {
      fault = new Error('오디오 ZIP을 마무리하지 못했습니다.')
      return
    }
    // Store encoded audio verbatim and let the browser retain immutable
    // pieces instead of allocating a second full-length audio buffer.
    if (data.length) chunks.push(new Blob([data]))
    finished = final
  })
  function check() {
    signal.throwIfAborted()
    if (fault) throw fault
  }
  function report(ratio) {
    if (ratio > last && (ratio < 1 || finished) && !signal.aborted) {
      last = ratio
      progress?.(ratio)
    }
  }
  try {
    report(0)
    for (const [index, { track, path }] of parts.entries()) {
      let rendering = true, audio
      try {
        audio = await whileActive(signal, () => render(track, index, ratio => {
          if (rendering && Number.isFinite(ratio) && ratio >= 0 && ratio < 1) report((index + ratio) / parts.length)
        }))
      } finally {
        rendering = false
      }
      check()
      if (!(audio instanceof Blob) || !Number.isSafeInteger(audio.size) || audio.size <= 0)
        throw new Error((index + 1) + '번째 트랙에서 오디오 파일을 만들지 못했습니다.')
      expected += audio.size
      if (expected > maxBytes) throw tooLarge()
      const entry = new zip.ZipPassThrough(path)
      archive.add(entry)
      check()
      await writeAudio(audio, entry, signal, check)
      check()
      if (index + 1 < parts.length) report((index + 1) / parts.length)
    }
    archive.end()
    check()
    const result = new Blob(chunks, { type: 'application/zip' })
    if (!finished || result.size !== expected) throw new Error('오디오 ZIP에 트랙을 온전히 담지 못했습니다.')
    report(1)
    check()
    return result
  } finally {
    if (!finished) archive.terminate()
    chunks.length = 0
  }
}
