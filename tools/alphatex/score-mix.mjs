// One Studio extension in a GP copy. Leave third-party GPIF parameters and
// the source document alone. The player and the encoder consume these rows.
export const mixPath = 'Content/MascStudioMix.json'
export const controllers = { volume: 7, pan: 10 }
const maxValue = 127
export const channelValue = value => Math.min(maxValue, Math.max(0, Math.round(value * 8)))
export const byTime = (a, b) => a.bar - b.bar || a.position - b.position
export const samePoint = (a, b) => a.track === b.track && a.kind === b.kind && byTime(a, b) === 0
const index = (v, length) => Number.isInteger(v) && v >= 0 && v < length

export function checkedMix(rows, tracks, bars) {
  if (!Array.isArray(rows)) throw new Error('Studio 믹스에서 변화 지점 목록을 읽지 못했습니다.')
  const ordered = rows.map(row => {
    if (!row || !index(row.track, tracks) || !index(row.bar, bars) ||
        !Number.isFinite(row.position) || row.position < 0 || row.position >= 1 ||
        typeof row.kind !== 'string' || !Object.hasOwn(controllers, row.kind) ||
        !index(row.value, maxValue + 1) || typeof row.linear !== 'boolean')
      throw new Error('믹스의 트랙과 마디, 위치, 음량 또는 좌우 값을 확인하세요.')
    const { track, kind, bar, position, value, linear } = row
    return { track, kind, bar, position, value, linear }
  }).sort((a, b) => a.track - b.track || controllers[a.kind] - controllers[b.kind] || byTime(a, b))
  for (let i = 1; i < ordered.length; i++) if (samePoint(ordered[i - 1], ordered[i]))
    throw new Error('같은 시점의 변화 지점이 겹칩니다.')
  return ordered
}

export function readMix(bytes, tracks, bars) {
  if (bytes === undefined) return []
  const raw = new TextDecoder('utf-8', { fatal: true }).decode(bytes)
  return checkedMix(JSON.parse(raw), tracks, bars)
}

export function writtenBars(score) {
  let tick = 0
  return score.masterBars.map((master, index) => {
    const end = tick + master.calculateDuration()
    if (!Number.isSafeInteger(end) || end <= tick)
      throw new Error((index + 1) + '마디의 기보 길이를 확인하세요.')
    const bar = { index, tick, end }
    tick = end
    return bar
  })
}

export const offsetIn = (bar, position) =>
  Math.min(bar.end - bar.tick - 1, Math.round((bar.end - bar.tick) * position))

export function valueAt(lane, pos) {
  const { points, bars, base } = lane
  const index = points.findLastIndex(p => byTime(p, pos) <= 0)
  if (index < 0) return base
  const previous = points[index], next = points[index + 1]
  if (!previous.linear || !next) return previous.value
  const tick = p => bars[p.bar].tick + offsetIn(bars[p.bar], p.position)
  const until = tick(next) - tick(previous)
  return previous.value + (until ? Math.trunc((next.value - previous.value) * (tick(pos) - tick(previous)) / until) : 0)
}

// Emit a value only when the controller changes. Arrive at the exact
// endpoint, even for a descending ramp shorter than the number of values.
export function stepped(points, bars) {
  return steps(points, bars, false)
}

function steps(points, bars, allowCoincident) {
  const changes = []
  let previous
  for (const p of points) {
    const row = bars[p.bar]
    const tick = row.tick + offsetIn(row, p.position)
    if (previous) {
      if (tick < previous.tick || !allowCoincident && tick === previous.tick && byTime(previous, p) !== 0)
        throw new Error((p.bar + 1) + '마디의 변화 지점이 같은 MIDI 시각에 겹칩니다.')
      if (previous.linear && tick > previous.tick) {
        const duration = tick - previous.tick
        const distance = p.value - previous.value
        const steps = Math.min(duration, Math.ceil(Math.abs(distance)))
        for (let i = 1; i < steps; i++) {
          const step = Math.ceil(duration * i / steps)
          changes.push({ tick: previous.tick + step, value: previous.value + Math.trunc(distance * step / duration) })
        }
      }
    }
    if (changes.at(-1)?.tick === tick) changes.pop()
    changes.push({ tick, value: p.value })
    previous = { ...p, tick }
  }
  return changes
}

function lowerBound(changes, tick) {
  let from = 0, to = changes.length
  while (from < to) {
    const at = Math.floor((from + to) / 2)
    if (changes[at].tick < tick) from = at + 1
    else to = at
  }
  return from
}

// An ending or a jump can bypass any number of points. Restore the value
// in force at the written destination, including partway through a fade.
export function performedSteps(changes, written, played, initial) {
  const events = []
  let value = initial, last
  for (const actual of played) {
    const bar = written[actual.index]
    let i = lowerBound(changes, bar.tick)
    if (last !== undefined && last + 1 !== actual.index && changes[i]?.tick !== bar.tick) {
      const before = changes[i - 1]?.value ?? initial
      if (before !== value) events.push({ tick: actual.tick, value: before })
      value = before
    }
    while (i < changes.length && changes[i].tick < bar.end) {
      const change = changes[i++]
      // The first performed bar can include grace time ahead of the downbeat.
      const tick = actual.end - (bar.end - change.tick)
      if (tick < actual.tick || tick >= actual.end) throw new Error('기보와 연주의 마디 길이가 다릅니다.')
      events.push({ tick, value: change.value })
      value = change.value
    }
    last = actual.index
  }
  return events
}

export function stripAt(track, kind) {
  const info = track.playbackInfo
  return channelValue(kind === 'volume' ? info.volume : info.balance)
}

// GPIF and alphaTab use fractions of the complete time signature, even
// for a pickup. Studio's graph, mix file and interpolation use fractions
// of the music actually written. Both start at the first written tick.
export function gpifOffset(master, ratio) {
  return ratio * master.calculateDuration(false)
}

function barPosition(master, ratio) {
  return master.isAnacrusis ? gpifOffset(master, ratio) / master.calculateDuration() : ratio
}

export function gpifPosition(master, position) {
  // Keep invalid editor input out of range even when the pickup is short.
  if (!Number.isFinite(position) || position < 0 || position >= 1) return NaN
  return master.isAnacrusis ? position * master.calculateDuration() / master.calculateDuration(false) : position
}

export function fromGpifPoints(score, points) {
  return points.map(p => {
    const position = barPosition(score.masterBars[p.bar], p.position)
    if (!Number.isFinite(position) || position < 0 || position >= 1)
      throw new Error((p.bar + 1) + '마디의 변화 지점이 기보 길이를 벗어납니다.')
    return { ...p, position }
  })
}

export function tempoPoints(score) {
  return score.masterBars.flatMap((master, bar) => master.tempoAutomations.map(p => ({
    bar, position: barPosition(master, p.ratioPosition), value: p.value, linear: p.isLinear,
  }))).sort(byTime)
}

// Imported tempo marks can occur after the nominal end of a cadenza.
// Interpolate up to the first mark before replacing its instant with the
// last audible tempo. Leave score markings intact and editing strict.
export function tempoSteps(points, bars) {
  return steps(points, bars, true)
}

// GPIF changes are all attached to the first beat by alphaTab.
// Other importers attach an event to its own beat. Keep the latter's
// playback start so its swing and grace notes retain their original timing.
export function cueOffset(beat, automation) {
  if (beat.index !== 0 || automation.ratioPosition === 0) return beat.playbackStart
  const master = beat.voice.bar.masterBar, length = master.calculateDuration()
  const offset = gpifOffset(master, automation.ratioPosition)
  if (offset < 0 && beat.graceType && beat.playbackStart < 0) return beat.playbackStart
  if (!Number.isFinite(offset) || offset < 0 || offset >= length || automation.ratioPosition >= 1)
    throw new Error('악기 변경 위치가 마디 밖에 있습니다.')
  return Math.min(length - 1, Math.round(offset))
}

export function mixLanes(rows, bars) {
  const lanes = new Map()
  for (const p of rows) {
    let group = lanes.get(p.track)
    if (!group) lanes.set(p.track, group = { volume: [], pan: [] })
    group[p.kind].push(p)
  }
  for (const group of lanes.values()) {
    for (const kind of Object.keys(controllers)) group[kind] = stepped(group[kind], bars)
  }
  return lanes
}
