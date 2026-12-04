import { CubaseProjectError, Reader, UnreadableLayout, archiveReader } from './cubase-archive.mjs'
import { readArrangement } from './cubase-timeline.mjs'

export { CubaseProjectError }

// How opening a project is reported to the Music Lane: an outcome and its
// reason, from whether every track was listed and everything placed on the
// tracks was read.
export function openedOutcome(project) {
  if (!project.trackListComplete) return ['partial', 'partial_tracks']
  if (!project.timelineComplete) return ['partial', 'partial_timeline']
  return ['ok', 'inspected']
}

export function inspectCubaseProject(bytes, name) {
  if (!(bytes instanceof Uint8Array)) throw new TypeError('Expected Cubase project bytes')
  const input = new Reader(bytes)
  const signature = input.text(4)
  const width = signature === 'RIF2' ? 8 : 4
  if (signature !== 'RIFF' && signature !== 'RIF2') throw new CubaseProjectError('invalid_container', 'Not a Cubase CPR container')
  const size = Number(input.number(width))
  if (input.text(4) !== 'NUND') throw new CubaseProjectError('invalid_form', 'Not a Cubase project form')
  const chunks = input.block(size)
  if (input.pos !== input.end) throw new CubaseProjectError('unreadable_layout', 'Unexpected data after Cubase project container')
  let application = null, applicationVersion = null, pending, arrangement = null
  const sections = []
  while (chunks.pos < chunks.end) {
    const id = chunks.text(4), data = chunks.block(Number(chunks.number(width)))
    if (id === 'ROOT') {
      const title = data.string(), type = data.string()
      sections.push(title)
      pending = type
    } else if (id === 'ARCH' && pending) {
      try {
        if (pending === 'PAppVersion') {
          const entry = archiveReader(data, width)(data)
          if (entry.name === 'PAppVersion') {
            application = entry.body.string()
            applicationVersion = entry.body.string()
          }
        } else if (pending === 'PArrangement') {
          // A project shows one arrangement; a second one is not merged into it.
          if (arrangement) arrangement = { ...arrangement, trackListComplete: false, timelineComplete: false }
          else arrangement = readArrangement(data, width)
        }
      } catch (error) {
        if (!(error instanceof UnreadableLayout)) throw error
      }
      pending = undefined
    } else pending = undefined
  }
  if (!arrangement) throw new CubaseProjectError('missing_arrangement', 'Missing Cubase arrangement archive')
  return { name, format: 'CPR', byteLength: bytes.byteLength, application, applicationVersion, sections, ...arrangement }
}
