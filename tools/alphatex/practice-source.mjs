import { practiceUnsigned, validatePracticeMetadata } from './capture-time.mjs'
import { exactSeconds } from './exact-time.mjs'
import { validateSound } from './project-sound.mjs'
import { validateUmpEdits } from './ump-source.mjs'

export const practicePartNames = Object.freeze({ receipt: 'take.json', context: 'context.json', arm: 'armed.json', events: 'events.jsonl' })
export { practiceUnsigned, validatePracticeMetadata }
export function practiceRange(asset) {
  const meta = validatePracticeMetadata(asset.metadata), render = meta.renderClock
  const anchor = practiceUnsigned(render.anchor.hostTime), first = meta.midiTime.first === null ? anchor : practiceUnsigned(meta.midiTime.first)
  const origin = first < anchor ? first : anchor, frames = practiceUnsigned(meta.renderedFrames) - practiceUnsigned(render.anchor.frame)
  const n = frames * 1_000_000_000n * BigInt(render.clock.denom), d = BigInt(render.sampleRate) * BigInt(render.clock.numer)
  const renderEnd = anchor + (n + d - 1n) / d
  const midiEnd = meta.midiTime.last === null ? anchor : practiceUnsigned(meta.midiTime.last) + 1n
  let originBound = origin, after = renderEnd > midiEnd ? renderEnd : midiEnd
  for (const edit of asset.ump?.timing ?? []) {
    const tick = practiceUnsigned(edit.hostTime)
    if (tick < originBound) originBound = tick
    if (tick + 1n > after) after = tick + 1n
  }
  for (const entry of asset.ump?.inserted ?? []) {
    const tick = practiceUnsigned(entry.hostTime)
    if (tick < originBound) originBound = tick
    if (tick + 1n > after) after = tick + 1n
  }
  return { origin: String(originBound), extent: String(after - originBound) }
}
export function practiceRegionTime(asset, { offset, extent, sourceDivisor }) {
  const range = practiceRange(asset), clock = asset.metadata.renderClock.clock
  // Native region spans use UInt128; absolute packet timestamps stay UInt64.
  const start = practiceUnsigned(offset, (1n << 128n) - 1n), length = practiceUnsigned(extent, (1n << 128n) - 1n)
  const subdivision = sourceDivisor === undefined ? 1n : practiceUnsigned(sourceDivisor, (1n << 128n) - 1n)
  if (!subdivision || !length || start + length > BigInt(range.extent) * subdivision) throw new Error('Practice region exceeds its source host-clock span')
  const denominator = BigInt(clock.denom) * subdivision
  const sourceStartSeconds = exactSeconds(start * BigInt(clock.numer), denominator)
  const sourceEndSeconds = exactSeconds((start + length) * BigInt(clock.numer), denominator)
  const durationSeconds = exactSeconds(length * BigInt(clock.numer), denominator)
  if (sourceEndSeconds <= sourceStartSeconds || durationSeconds <= 0) throw new Error('Practice region time is not representable')
  return { sourceStartSeconds, sourceEndSeconds, durationSeconds,
    sourceClock: { origin: range.origin, offset, extent, numer: clock.numer, denom: clock.denom,
      ...(sourceDivisor === undefined ? {} : { sourceDivisor }) }, audio: null }
}
export function validatePracticeSource(asset) {
  if (asset?.kind !== 'practice' || !asset.parts || Object.keys(asset.parts).length !== Object.keys(practicePartNames).length) throw new Error('Invalid practice source parts')
  if (asset.sound !== undefined) {
    validateSound(asset.sound)
    if (asset.sound.kind !== 'soundfont' || asset.sound.engine?.kind !== 'fluidsynth') throw new Error('Choose a bound FluidSynth sound for the practice audition override')
  }
  for (const role of Object.keys(practicePartNames)) {
    const part = asset.parts[role]
    if (typeof part?.sha256 !== 'string' || !/^[a-f0-9]{64}$/.test(part.sha256)
        || part.file !== `assets/${part.sha256}.practice`) throw new Error('Invalid practice source identity/path')
  }
  practiceRange(asset)
  if (asset.metadata.packets === '0') throw new Error('Practice source contains no MIDI packets to arrange')
  if (asset.ump !== undefined) {
    validateUmpEdits(asset.ump, asset.parts.events.sha256)
    for (const entry of asset.ump.inserted ?? []) {
      if (entry.source !== asset.metadata.input.source.id) {
        throw new Error('Inserted practice UMP message must keep the recorded input source ID')
      }
    }
  }
  return asset
}
