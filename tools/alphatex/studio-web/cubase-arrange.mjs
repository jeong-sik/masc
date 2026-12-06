// Draws a Cubase arrangement the way Cubase's project window lays it out: a
// ruler in bars, one row per track with folder contents indented, and every
// event as a box at its place in time. Only the visible part of the lanes is
// painted; scrolling repaints the canvas, which stays in the viewport.
import { barTicks, secondsAtTick, tickAtSeconds, ticksPerQuarter } from './cubase-timeline.mjs'
import { trackColor } from './piano-roll.mjs'
import { AudioFileError, filePeaks, indexFiles, matchClipFile, matchesClipRate, peakBetween } from './cubase-audio.mjs'
import { decodeSummary, encodeSummary, peaksSummary, summaryPeaks } from './cubase-wave-summary.mjs'
import { noteName, pitchRange } from './cubase-midi.mjs'
import { curveAt, eventGain, stacked } from './cubase-event-details.mjs'

const RULER = 28
const ROW = 46
const SLIM = 26
const slimKinds = new Set(['Folder', 'Time signature', 'Marker', 'Chord'])
const sixteenth = ticksPerQuarter / 4
// Leave room after the last event, as Cubase does past the project's end.
const tailBars = 4
const minimumLabelGap = 44
// Bars narrower than this keep a line only where the ruler numbers them.
const minimumBarLine = 8
const maxPixelsPerTick = 2
// Browsers stop sizing an element somewhere past 3e7 px; the scrolled extent
// stays well under that, so a very long song zooms in less far.
const maxExtent = 1e7

// Bars and beats counted from 1, under the signature changes. Without a
// readable signature track the ruler counts quarter notes instead of bars.
export function barGrid(signatures) {
  const changes = []
  for (const s of signatures ?? [{ tick: 0, numerator: 1, denominator: 4 }]) {
    const before = changes.at(-1)
    const bar = before ? before.bar + (s.tick - before.tick) / before.length : 0
    changes.push({ ...s, bar, length: barTicks(s), beat: ticksPerQuarter * 4 / s.denominator })
  }
  const at = tick => {
    let i = 0
    while (i + 1 < changes.length && changes[i + 1].tick <= tick) i++
    return changes[i]
  }
  return {
    counted: signatures ? 'bars' : 'beats',
    position(tick) {
      const c = at(tick), into = tick - c.tick
      const bars = Math.floor(into / c.length), within = into - bars * c.length
      return { bar: c.bar + bars + 1, beat: Math.floor(within / c.beat) + 1,
        sixteenth: Math.floor((within % c.beat) / sixteenth) + 1 }
    },
    // The bar lines to draw between two ticks at a scale in pixels per tick.
    // Under each signature the ruler numbers every bar, or every 2nd, 4th and
    // so on, so that numbers stay apart; bars too narrow for a line of their
    // own are skipped between numbers. The count is bounded by the pixels.
    marks(from, to, scale) {
      const out = []
      for (let i = 0; i < changes.length; i++) {
        const c = changes[i], end = Math.min(to, changes[i + 1]?.tick ?? Infinity)
        if (end <= from || c.tick >= to) continue
        const width = c.length * scale
        let every = 1
        while (width * every < minimumLabelGap) every *= 2
        const step = width >= minimumBarLine ? 1 : every
        // Bars are counted from the song's first bar, so numbering keeps its
        // rhythm across signatures.
        let n = Math.max(0, Math.floor((from - c.tick) / c.length))
        n -= (c.bar + n) % step
        if (n < 0) n += step
        for (let tick = c.tick + n * c.length; tick < end; n += step, tick = c.tick + n * c.length) {
          out.push({ tick, bar: c.bar + n + 1, labelled: (c.bar + n) % every === 0 })
        }
      }
      return out
    },
    barLengthAt: tick => at(tick).length,
  }
}

// An event's span in ticks. Audio lengths count samples, so their end comes
// from the tempo map; without one the end is unknown.
export function eventSpan(event, tempo) {
  if (event.type !== 'audio') return { start: event.start, end: event.start + event.length }
  if (!tempo) return { start: event.start, end: null }
  const seconds = secondsAtTick(tempo, event.start) + event.length * event.clip.secondsPerSample
  return { start: event.start, end: tickAtSeconds(tempo, seconds) }
}

export function layoutRows(tracks, tempo) {
  let y = 0, last = 0
  const rows = tracks.map((track, index) => {
    const height = slimKinds.has(track.kind) ? SLIM : ROW
    const events = track.events.map(event => ({ event, ...eventSpan(event, tempo), next: Infinity }))
    for (const e of events) last = Math.max(last, e.end ?? e.start)
    // A label may run until the next event in its row begins. Of several
    // events at one position only the first is labelled, as their names
    // would print over each other.
    const starts = [...new Set(events.map(e => e.start))].sort((a, b) => a - b), labelled = new Set()
    const following = new Map(starts.map((start, i) => [start, starts[i + 1] ?? Infinity]))
    for (const e of events) {
      e.next = labelled.has(e.start) ? e.start : following.get(e.start)
      labelled.add(e.start)
    }
    // The order Cubase stacks them in, bottom first, and that of the events
    // inside each audio part: the one on top is drawn last and is the one
    // the pointer describes.
    const stack = stacked(events, e => e.event)
    for (const e of stack) if (e.event.type === 'audio-part') e.inner = stacked(e.event.events)
    const row = { track, index, y, height, events, stack }
    y += height
    return row
  })
  return { rows, height: y, last }
}

// A part's notes spread over at least an octave, so a few notes do not fill
// the box.
const minimumPitchSpan = 12
// A part's notes as pixel runs, per pitch, at one scale: pixels from the
// part's own zero, notes of a pitch that meet within a pixel joined into one
// run. Copies of a part share its notes and so its runs, worked out once per
// zoom; a copy then draws only the runs in its window, at most one per pitch
// for every pixel it shows.
const noteRuns = new WeakMap()
export function notesAt(notes, scale) {
  const known = noteRuns.get(notes)
  if (known?.scale === scale) return known
  const byPitch = new Map()
  for (const n of notes) {
    const a = Math.round(n.start * scale), b = Math.max(a + 1, Math.round((n.start + n.length) * scale))
    const runs = byPitch.get(n.pitch)
    if (!runs) byPitch.set(n.pitch, [a, b])
    else if (a <= runs[runs.length - 1]) runs[runs.length - 1] = Math.max(runs[runs.length - 1], b)
    else runs.push(a, b)
  }
  const found = { scale, byPitch, range: pitchRange(notes) }
  noteRuns.set(notes, found)
  return found
}
// Calls `draw(pitch, a, b)` for each run, clipped to pixels `from`..`to` of
// the part's own zero. Runs of a pitch are [start, end, start, end, ...] in
// order, so the first one in view is found by halving.
export function visibleNoteRuns(byPitch, from, to, draw) {
  if (from >= to) return
  for (const [pitch, runs] of byPitch) {
    let low = 0, high = runs.length / 2
    while (low < high) {
      const middle = (low + high) >> 1
      if (runs[middle * 2 + 1] <= from) low = middle + 1
      else high = middle
    }
    for (let i = low * 2; i < runs.length && runs[i] < to; i += 2) draw(pitch, Math.max(runs[i], from), Math.min(runs[i + 1], to))
  }
}

// The pixel columns, from 0 to `width`, on which each box shows what it
// holds. Boxes are [a, b) columns in the order they are drawn; one drawn later
// lies on top, so a column belongs to the last box over it. Returns, for each
// box, its columns as [start, end, start, end, ...]. Each column is handed out
// once, so what boxes hold costs no more than the row's pixels, however many
// of them stack.
export function shownSpans(boxes, width) {
  // free[c] leads to the first column at or after c that no box has taken.
  const free = new Int32Array(width + 1).map((_, c) => c)
  const firstFree = c => {
    let root = c
    while (free[root] !== root) root = free[root]
    while (free[c] !== root) { const up = free[c]; free[c] = root; c = up }
    return root
  }
  const spans = boxes.map(() => [])
  for (let i = boxes.length - 1; i >= 0; i--) {
    const a = Math.max(0, boxes[i].a), b = Math.min(width, boxes[i].b)
    for (let c = a < b ? firstFree(a) : b; c < b; c = firstFree(c)) {
      const start = c
      while (c < b && free[c] === c) free[c] = ++c
      spans[i].push(start, c)
    }
  }
  return spans
}

// Where a copy of a part draws its notes: `shift` puts the part's zero on the
// canvas, and `first`..`last` are the pixels of its window from that zero. A
// window narrower than a pixel still shows its notes in one.
export function partWindow({ offset, length }, origin, scale, left) {
  const first = Math.round(offset * scale)
  return { shift: Math.round(origin * scale - left), first, last: Math.max(first + 1, Math.round((offset + length) * scale)) }
}

// A loop, not Math.min(...values): a tempo map may hold more points than a
// call can take arguments.
function bpmRange(points) {
  let low = Infinity, high = -Infinity
  for (const p of points) {
    if (p.bpm < low) low = p.bpm
    if (p.bpm > high) high = p.bpm
  }
  return { low, high }
}

export function clockText(seconds) {
  const ms = Math.round(seconds * 1000)
  return Math.floor(ms / 60000) + ':' + String(Math.floor(ms / 1000) % 60).padStart(2, '0') + '.' + String(ms % 1000).padStart(3, '0')
}

// Text clipped to the room it has; too little room shows nothing.
function label(ctx, text, x, y, room) {
  if (!(room >= 14) || !text) return
  ctx.save()
  ctx.beginPath()
  // A canvas drops a rectangle of infinite width, which would clip everything.
  ctx.rect(x, y - 8, Math.min(room, ctx.canvas.width), 16)
  ctx.clip()
  ctx.fillText(text, x, y)
  ctx.restore()
}

// Cubase labels an audio event with its clip's name, or with its own name
// and the clip's in brackets once the two differ.
export function eventName(event) {
  if (event.type !== 'audio') return event.name || ''
  return event.name && event.name !== event.clip.name ? `${event.name} (${event.clip.name})` : event.clip.name
}

// Cubase draws a track that has no color of its own, and its events, in this
// grey; its DAWproject export gives it as the color of such a track.
const uncoloredTrack = '#929395'

// A track's color as Cubase draws it, from the project's event colors. Where
// those or the track's own color could not be read (null), the row keeps
// Studio's own color.
export function cubaseTrackColor(doc, track, fallback) {
  if (!doc.eventColors) return fallback
  if (track.colorIndex === undefined) return uncoloredTrack
  return doc.eventColors[track.colorIndex] ?? fallback
}

const decibels = gain => (gain > 0 ? (20 * Math.log10(gain)).toFixed(1) : '−∞') + ' dB'

export function arrangeView(host, palette) {
  host.innerHTML = `
    <div class="ms-cpr-bar"><dl data-a="facts"></dl>
      <div class="ms-cpr-audio" data-a="audio"><button type="button" data-a="pick">프로젝트 폴더에서 파형 읽기</button>
        <input type="file" data-a="folder" webkitdirectory multiple hidden><output data-a="waves" aria-live="polite"></output></div>
      <div class="ms-group" role="group" aria-label="가로 확대"><button type="button" data-a="out" aria-label="축소" title="축소">−</button>
        <button type="button" data-a="fit">전체 보기</button><button type="button" data-a="in" aria-label="확대" title="확대">+</button></div></div>
    <div class="ms-cpr-arrange"><div class="ms-cpr-corner" data-a="corner"></div><canvas data-a="ruler" aria-hidden="true"></canvas>
      <div class="ms-cpr-heads-clip"><ol class="ms-cpr-heads" data-a="heads"></ol></div>
      <canvas class="ms-cpr-paint" data-a="canvas" aria-hidden="true"></canvas>
      <div class="ms-cpr-lanes" data-a="lanes" tabindex="0" aria-label="Cubase 편곡 타임라인. 이벤트에 포인터를 올리면 아래에 위치가 나옵니다.">
        <div data-a="extent"></div></div></div>
    <output class="ms-cpr-readout" data-a="readout" aria-live="polite"></output>`
  const el = Object.fromEntries([...host.querySelectorAll('[data-a]')].map(node => [node.dataset.a, node]))
  let doc, grid, layout, end = 0, scale = 0, frame = 0
  // Peaks of each clip's file, by clip: from the summaries a library project
  // keeps and from a folder the user picks. The two readings run apart. A
  // clip shows the one that is ready, else the one still loading; the picked
  // file's finer peaks win a tie.
  let fromHost = new Map(), fromPick = new Map(), reading = null, picking = null
  const rank = { ready: 2, loading: 1 }
  const waveOf = clip => {
    const picked = fromPick.get(clip), host = fromHost.get(clip)
    if (!picked || !host) return picked ?? host
    return (rank[host.status] ?? 0) > (rank[picked.status] ?? 0) ? host : picked
  }
  // A library project's summaries, and the summaries of picked files waiting
  // to be kept, one after another.
  let kept = null, uploads = Promise.resolve(), unkept = 0
  const fileKey = clip => clip.folder + '\0' + clip.file

  function context(canvas, width, height) {
    const ratio = devicePixelRatio || 1
    canvas.width = Math.round(width * ratio)
    canvas.height = Math.round(height * ratio)
    canvas.style.width = width + 'px'
    canvas.style.height = height + 'px'
    const ctx = canvas.getContext('2d')
    if (!ctx) return null
    ctx.setTransform(ratio, 0, 0, ratio, 0, 0)
    ctx.clearRect(0, 0, width, height)
    ctx.font = '11px system-ui, sans-serif'
    ctx.textBaseline = 'middle'
    return ctx
  }

  const visibleBars = (left, width) => grid.marks(left / scale, (left + width) / scale, scale)

  function paintRuler(colors, left, width) {
    const ctx = context(el.ruler, width, RULER)
    if (!ctx) return
    ctx.fillStyle = colors.surface
    ctx.fillRect(0, 0, width, RULER)
    for (const bar of visibleBars(left, width)) {
      const x = Math.round(bar.tick * scale - left) + 0.5
      const labelled = bar.labelled
      ctx.fillStyle = labelled ? colors.bar : colors.grid
      ctx.fillRect(x, labelled ? 8 : RULER - 8, 1, labelled ? RULER - 8 : 8)
      if (labelled) {
        ctx.fillStyle = colors.secondary
        ctx.fillText(String(bar.bar), x + 4, 11)
      }
    }
    for (const row of layout.rows) for (const { event } of row.events) {
      if (event.type !== 'marker' && event.type !== 'range') continue
      const x = event.start * scale - left
      if (x < -60 || x > width) continue
      ctx.fillStyle = colors.accent
      ctx.beginPath()
      ctx.moveTo(x, RULER - 9)
      ctx.lineTo(x + 6, RULER - 4)
      ctx.lineTo(x, RULER)
      ctx.fill()
    }
  }

  function paintTempo(ctx, colors, row, left, width) {
    const points = doc.tempo?.points
    if (!points) return
    const { low, high } = bpmRange(points)
    // The curve keeps clear of the labels along the row's top.
    const yOf = bpm => row.y + row.height - 5 - (high === low ? 0.5 : (bpm - low) / (high - low)) * (row.height - 22)
    ctx.strokeStyle = colors.accent
    ctx.lineWidth = 1.5
    ctx.beginPath()
    points.forEach((p, i) => {
      const x = p.tick * scale - left
      // A ramp is a straight line in beats; a jump holds the old tempo until the point.
      if (i) ctx.lineTo(x, yOf(p.ramp ? p.bpm : points[i - 1].bpm))
      ctx[i ? 'lineTo' : 'moveTo'](x, yOf(p.bpm))
    })
    ctx.lineTo(width, yOf(points.at(-1).bpm))
    ctx.stroke()
    ctx.fillStyle = colors.secondary
    held(ctx, points.map(p => ({ tick: p.tick, text: p.bpm.toFixed(3) })), row.y + 9, left, width)
  }

  // Values that hold until the next change, like tempo and time signature. The
  // value in force at the left edge stays readable while its change is
  // scrolled off.
  function held(ctx, changes, y, left, width) {
    changes.forEach((c, i) => {
      const x = c.tick * scale - left, next = (changes[i + 1]?.tick ?? Infinity) * scale - left
      if (x > width || next < 0) return
      const shown = Math.max(x, 0)
      label(ctx, c.text, shown + 4, y, Math.min(next, width) - shown - 8)
    })
  }

  function paintRow(ctx, colors, row, left, width) {
    const { track } = row
    if (track.kind === 'Tempo') return paintTempo(ctx, colors, row, left, width)
    if (track.kind === 'Time signature') {
      ctx.fillStyle = colors.secondary
      held(ctx, (doc.signatures ?? []).map(s => ({ tick: s.tick, text: s.numerator + '/' + s.denominator })), row.y + row.height / 2, left, width)
      return
    }
    const rowColor = cubaseTrackColor(doc, track, colors.tracks[row.index % colors.tracks.length])
    // An event drawn in its own color keeps it; a muted one is drawn grey.
    const colorOf = event => event.muted ? colors.secondary
      : (event.colorIndex !== undefined && doc.eventColors?.[event.colorIndex]) || rowColor
    // The boxes in the order they are drawn: each event, then the events an
    // audio part holds, which lie on the part. A shared audio part's events
    // are the same objects in every copy, so a box is kept by its row entry
    // and the event's place in the part.
    const boxes = [], boxOf = new Map()
    for (const item of row.stack) {
      const { event, start, end: stop } = item
      if (event.type === 'marker' || event.type === 'range') continue
      const x = start * scale - left, w = stop === null ? 2 : Math.max(2, (stop - start) * scale)
      if (x > width || x + w < 0) continue
      const box = { a: Math.floor(x), b: Math.ceil(x + w), inner: [] }
      boxOf.set(item, box)
      boxes.push(box)
      if (event.type !== 'audio-part') continue
      for (const inner of item.inner) {
        const at = start - event.offset + inner.start, end = eventSpan({ ...inner, start: at }, doc.tempo).end
        const own = { at, a: Math.max(box.a, Math.floor(at * scale - left)), b: end === null ? box.a : Math.min(box.b, Math.ceil(end * scale - left)) }
        box.inner.push(own)
        boxes.push(own)
      }
    }
    shownSpans(boxes, width).forEach((spans, i) => { boxes[i].spans = spans })
    for (const item of row.stack) {
      const { event, start, end: stop, next } = item
      const x = start * scale - left
      if (event.type === 'marker' || event.type === 'range') {
        if (x > width) continue
        if (event.type === 'range') {
          ctx.globalAlpha = 0.22
          ctx.fillStyle = colors.accent
          ctx.fillRect(x, row.y + 3, event.length * scale, row.height - 6)
          ctx.globalAlpha = 1
        }
        ctx.fillStyle = colors.accent
        ctx.fillRect(Math.round(x), row.y + 2, 2, row.height - 4)
        ctx.fillStyle = colors.ink
        label(ctx, event.name || '#' + event.id, x + 5, row.y + row.height / 2, (next - start) * scale - 8)
        continue
      }
      const w = stop === null ? 2 : Math.max(2, (stop - start) * scale)
      if (x > width || x + w < 0) continue
      const color = colorOf(event)
      ctx.globalAlpha = event.muted ? 0.12 : 0.28
      ctx.fillStyle = color
      ctx.fillRect(x, row.y + 2, w, row.height - 4)
      ctx.globalAlpha = event.muted ? 0.45 : 0.95
      ctx.fillRect(x, row.y + 2, w, 13)
      ctx.globalAlpha = 1
      ctx.strokeStyle = color
      ctx.strokeRect(Math.round(x) + 0.5, row.y + 2.5, Math.max(1, Math.round(w) - 1), row.height - 5)
      const box = boxOf.get(item)
      if (event.type === 'audio') {
        paintWave(ctx, color, row, event, start, box.spans, left)
        paintFades(ctx, colors.ink, row, event, start, box.spans, left)
      }
      // An audio part holds audio events placed in its own time, from its
      // offset; Cubase shows their waves inside the part.
      if (event.type === 'audio-part') {
        item.inner.forEach((inner, i) => {
          const muted = event.muted || inner.muted
          paintWave(ctx, muted ? colors.secondary : colorOf(inner), row, inner, box.inner[i].at, box.inner[i].spans, left)
          paintFades(ctx, colors.ink, row, inner, box.inner[i].at, box.inner[i].spans, left)
        })
      }
      if (event.type === 'midi-part') paintNotes(ctx, color, row, event, start - event.offset, box.spans, left)
      ctx.fillStyle = colors.page
      // Keep the name in view while the event's start is scrolled off.
      const nameAt = Math.max(x, 0)
      label(ctx, eventName(event), nameAt + 4, row.y + 9, x + w - nameAt - 7)
    }
  }

  // A MIDI part's notes inside its box: time across, pitch up, the part's
  // pitch range spread over the box. `origin` is the tick of the part's own
  // zero; notes before its offset or past its length stay in the part but do
  // not play, and are not drawn.
  function paintNotes(ctx, color, row, event, origin, spans, left) {
    if (!event.notes?.length || !spans.length) return
    const { byPitch, range } = notesAt(event.notes, scale)
    const top = row.y + 17, bottom = row.y + row.height - 5
    const used = range.high - range.low + 1, span = Math.max(used, minimumPitchSpan)
    const step = (bottom - top) / span, height = Math.max(1, Math.floor(step) - (step >= 3 ? 1 : 0))
    const base = bottom - ((span - used) / 2) * step
    const { shift, first, last } = partWindow(event, origin, scale, left)
    const draw = (pitch, a, b) => ctx.fillRect(shift + a, base - (pitch - range.low + 1) * step, b - a, height)
    ctx.fillStyle = color
    for (let i = 0; i < spans.length; i += 2) {
      visibleNoteRuns(byPitch, Math.max(first, spans[i] - shift), Math.min(last, spans[i + 1] - shift), draw)
    }
  }

  // A fade's curve across the wave's height, drawn through the middle of each
  // column the event shows, so a fade costs at most one step per column
  // however many points it has or copies of it lie in the row. Fades narrower
  // than two pixels are not drawn.
  function paintFades(ctx, color, row, event, at, spans, left) {
    if (!doc.tempo || !spans.length || (!event.fadeIn && !event.fadeOut)) return
    const top = row.y + 16, bottom = row.y + row.height - 4
    const origin = secondsAtTick(doc.tempo, at), period = event.clip.secondsPerSample
    const columnOf = sample => tickAtSeconds(doc.tempo, origin + sample * period) * scale - left
    const sampleAt = px => (secondsAtTick(doc.tempo, (left + px + 0.5) / scale) - origin) / period
    ctx.strokeStyle = color
    ctx.globalAlpha = 0.7
    ctx.beginPath()
    for (const [fade, from] of [[event.fadeIn, 0], [event.fadeOut, event.length - (event.fadeOut?.length ?? 0)]]) {
      if (!fade) continue
      const a = columnOf(from), b = columnOf(from + fade.length)
      if (b - a < 2) continue
      for (let i = 0; i < spans.length; i += 2) {
        const first = Math.max(spans[i], Math.floor(a)), last = Math.min(spans[i + 1], Math.ceil(b))
        for (let px = first; px < last; px++) {
          const y = bottom - curveAt(fade.points, Math.max(0, Math.min(fade.length, sampleAt(px) - from))) * (bottom - top)
          ctx[px === first ? 'moveTo' : 'lineTo'](px + 0.5, y)
        }
      }
    }
    ctx.stroke()
    ctx.globalAlpha = 1
  }

  // Each pixel column covers a span of ticks, which the tempo map turns into
  // frames of the clip; frames before the event's offset or past its length
  // belong to the clip but do not play, and are not drawn. Each column is
  // drawn at the gain its middle plays at, from the event's volume and fades.
  // `at` is the event's start on the arrangement, and `spans` the canvas
  // columns the event shows, from shownSpans.
  function paintWave(ctx, color, row, event, at, spans, left) {
    const wave = waveOf(event.clip)
    if (!spans.length || wave?.status !== 'ready' || !doc.tempo) return
    const top = row.y + 16, bottom = row.y + row.height - 4, middle = (top + bottom) / 2, half = (bottom - top) / 2
    const origin = secondsAtTick(doc.tempo, at)
    const frameAt = px => event.offset + (secondsAtTick(doc.tempo, (left + px) / scale) - origin) / event.clip.secondsPerSample
    ctx.fillStyle = color
    for (let i = 0; i < spans.length; i += 2) {
      let a = frameAt(spans[i])
      for (let px = spans[i]; px < spans[i + 1]; px++) {
        const b = frameAt(px + 1)
        const peak = peakBetween(wave.peaks, Math.max(a, event.offset), Math.min(b, event.offset + event.length))
        if (peak) {
          const gain = eventGain(event, (a + b) / 2 - event.offset)
          const high = middle - clamp(peak.high * gain) * half, low = middle - clamp(peak.low * gain) * half
          ctx.fillRect(px, high, 1, Math.max(1, low - high))
        }
        a = b
      }
    }
  }

  // Float files may hold samples past full scale; they stop at the box.
  const clamp = v => Math.max(-1, Math.min(1, v))

  function paintLanes(colors, left, top, width, height) {
    const ctx = context(el.canvas, width, height)
    if (!ctx) return
    ctx.translate(0, -top)
    for (const row of layout.rows) {
      if (row.y + row.height < top || row.y > top + height) continue
      ctx.fillStyle = row.index % 2 ? colors.surface : colors.page
      ctx.fillRect(0, row.y, width, row.height)
      ctx.fillStyle = colors.grid
      ctx.fillRect(0, row.y + row.height - 1, width, 1)
    }
    ctx.fillStyle = colors.grid
    for (const bar of visibleBars(left, width)) ctx.fillRect(Math.round(bar.tick * scale - left), top, 1, height)
    for (const row of layout.rows) {
      if (row.y + row.height < top || row.y > top + height) continue
      paintRow(ctx, colors, row, left, width)
    }
  }

  function paintNow() {
    frame = 0
    if (!doc || host.hidden) return
    const { scrollLeft, scrollTop, clientWidth, clientHeight } = el.lanes
    if (!clientWidth || !clientHeight) return
    // A view opened while hidden fits the song once it has a width.
    if (!scale) setScale(0)
    const colors = palette()
    paintRuler(colors, scrollLeft, clientWidth)
    paintLanes(colors, scrollLeft, scrollTop, clientWidth, clientHeight)
    el.heads.style.transform = `translateY(${-scrollTop}px)`
  }
  const repaint = () => { if (!frame) frame = requestAnimationFrame(paintNow) }

  // Zooming out stops where the whole song fits; the anchor keeps its tick.
  function setScale(next, anchor = el.lanes.clientWidth / 2) {
    const width = el.lanes.clientWidth
    if (!width) return
    const tick = scale ? (el.lanes.scrollLeft + anchor) / scale : 0
    const fit = Math.max(1, width - 24) / end
    scale = Math.min(maxPixelsPerTick, maxExtent / end, Math.max(fit, next))
    el.extent.style.width = Math.ceil(end * scale) + 'px'
    el.lanes.scrollLeft = tick * scale - anchor
  }
  function zoom(next, anchor) {
    setScale(next, anchor)
    repaint()
  }
  el.in.onclick = () => zoom(scale * 1.5)
  el.out.onclick = () => zoom(scale / 1.5)
  el.fit.onclick = () => zoom(0)
  el.lanes.onscroll = repaint
  el.lanes.addEventListener('wheel', e => {
    if (!e.ctrlKey && !e.metaKey) return
    e.preventDefault()
    zoom(scale * Math.exp(-e.deltaY / 300), e.clientX - el.lanes.getBoundingClientRect().left)
  }, { passive: false })
  el.lanes.onpointermove = e => {
    if (!scale) return
    const r = el.lanes.getBoundingClientRect()
    const tick = (e.clientX - r.left + el.lanes.scrollLeft) / scale, y = e.clientY - r.top + el.lanes.scrollTop
    const row = layout?.rows.find(row => y >= row.y && y < row.y + row.height)
    const hit = row?.stack.findLast(e => tick >= e.start && tick <= (e.end ?? e.start) + 4 / scale)
    el.readout.textContent = hit ? describe(row.track, hit) : ''
  }
  el.lanes.onpointerleave = () => { el.readout.textContent = '' }
  const resized = new ResizeObserver(repaint)
  resized.observe(el.lanes)
  // A window moved to a screen of another pixel density resizes nothing, so
  // a media query on the current density says when to repaint.
  let ratio
  function watchRatio() {
    ratio?.removeEventListener('change', ratioChanged)
    ratio = window.matchMedia?.(`(resolution: ${devicePixelRatio || 1}dppx)`)
    ratio?.addEventListener('change', ratioChanged)
  }
  function ratioChanged() {
    watchRatio()
    repaint()
  }
  watchRatio()

  // Positions show whole ticks, as Cubase does: an audio event that ends a hair
  // before a bar line ends on it.
  function where(tick) {
    tick = Math.round(tick)
    const p = grid.position(tick)
    return grid.counted === 'bars' ? `${p.bar}.${p.beat}.${p.sixteenth}` : `${Math.floor(tick / ticksPerQuarter) + 1}박`
  }
  function describe(track, { event, start, end: stop }) {
    const name = eventName(event), owner = track.name || track.kind
    const parts = [owner, name === owner ? '' : name, where(start) + (stop !== null && stop > start ? ' – ' + where(stop) : '')]
    if (doc.tempo) parts.push(clockText(secondsAtTick(doc.tempo, start)))
    if (event.muted) parts.push('음소거')
    if (event.type === 'audio') {
      const seconds = samples => (samples * event.clip.secondsPerSample).toFixed(3) + ' s'
      parts.push(event.clip.file, seconds(event.length))
      if (event.volume !== undefined && event.volume !== 1) parts.push('볼륨 ' + decibels(event.volume))
      if (event.fadeIn) parts.push('fade-in ' + seconds(event.fadeIn.length))
      if (event.fadeOut) parts.push('fade-out ' + seconds(event.fadeOut.length))
      parts.push(waveNotes[waveOf(event.clip)?.status] ?? '')
    }
    if (event.type === 'midi-part') {
      if (event.notes === null) parts.push('음표를 읽지 못함')
      else {
        const range = event.notes.length ? notesAt(event.notes, scale).range : null
        parts.push(`음표 ${event.notes.length}개`, range ? `${noteName(range.low)}–${noteName(range.high)}` : '')
      }
      if (event.otherEvents) parts.push(`다른 MIDI 이벤트 ${event.otherEvents}개`)
    }
    return parts.filter(Boolean).join(' · ')
  }

  const waveNotes = { missing: '파일을 찾지 못함', remote: '내려받지 않은 파일', error: '파일을 읽지 못함', rate: '클립과 샘플레이트가 다름' }

  function audioClips() {
    const clips = new Set()
    for (const track of doc.tracks) for (const event of track.events) {
      if (event.type === 'audio') clips.add(event.clip)
      if (event.type === 'audio-part') for (const inner of event.events) clips.add(inner.clip)
    }
    return [...clips]
  }

  function waveSummary() {
    const count = { ready: 0, loading: 0, missing: 0, remote: 0, error: 0, rate: 0 }
    const shown = audioClips().map(waveOf).filter(Boolean)
    for (const wave of shown) count[wave.status]++
    const total = shown.length
    el.waves.textContent = !total ? '' : [
      count.loading ? `파형 읽는 중 ${total - count.loading}/${total}` : `파형 ${count.ready}/${total}`,
      count.missing && `파일 없음 ${count.missing}`,
      count.remote && `내려받지 않음 ${count.remote}`,
      count.error && `읽지 못함 ${count.error}`,
      count.rate && `샘플레이트 다름 ${count.rate}`,
      unkept && `라이브러리에 남기지 못함 ${unkept}`,
    ].filter(Boolean).join(' · ')
  }

  // A library project's summaries, one file after another, each shown as it
  // arrives. The host reads the files the clips name, or answers with the
  // summary it kept. A file that fails does not stop the others.
  async function readKept() {
    reading?.abort()
    const request = reading = new AbortController(), source = kept
    const byFile = new Map()
    for (const clip of audioClips()) byFile.set(fileKey(clip), [...(byFile.get(fileKey(clip)) ?? []), clip])
    fromHost = new Map(audioClips().map(clip => [clip, { status: 'loading' }]))
    waveSummary()
    for (const clips of byFile.values()) {
      const [{ folder, file, secondsPerSample }] = clips
      let wave
      try {
        const reply = await source.load({ folder, file })
        if (request !== reading) return
        wave = { status: reply.status === 'unreadable' ? 'error' : reply.status }
        if (reply.status === 'ready') {
          const summary = decodeSummary(reply.data)
          wave = matchesClipRate(summary.rate, secondsPerSample) ? { status: 'ready', peaks: summaryPeaks(summary) } : { status: 'rate' }
        }
      } catch (error) {
        if (request !== reading) return
        console.error('Music Studio: a waveform summary', error)
        wave = { status: 'error' }
      }
      for (const clip of clips) fromHost.set(clip, wave)
      waveSummary()
      repaint()
    }
    reading = null
  }

  // A picked folder's peaks of a library project's file stay in the library
  // as a summary, so the next view and Keepers have them. Kept in the
  // background: drawing never waits for it.
  function keepPicked(clip, file, peaks) {
    const source = kept
    if (!source) return
    uploads = uploads.then(() => source.keep({ folder: clip.folder, file: clip.file },
      encodeSummary(peaksSummary(peaks), { bytes: file.size, modified: file.lastModified }))).catch(error => {
      if (source !== kept) return
      console.error('Music Studio: keeping a waveform summary', error)
      unkept++
      waveSummary()
    })
  }

  // Clips that name one file share one reading. Files are read one after
  // another; each finished file shows at once. Without a library project, a
  // clip the folder lacks has no wave; with one, it keeps what the host gives.
  async function readWaves(files) {
    picking?.abort()
    const request = picking = new AbortController()
    unkept = 0
    fromPick = new Map()
    const byFile = new Map(), index = indexFiles(files)
    for (const clip of audioClips()) {
      const file = matchClipFile(clip, index)
      if (!file) { if (!kept) fromPick.set(clip, { status: 'missing' }); continue }
      byFile.set(file, [...(byFile.get(file) ?? []), clip])
      fromPick.set(clip, { status: 'loading' })
    }
    waveSummary()
    for (const [file, clips] of byFile) {
      let peaks = null
      try { peaks = await filePeaks(file, { signal: request.signal }) } catch (error) {
        if (request.signal.aborted) return
        if (!(error instanceof AudioFileError || error instanceof DOMException)) throw error
      }
      if (request !== picking) return
      for (const clip of clips) {
        const status = !peaks ? 'error' : matchesClipRate(peaks.rate, clip.secondsPerSample) ? 'ready' : 'rate'
        fromPick.set(clip, { status, peaks })
      }
      if (peaks && matchesClipRate(peaks.rate, clips[0].secondsPerSample)) keepPicked(clips[0], file, peaks)
      waveSummary()
      repaint()
    }
    picking = null
  }
  el.pick.onclick = () => el.folder.click()
  el.folder.onchange = () => {
    const files = [...el.folder.files]
    el.folder.value = ''
    if (files.length) void readWaves(files)
  }

  function facts() {
    const tempo = doc.tempo?.points, signatures = doc.signatures
    const range = tempo ? bpmRange(tempo) : { low: 0, high: 0 }
    const low = range.low.toFixed(3), high = range.high.toFixed(3)
    const meter = s => s.numerator + '/' + s.denominator
    const items = [
      ['템포', !tempo ? '읽지 못함' : low === high ? low + ' BPM' : `${low}–${high} BPM · ${tempo.length - 1}번 바뀜`],
      ['박자', !signatures ? '읽지 못함' : signatures.length === 1 ? meter(signatures[0])
        : signatures.length <= 4 ? signatures.map(meter).join(' → ') : `${meter(signatures[0])} · ${signatures.length - 1}번 바뀜`],
      ['길이', grid.counted === 'bars' ? `${grid.position(Math.max(0, Math.round(layout.last) - 1)).bar}마디` : `${Math.ceil(Math.round(layout.last) / ticksPerQuarter)}박`],
      ['이벤트', String(layout.rows.reduce((sum, row) => sum + row.events.length, 0))],
    ]
    el.facts.replaceChildren(...items.flatMap(([term, value]) => {
      const dt = document.createElement('dt'), dd = document.createElement('dd')
      dt.textContent = term
      dd.textContent = value
      return [dt, dd]
    }))
  }

  function heads() {
    el.heads.replaceChildren(...layout.rows.map(row => {
      const li = document.createElement('li')
      li.style.height = row.height + 'px'
      li.style.setProperty('--depth', row.track.depth)
      li.style.setProperty('--track-color', cubaseTrackColor(doc, row.track, trackColor(row.index)))
      li.dataset.kind = row.track.kind
      const name = document.createElement('span')
      name.textContent = row.track.name || row.track.kind
      li.append(name)
      if (row.track.name && row.track.name !== row.track.kind) {
        const kind = document.createElement('small')
        kind.textContent = row.track.kind
        li.append(kind)
      }
      return li
    }))
  }

  return {
    // `stored` lists, loads and keeps a library project's summaries; a CPR
    // shown from a file has none.
    show(next, stored = null) {
      // Work out the new layout before replacing the one on screen.
      const nextGrid = barGrid(next.signatures), nextLayout = layoutRows(next.tracks, next.tempo)
      const last = nextLayout.last || ticksPerQuarter * 16
      doc = next
      grid = nextGrid
      layout = nextLayout
      end = last + tailBars * grid.barLengthAt(last)
      el.extent.style.height = layout.height + 'px'
      el.lanes.scrollTo(0, 0)
      reading?.abort()
      picking?.abort()
      reading = picking = null
      fromHost = new Map()
      fromPick = new Map()
      kept = stored
      uploads = Promise.resolve()
      unkept = 0
      el.pick.title = kept ? '고른 폴더의 오디오는 이 브라우저에서 읽고, 파형 요약만 라이브러리에 남깁니다.'
        : '고른 폴더의 오디오 파일은 이 브라우저 안에서만 읽습니다.'
      waveSummary()
      el.audio.hidden = !audioClips().length
      if (kept && audioClips().length) void readKept()
      facts()
      heads()
      scale = 0
      repaint()
    },
    repaint,
    close() {
      reading?.abort()
      picking?.abort()
      cancelAnimationFrame(frame)
      resized.disconnect()
      ratio?.removeEventListener('change', ratioChanged)
      host.replaceChildren()
    },
  }
}
