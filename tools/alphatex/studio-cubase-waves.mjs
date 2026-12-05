// The host reads the audio files a library Cubase project's clips name and
// keeps a waveform summary of each. It reads only those files: in the
// absolute folder Cubase saved, then in the Audio folder beside the CPR when
// the import said where the CPR was. It reads regular WAV and AIFF files that
// are not themselves links; folders on the way may be links, as a CPR may
// name any folder anyway. Neither a Keeper nor a request picks the path. A
// file kept only in iCloud Drive or another file provider is not read, as
// reading it would download it.
import { constants } from 'node:fs'
import { lstat, open } from 'node:fs/promises'
import { createHash } from 'node:crypto'
import { extname, isAbsolute, join } from 'node:path'
import { AudioFileError, audioFormat, filePeaks, matchesClipRate } from './studio-web/cubase-audio.mjs'
import { decodeSummary, encodeSummary, peaksSummary, summaryFits, SummaryError } from './studio-web/cubase-wave-summary.mjs'

const audioExtensions = new Set(['.wav', '.wave', '.aif', '.aiff'])
// Failures that mean the file is not there to read, rather than an error of
// the host: a missing file or folder, a link, no permission.
const absent = new Set(['ENOENT', 'ENOTDIR', 'ELOOP', 'EACCES', 'EPERM', 'ENAMETOOLONG'])
const invalid = message => Object.assign(new Error(message), { studioCode: 'invalid' })

// Where a clip's summary is kept in the project.
export const clipKey = clip => createHash('sha256').update(clip.folder + '\0' + clip.file).digest('hex')

// A file name that is a single name: a crafted CPR cannot walk out of the
// folder it names.
const plainName = file => file !== '' && file !== '.' && file !== '..' && !/[\\/\0]/u.test(file)

export function clipPaths(clip, cprFolder) {
  if (!plainName(clip.file) || !audioExtensions.has(extname(clip.file).toLowerCase())) return []
  return [...(isAbsolute(clip.folder) ? [join(clip.folder, clip.file)] : []), ...(cprFolder ? [join(cprFolder, 'Audio', clip.file)] : [])]
}

// A file whose data is not on this disk: a nonempty file with no blocks
// allocated. On 2,700 local clip files this matched the macOS dataless flag
// every time; Node cannot read that flag. Looked at before opening, since
// opening may start the download.
const notDownloaded = info => info.size > 0 && info.blocks === 0

// The candidates that are regular files, by lstat, which neither follows a
// link nor downloads a file.
async function regularFiles(paths) {
  const found = []
  for (const path of paths) {
    try {
      const info = await lstat(path)
      if (info.isFile()) found.push({ path, info })
    } catch (error) { if (!absent.has(error.code)) throw error }
  }
  return found
}

// The first candidate whose data is on this disk, opened without following a
// link, as a Blob-like for filePeaks; or `remote` when the only copies are
// not downloaded.
async function openAudio(paths) {
  const found = await regularFiles(paths)
  for (const { path, info } of found) {
    if (notDownloaded(info)) continue
    let handle
    try { handle = await open(path, constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK) } catch (error) {
      if (absent.has(error.code)) continue
      throw error
    }
    const stat = await handle.stat()
    if (stat.isFile() && !notDownloaded(stat)) return { handle, stat, file: slices(handle, stat.size) }
    await handle.close()
  }
  return found.length ? { remote: true } : null
}
function slices(handle, size) {
  const read = async (from, to) => {
    const bytes = new Uint8Array(Math.max(0, Math.min(to, size) - from))
    let done = 0
    while (done < bytes.length) {
      const { bytesRead } = await handle.read(bytes, done, bytes.length - done, from + done)
      if (!bytesRead) break
      done += bytesRead
    }
    return done === bytes.length ? bytes.buffer : bytes.buffer.slice(0, done)
  }
  return { size, slice: (from, to) => ({ arrayBuffer: () => read(from, to) }) }
}

const keptSummary = bytes => {
  if (!bytes) return null
  try { return decodeSummary(bytes) } catch (error) {
    if (error instanceof SummaryError) return null
    throw error
  }
}

// The summary of a clip's file: the kept one while the file on the host has
// the size and time it was made from, or when the host has no copy of the
// file on this disk (it may have come from a picked folder); else one made
// now, or with `make` false, `pending`. `made` says whether it is new and
// should be kept.
export async function clipWaves(clip, cprFolder, kept, { make = true } = {}) {
  const summary = keptSummary(kept)
  const keptOr = status => !summary ? { status }
    : matchesClipRate(summary.rate, clip.seconds_per_sample) ? { status: 'ready', bytes: kept, made: false } : { status: 'rate' }
  const found = await openAudio(clipPaths(clip, cprFolder))
  if (!found || found.remote) return keptOr(found ? 'remote' : 'missing')
  try {
    const { size, mtimeMs } = found.stat
    if (summary && summary.file.bytes === size && summary.file.modified === mtimeMs) return keptOr('missing')
    if (!make) return { status: 'pending' }
    let peaks
    try {
      // A length too long to summarize is refused before anything is read.
      if (!summaryFits((await audioFormat(found.file)).frames)) return { status: 'unreadable' }
      peaks = await filePeaks(found.file)
    } catch (error) {
      if (error instanceof AudioFileError) return { status: 'unreadable' }
      throw error
    }
    if (!matchesClipRate(peaks.rate, clip.seconds_per_sample)) return { status: 'rate' }
    return { status: 'ready', bytes: Buffer.from(encodeSummary(peaksSummary(peaks), { bytes: size, modified: mtimeMs })), made: true }
  } finally { await found.handle.close() }
}

// A summary Studio made from a picked folder, kept only for the file this
// project names: at its clip's rate, and of the size the host knows for that
// file, from its copy here (lstat knows it for a file not downloaded) or from
// the summary kept. A same-named file of another song is refused.
export async function pickedWaves(clip, cprFolder, bytes, kept) {
  let summary
  try { summary = decodeSummary(bytes) } catch (error) {
    if (error instanceof SummaryError) throw invalid(error.message)
    throw error
  }
  if (!matchesClipRate(summary.rate, clip.seconds_per_sample)) throw invalid('The waveform summary is not at the rate of its clip')
  const [here] = await regularFiles(clipPaths(clip, cprFolder))
  const size = here?.info.size ?? keptSummary(kept)?.file.bytes
  if (size !== undefined && size !== summary.file.bytes) throw invalid('The picked file is not the file this project names')
}
