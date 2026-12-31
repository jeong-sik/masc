/**
 * Shared AlphaTab notation renderer & built-in Web Audio synthesizer player.
 *
 * Powers both:
 * 1. `<AlphaTexScoreView>` — renders ```` ```alphatex ```` / ```` ```atex ```` blocks
 *    with dark/light theme colors, ResizeObserver width handling, StaveProfile
 *    switching (`악보+탭` / `탭` / `악보`), click-to-zoom lightbox, explicit parse
 *    diagnostics, and built-in Web Audio playback via lazy-fetched `sonivox.sf2`.
 * 2. `<MidiScorePlayer>` — plays `audio/midi` attachments inline via Web Audio
 *    + `sonivox.sf2` with Play/Pause/Stop/Seek, BPM & track readout, and an
 *    optional `"악보 보기"` inline notation toggle.
 */

import { html } from '../../lib/html'
import { useThemeRevision } from '../../lib/use-theme-revision'
import { useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState, type KeyboardEvent as ReactKeyboardEvent, type SyntheticEvent } from 'react'
import type * as AlphaTabNs from '@coderline/alphatab'
import soundFontUrl from '@coderline/alphatab/soundfont/sonivox.sf2?url'
import { MusicOpenButton } from './music-open'
import { sessionEpoch } from '../../core/auth'
import { ChatPreviewModal, previewTrigger } from '../primitives/chat-preview-modal'
import { usePinVirtualRow } from '../primitives/virtual-row-pin'
import { useCopyFeedback } from './use-copy-feedback'
import { sanitizeHtml } from '../../lib/dompurify'
import { isUnmodifiedKeyDown } from '../../lib/keyboard'

export type AlphaTabModule = typeof AlphaTabNs
export type ScoreProfileChoice = 'score-tab' | 'tab' | 'score'

export interface ScoreView {
  readonly tracks: readonly number[]
  configure(settings: AlphaTabNs.Settings): void
}

const MIN_SCORE_WIDTH_PX = 560
const RESIZE_DEBOUNCE_MS = 140
const SYNTH_BUFFER_MS = 320
const SYNTH_SAMPLE_RATE = 44_100
const AUDIO_CHUNK_FRAMES = 4096
const AUDIO_SCHEDULE_AHEAD_SEC = 0.25
const AUDIO_PUMP_INTERVAL_MS = 45

let cachedAlphaTabPromise: Promise<AlphaTabModule> | null = null
let cachedSoundFontPromise: Promise<Uint8Array> | null = null

export function loadAlphaTab(): Promise<AlphaTabModule> {
  if (!cachedAlphaTabPromise) {
    cachedAlphaTabPromise = import('@coderline/alphatab').catch((err) => {
      cachedAlphaTabPromise = null
      throw err
    })
  }
  return cachedAlphaTabPromise
}

function loadSoundFontBytes(): Promise<Uint8Array> {
  if (!cachedSoundFontPromise) {
    cachedSoundFontPromise = fetch(soundFontUrl)
      .then((res) => {
        if (!res.ok) {
          throw new Error(`사운드폰트 로드 실패 (HTTP ${res.status})`)
        }
        return res.arrayBuffer()
      })
      .then((buf) => new Uint8Array(buf))
      .catch((err) => {
        cachedSoundFontPromise = null
        throw err
      })
  }
  return cachedSoundFontPromise
}

export interface AlphaTabThemePalette {
  readonly mainGlyph: string
  readonly secondaryGlyph: string
  readonly staffLine: string
  readonly barSeparator: string
  readonly barNumber: string
  readonly scoreInfo: string
  readonly isLight: boolean
}

const DARK_FALLBACK_PALETTE: AlphaTabThemePalette = {
  mainGlyph: '#e8e4dc',
  secondaryGlyph: '#a8a298',
  staffLine: '#635d54',
  barSeparator: '#877f73',
  barNumber: '#d4a65a',
  scoreInfo: '#d7d2c8',
  isLight: false,
}

const LIGHT_FALLBACK_PALETTE: AlphaTabThemePalette = {
  mainGlyph: '#1c1a17',
  secondaryGlyph: '#524d45',
  staffLine: '#9e978c',
  barSeparator: '#756e64',
  barNumber: '#8c6118',
  scoreInfo: '#2d2a25',
  isLight: true,
}

let colorProbeCtx: CanvasRenderingContext2D | null | undefined

function getColorProbeContext(): CanvasRenderingContext2D | null {
  if (colorProbeCtx !== undefined) return colorProbeCtx
  if (typeof document === 'undefined') {
    colorProbeCtx = null
    return null
  }
  try {
    const canvas = document.createElement('canvas')
    canvas.width = 1
    canvas.height = 1
    colorProbeCtx = canvas.getContext('2d', { willReadFrequently: true })
  } catch {
    colorProbeCtx = null
  }
  return colorProbeCtx
}

const RGB_RE = /^rgba?\(\s*([\d.]+)[,\s]+([\d.]+)[,\s]+([\d.]+)(?:\s*[,/]\s*([\d.]+%?))?\s*\)$/i
const HEX_RE = /^#(?:[0-9a-f]{3}|[0-9a-f]{4}|[0-9a-f]{6}|[0-9a-f]{8})$/i

/**
 * Convert a CSS color value (including OKLCH tokens) into a `#rrggbb` or
 * `rgba(...)` string accepted by `alphaTab.model.Color.fromJson`.
 */
export function resolveCssColorToRgba(rawColor: string | null | undefined, fallback: string): string {
  const trimmed = rawColor?.trim()
  if (!trimmed) return fallback
  if (HEX_RE.test(trimmed) || RGB_RE.test(trimmed)) return trimmed

  const ctx = getColorProbeContext()
  if (!ctx) return fallback
  try {
    ctx.clearRect(0, 0, 1, 1)
    ctx.fillStyle = '#000000'
    ctx.fillStyle = trimmed
    const normalized = ctx.fillStyle
    if (HEX_RE.test(normalized) || RGB_RE.test(normalized)) {
      return normalized
    }
    ctx.fillRect(0, 0, 1, 1)
    const data = ctx.getImageData(0, 0, 1, 1).data
    if (data && data.length >= 4 && data[3]! > 0) {
      const a = Math.round((data[3]! / 255) * 100) / 100
      return a < 1 ? `rgba(${data[0]},${data[1]},${data[2]},${a})` : `rgb(${data[0]},${data[1]},${data[2]})`
    }
  } catch {
    // Fall back when jsdom/canvas does not implement 2D rendering or OKLCH.
  }
  return fallback
}

/** Dark is the dashboard default even if the system prefers light. */
export function isLightHost(host: HTMLElement | null): boolean {
  const owner = host?.closest('[data-theme]') ?? (typeof document === 'undefined' ? null : document.documentElement)
  return owner?.getAttribute('data-theme') === 'light'
}

export function resolveAlphaTabThemePalette(host: HTMLElement | null): AlphaTabThemePalette {
  const isLight = isLightHost(host)
  const fallback = isLight ? LIGHT_FALLBACK_PALETTE : DARK_FALLBACK_PALETTE
  if (!host || typeof getComputedStyle !== 'function') return fallback
  const styles = getComputedStyle(host)
  return {
    mainGlyph: resolveCssColorToRgba(styles.getPropertyValue('--fg-1'), fallback.mainGlyph),
    secondaryGlyph: resolveCssColorToRgba(styles.getPropertyValue('--fg-2'), fallback.secondaryGlyph),
    staffLine: resolveCssColorToRgba(styles.getPropertyValue('--line-2'), fallback.staffLine),
    barSeparator: resolveCssColorToRgba(styles.getPropertyValue('--fg-3'), fallback.barSeparator),
    barNumber: resolveCssColorToRgba(styles.getPropertyValue('--brass-1'), fallback.barNumber),
    scoreInfo: resolveCssColorToRgba(styles.getPropertyValue('--fg-2'), fallback.scoreInfo),
    isLight,
  }
}

export function applyAlphaTabPalette(
  alphaTab: AlphaTabModule,
  settings: AlphaTabNs.Settings,
  palette: AlphaTabThemePalette,
): void {
  const fromJson = alphaTab.model.Color.fromJson.bind(alphaTab.model.Color)
  const resources = settings.display.resources
  const main = fromJson(palette.mainGlyph)
  const secondary = fromJson(palette.secondaryGlyph)
  const staff = fromJson(palette.staffLine)
  const barSep = fromJson(palette.barSeparator)
  const barNum = fromJson(palette.barNumber)
  const info = fromJson(palette.scoreInfo)
  if (main) resources.mainGlyphColor = main
  if (secondary) resources.secondaryGlyphColor = secondary
  if (staff) resources.staffLineColor = staff
  if (barSep) resources.barSeparatorColor = barSep
  if (barNum) resources.barNumberColor = barNum
  if (info) resources.scoreInfoColor = info
}

export function pickDefaultScoreProfile(score: AlphaTabNs.model.Score): ScoreProfileChoice {
  const hasFretted = score.tracks.some((track) =>
    track.staves.some((staff) =>
      !staff.isPercussion && (staff.isStringed || staff.showTablature || staff.tuning.length > 0),
    ),
  )
  return hasFretted ? 'score-tab' : 'score'
}

export function toAlphaTabStaveProfile(
  alphaTab: AlphaTabModule,
  profile: ScoreProfileChoice,
): AlphaTabNs.StaveProfile {
  switch (profile) {
    case 'tab':
      return alphaTab.StaveProfile.Tab
    case 'score':
      return alphaTab.StaveProfile.Score
    case 'score-tab':
    default:
      return alphaTab.StaveProfile.ScoreTab
  }
}

export function measureScoreRenderWidth(host: HTMLElement | null): number {
  if (!host) return MIN_SCORE_WIDTH_PX
  const candidate = host.clientWidth || host.parentElement?.clientWidth || 0
  return Math.max(candidate, MIN_SCORE_WIDTH_PX)
}

export interface AlphaTexDiagnosticSummary {
  readonly message: string
  readonly details: readonly string[]
}

export function formatAlphaTexError(err: unknown): AlphaTexDiagnosticSummary {
  const fallbackMessage = err instanceof Error && err.message.trim()
    ? err.message.trim()
    : 'AlphaTex 악보를 해석하지 못했습니다.'

  if (err && typeof err === 'object' && 'iterateDiagnostics' in err && typeof err.iterateDiagnostics === 'function') {
    const details: string[] = []
    try {
      for (const diag of err.iterateDiagnostics() as Iterable<{
        start?: { line?: number; col?: number }
        message?: string
      }>) {
        const line = diag.start?.line
        const col = diag.start?.col
        const loc = typeof line === 'number'
          ? typeof col === 'number'
            ? `L${line}:${col}`
            : `L${line}`
          : null
        const msg = diag.message?.trim()
        if (msg) details.push(loc ? `${loc} — ${msg}` : msg)
        if (details.length >= 4) break
      }
    } catch {
      // Ignore diagnostic iteration failures and fall back to message.
    }
    if (details.length > 0) {
      return { message: fallbackMessage, details }
    }
  }

  return { message: fallbackMessage, details: [] }
}

// The editor needs the bounds of every measure to jump to an unpainted bar.
// AlphaTab supplies them during layout, before any system needs an SVG.
export function layoutScore(
  alphaTab: AlphaTabModule,
  score: AlphaTabNs.model.Score,
  width: number,
  profile: ScoreProfileChoice,
  palette: AlphaTabThemePalette,
  trackIndex = 0,
  onBar?: (index: number, box: AlphaTabNs.rendering.Bounds) => void,
  onBeat?: (beat: AlphaTabNs.rendering.BeatBounds) => void,
  view?: ScoreView,
) {
  const settings = new alphaTab.Settings()
  settings.core.includeNoteBounds = Boolean(onBeat)
  settings.core.engine = 'svg'
  settings.core.useWorkers = false
  settings.display.staveProfile = toAlphaTabStaveProfile(alphaTab, profile)
  settings.display.scale = 0.9
  settings.display.stretchForce = 0.9
  if (onBeat) settings.display.lastSystemFillThreshold = 0
  applyAlphaTabPalette(alphaTab, settings, palette)
  view?.configure(settings)
  settings.core.enableLazyLoading = true

  const renderer = new alphaTab.rendering.ScoreRenderer(settings)
  renderer.width = Math.max(width, MIN_SCORE_WIDTH_PX)

  const parts: AlphaTabNs.rendering.RenderFinishedEventArgs[] = []
  // AlphaTab 1.9 sends a new event for each painted system. Its layout
  // event keeps geometry only. Release the SVG as soon as it is adopted.
  const rendered = new Map<string, string>()
  let renderError: Error | null = null
  renderer.partialLayoutFinished.on(ev => { parts.push(ev) })
  renderer.partialRenderFinished.on(ev => {
    if (typeof ev.renderResult === 'string') rendered.set(ev.id, ev.renderResult)
  })
  renderer.error.on((e) => {
    renderError = e
  })

  try {
    const tracks = view ? [...view.tracks] : score.tracks.length > 0 ? [trackIndex] : []
    renderer.renderScore(score, tracks)
    if (renderError) throw renderError
    if ((onBar || onBeat) && renderer.boundsLookup) {
      for (const bar of score.masterBars) {
        const bounds = renderer.boundsLookup.findMasterBarByIndex(bar.index)
        if (!bounds) continue
        onBar?.(bar.index, bounds.visualBounds)
        if (onBeat) for (const staff of bounds.bars) for (const beat of staff.beats) onBeat(beat)
      }
    }
  } catch (error) {
    renderer.destroy()
    throw error
  }

  return {
    parts,
    svg(part: AlphaTabNs.rendering.RenderFinishedEventArgs): string {
      renderer.renderResult(part.id)
      if (renderError) throw renderError
      const svg = rendered.get(part.id)
      rendered.delete(part.id)
      if (!svg) throw new Error('악보를 그리지 못했습니다.')
      return svg
    },
    destroy: () => renderer.destroy(),
  }
}

export function renderScoreToSvgChunks(
  alphaTab: AlphaTabModule,
  score: AlphaTabNs.model.Score,
  width: number,
  profile: ScoreProfileChoice,
  palette: AlphaTabThemePalette,
  trackIndex = 0,
  onBar?: (index: number, box: AlphaTabNs.rendering.Bounds) => void,
  onBeat?: (beat: AlphaTabNs.rendering.BeatBounds) => void,
  onFragment?: (x: number, y: number) => void,
  view?: ScoreView,
): readonly string[] {
  const sheet = layoutScore(alphaTab, score, width, profile, palette, trackIndex, onBar, onBeat, view)
  try {
    return sheet.parts.map(part => {
      const svg = sheet.svg(part)
      onFragment?.(part.x, part.y)
      return svg
    })
  } finally {
    sheet.destroy()
  }
}

export function parseAlphaTexScore(
  alphaTab: AlphaTabModule,
  source: string,
): AlphaTabNs.model.Score {
  const settings = new alphaTab.Settings()
  settings.core.engine = 'svg'
  settings.core.useWorkers = false
  const importer = new alphaTab.importer.AlphaTexImporter()
  importer.logErrors = false
  importer.initFromString(source, settings)
  return importer.readScore()
}

export interface ParsedSmfBundle {
  readonly midiFile: AlphaTabNs.midi.MidiFile
  readonly tempoBpm: number
  readonly trackCount: number
  readonly title: string | null
  readonly notationAlphaTex: string | null
}

const MIDI_PITCH_NAMES = ['C', 'C#', 'D', 'D#', 'E', 'F', 'F#', 'G', 'G#', 'A', 'A#', 'B'] as const

function midiKeyToAlphaTexPitch(key: number): string {
  const clamped = Math.max(0, Math.min(127, Math.round(key)))
  const name = MIDI_PITCH_NAMES[clamped % 12]!
  const octave = Math.floor(clamped / 12) - 1
  return `${name}${octave}`
}

function durationTicksToAlphaTex(ticks: number, division: number): number {
  const beats = ticks / Math.max(division, 1)
  if (beats >= 3) return 1
  if (beats >= 1.5) return 2
  if (beats >= 0.75) return 4
  if (beats >= 0.375) return 8
  return 16
}

function readUint16BE(data: Uint8Array, offset: number): number {
  return ((data[offset] ?? 0) << 8) | (data[offset + 1] ?? 0)
}

function readUint32BE(data: Uint8Array, offset: number): number {
  return (
    (((data[offset] ?? 0) << 24) >>> 0)
    + ((data[offset + 1] ?? 0) << 16)
    + ((data[offset + 2] ?? 0) << 8)
    + (data[offset + 3] ?? 0)
  )
}

function readAscii4(data: Uint8Array, offset: number): string {
  return String.fromCharCode(
    data[offset] ?? 0,
    data[offset + 1] ?? 0,
    data[offset + 2] ?? 0,
    data[offset + 3] ?? 0,
  )
}

function readVlq(data: Uint8Array, start: number, end: number): { value: number; next: number } {
  let value = 0
  let pos = start
  for (let i = 0; i < 4 && pos < end; i += 1) {
    const byte = data[pos++]!
    value = (value << 7) | (byte & 0x7f)
    if ((byte & 0x80) === 0) break
  }
  return { value, next: pos }
}

const GENERAL_MIDI_VOLUME = 100
const MIDI_TEMPO_BPM = 120
const FULL_EXPRESSION = 127
const PITCH_BEND_CENTER = 8192
const PERCUSSION_CHANNEL = 9
const PORT_CHANNELS = 16
// The drum kits of sonivox.sf2, which this page plays with.
const DRUM_KITS: ReadonlySet<number> = new Set([0, 8, 32, 40])

/**
 * Parse a Standard MIDI File (SMF Format 0 or 1) binary buffer into an
 * `alphaTab.midi.MidiFile` ready for `AlphaSynth` playback plus metadata and
 * a notation preview AlphaTex string.
 */
export function parseSmfBytes(
  alphaTab: AlphaTabModule,
  bytes: Uint8Array,
): ParsedSmfBundle {
  if (bytes.byteLength < 14 || readAscii4(bytes, 0) !== 'MThd') {
    throw new Error('유효한 Standard MIDI(MThd) 파일 헤더가 아닙니다.')
  }
  const headerLen = readUint32BE(bytes, 4)
  if (headerLen < 6 || 8 + headerLen > bytes.byteLength) {
    throw new Error('MIDI 헤더 길이가 손상되었습니다.')
  }
  const declaredTracks = readUint16BE(bytes, 10)
  const rawDivision = readUint16BE(bytes, 12)
  const division = (rawDivision & 0x8000) !== 0 ? 480 : Math.max(1, rawDivision)

  const midiFile = new alphaTab.midi.MidiFile()
  midiFile.division = division
  const handler = new alphaTab.midi.AlphaSynthMidiFileHandler(midiFile)
  // Each MIDI port has channels of its own. AlphaSynth takes them all in one row.
  // The channel after a file's last is its metronome, which it keeps silent for
  // files loaded later too, so every port is opened whole and leaves that place
  // after it free.
  //
  // It plays drums on channel 9 by itself. The drum channel of a further port gets
  // the bank of the kits, 128, and can be given only a kit the SoundFont has. Of
  // the kits AlphaSynth loads only the keys channel 9 names, so the keys of a
  // further port are named there with a press that makes no sound.
  //
  // AlphaSynth has no default instrument: a channel that plays before any Program
  // Change renders NaN samples, so nothing is heard. It also starts at full volume.
  // General MIDI starts every channel at program 0 and volume 100. These go in
  // before the queued events, so a file's own event at the same tick follows them
  // and wins.
  const opened = new Set<number>()
  const furtherKeys = new Set<number>()
  const synthChannel = (port: number, channel: number): number => {
    const first = port * (PORT_CHANNELS + 1)
    if (!opened.has(port)) {
      opened.add(port)
      if (port > 0) {
        handler.addControlChange(0, 0, first + PERCUSSION_CHANNEL, alphaTab.midi.ControllerType.BankSelectCoarse, 1)
        handler.addControlChange(0, 0, first + PERCUSSION_CHANNEL, alphaTab.midi.ControllerType.BankSelectFine, 0)
      }
      for (let each = first; each < first + PORT_CHANNELS; each += 1) {
        handler.addProgramChange(0, 0, each, 0)
        handler.addControlChange(0, 0, each, alphaTab.midi.ControllerType.VolumeCoarse, GENERAL_MIDI_VOLUME)
      }
    }
    return first + channel
  }
  // A song that plays nothing yet gets its first notes while it plays.
  synthChannel(0, 0)
  // MidiFile searches back through every later event when one is added out of
  // tick order, as each further track's events are. They wait here and are added
  // in tick order; events of one tick keep the file's order.
  const queued: { readonly tick: number; readonly add: () => void }[] = []
  const queue = (tick: number, add: () => void): void => { queued.push({ tick, add }) }

  let pos = 8 + headerLen
  let endTick = 0
  let parsedTrackCount = 0
  let firstTempoBpm = MIDI_TEMPO_BPM
  let sawTempo = false
  const namedAtStart = { tempo: false, meter: false }
  let firstTitle: string | null = null

  interface CapturedNote {
    readonly start: number
    readonly duration: number
    readonly key: number
  }
  const previewNotes: CapturedNote[] = []

  while (pos + 8 <= bytes.byteLength) {
    const chunkId = readAscii4(bytes, pos)
    const chunkLen = readUint32BE(bytes, pos + 4)
    const chunkStart = pos + 8
    const chunkEnd = Math.min(bytes.byteLength, chunkStart + chunkLen)
    pos = chunkEnd

    if (chunkId !== 'MTrk') continue
    const trackIdx = parsedTrackCount
    parsedTrackCount += 1

    let cur = chunkStart
    let absTick = 0
    let runningStatus = 0
    let port = 0
    const activeNotes = new Map<string, { start: number; velocity: number }>()

    while (cur < chunkEnd) {
      const vlq = readVlq(bytes, cur, chunkEnd)
      absTick += vlq.value
      cur = vlq.next
      if (cur >= chunkEnd) break

      let status = bytes[cur]!
      if (status < 0x80) {
        if (runningStatus === 0) break
        status = runningStatus
      } else {
        cur += 1
        if (status < 0xf0) runningStatus = status
      }

      if (status === 0xff) {
        if (cur >= chunkEnd) break
        const metaType = bytes[cur++]!
        const lenInfo = readVlq(bytes, cur, chunkEnd)
        const metaStart = lenInfo.next
        const metaEnd = Math.min(chunkEnd, metaStart + lenInfo.value)
        cur = metaEnd

        if (metaType === 0x51 && metaEnd - metaStart >= 3) {
          const usPerQuarter = ((bytes[metaStart]! << 16) | (bytes[metaStart + 1]! << 8) | bytes[metaStart + 2]!)
          if (usPerQuarter > 0) {
            const bpm = 60_000_000 / usPerQuarter
            const event = new alphaTab.midi.TempoChangeEvent(absTick, usPerQuarter)
            queue(absTick, () => midiFile.addEvent(event))
            if (absTick === 0) namedAtStart.tempo = true
            if (!sawTempo) {
              firstTempoBpm = bpm
              sawTempo = true
            }
          }
        } else if (metaType === 0x58 && metaEnd - metaStart === 4) {
          const num = bytes[metaStart]!
          const event = new alphaTab.midi.TimeSignatureEvent(trackIdx, absTick, num, bytes[metaStart + 1]!, bytes[metaStart + 2]!, bytes[metaStart + 3]!)
          queue(absTick, () => midiFile.addEvent(event))
          if (absTick === 0) namedAtStart.meter = true
        } else if (metaType === 0x21 && metaEnd - metaStart === 1) {
          port = bytes[metaStart]!
        } else if (metaType === 0x03 && !firstTitle && metaEnd > metaStart) {
          const rawName = new TextDecoder('utf-8', { fatal: false })
            .decode(bytes.subarray(metaStart, metaEnd))
            .trim()
          if (rawName) firstTitle = rawName
        } else if (metaType === 0x2f) {
          break
        }
        continue
      }

      if (status === 0xf0 || status === 0xf7) {
        const lenInfo = readVlq(bytes, cur, chunkEnd)
        cur = Math.min(chunkEnd, lenInfo.next + lenInfo.value)
        continue
      }

      const eventKind = status & 0xf0
      const channel = synthChannel(port, status & 0x0f)
      const isDrums = (status & 0x0f) === PERCUSSION_CHANNEL
      const isFurtherKit = port > 0 && isDrums
      const tick = absTick

      if (eventKind === 0x90 || eventKind === 0x80) {
        if (cur + 1 >= chunkEnd) break
        const key = bytes[cur++]! & 0x7f
        const vel = bytes[cur++]! & 0x7f
        // Play the original events: releases may be on a different track,
        // and repeated attacks on the same key have no unique voice ID.
        const Event = eventKind === 0x90 && vel > 0 ? alphaTab.midi.NoteOnEvent : alphaTab.midi.NoteOffEvent
        if (isFurtherKit && !furtherKeys.has(key)) {
          furtherKeys.add(key)
          midiFile.addEvent(new alphaTab.midi.NoteOnEvent(0, 0, PERCUSSION_CHANNEL, key, 0))
        }
        const event = new Event(trackIdx, tick, channel, key, vel)
        queue(tick, () => midiFile.addEvent(event))
        // The notation shows pitches, and the keys of drums are none.
        if (isDrums) continue
        const noteKey = `${channel}:${key}`
        if (eventKind === 0x90 && vel > 0) {
          const prev = activeNotes.get(noteKey)
          if (prev) {
            const dur = Math.max(1, absTick - prev.start)
            if (previewNotes.length < 96) {
              previewNotes.push({ start: prev.start, duration: dur, key })
            }
          }
          activeNotes.set(noteKey, { start: absTick, velocity: vel })
        } else {
          const started = activeNotes.get(noteKey)
          if (started) {
            activeNotes.delete(noteKey)
            const dur = Math.max(1, absTick - started.start)
            if (previewNotes.length < 96) {
              previewNotes.push({ start: started.start, duration: dur, key })
            }
          }
        }
      } else if (eventKind === 0xb0) {
        if (cur + 1 >= chunkEnd) break
        const controller = bytes[cur++]! & 0x7f
        const value = bytes[cur++]! & 0x7f
        const { ControllerType } = alphaTab.midi
        if (controller === ControllerType.ResetControllers) {
          // MIDI's reset (RP-015) keeps the channel's volume, pan, bank and bend
          // range. AlphaSynth would set those too.
          queue(tick, () => {
            handler.addControlChange(trackIdx, tick, channel, ControllerType.ExpressionControllerCoarse, FULL_EXPRESSION)
            handler.addBend(trackIdx, tick, channel, PITCH_BEND_CENTER)
          })
        } else if (!isFurtherKit || (controller !== ControllerType.BankSelectCoarse && controller !== ControllerType.BankSelectFine)) {
          queue(tick, () => handler.addControlChange(trackIdx, tick, channel, controller as AlphaTabNs.midi.ControllerType, value))
        }
      } else if (eventKind === 0xc0) {
        if (cur >= chunkEnd) break
        const named = bytes[cur++]! & 0x7f
        const program = isFurtherKit && !DRUM_KITS.has(named) ? 0 : named
        queue(tick, () => handler.addProgramChange(trackIdx, tick, channel, program))
      } else if (eventKind === 0xe0) {
        if (cur + 1 >= chunkEnd) break
        const lsb = bytes[cur++]! & 0x7f
        const msb = bytes[cur++]! & 0x7f
        queue(tick, () => handler.addBend(trackIdx, tick, channel, (msb << 7) | lsb))
      } else if (eventKind === 0xa0) {
        cur = Math.min(chunkEnd, cur + 2)
      } else if (eventKind === 0xd0) {
        cur = Math.min(chunkEnd, cur + 1)
      }
    }

    // Estimate preview notation for an unpaired attack on this track.
    for (const [noteKey, started] of activeNotes) {
      const key = Number(noteKey.split(':')[1])
      const dur = Math.max(division / 4, absTick - started.start)
      if (previewNotes.length < 96) {
        previewNotes.push({ start: started.start, duration: dur, key })
      }
    }

    endTick = Math.max(absTick, endTick)
  }

  if (parsedTrackCount === 0) {
    throw new Error('MIDI 트랙(MTrk)을 찾지 못했습니다.')
  }
  // A file goes at MIDI's tempo and in 4/4 until it names others. AlphaSynth's playhead is wrong
  // before the first tempo, and its metronome is silent before the first meter.
  if (!namedAtStart.tempo) queue(0, () => handler.addTempo(0, MIDI_TEMPO_BPM))
  if (!namedAtStart.meter) queue(0, () => handler.addTimeSignature(0, 4, 4))
  queued.sort((a, b) => a.tick - b.tick)
  for (const { add } of queued) add()
  handler.finishTrack(0, endTick)

  let notationAlphaTex: string | null = null
  if (previewNotes.length > 0) {
    previewNotes.sort((a, b) => a.start - b.start)
    const tokens = previewNotes.slice(0, 48).map((n) => {
      const dur = durationTicksToAlphaTex(n.duration, division)
      return `${midiKeyToAlphaTexPitch(n.key)}.${dur}`
    })
    const safeTitle = (firstTitle ?? 'MIDI').replace(/"/g, "'")
    notationAlphaTex = `\\title "${safeTitle}" \\tempo ${firstTempoBpm} \\instrument piano . ${tokens.join(' ')}`
  }

  return {
    midiFile,
    tempoBpm: firstTempoBpm,
    trackCount: Math.max(parsedTrackCount, declaredTracks),
    title: firstTitle,
    notationAlphaTex,
  }
}

export function buildMidiFileFromScore(
  alphaTab: AlphaTabModule,
  score: AlphaTabNs.model.Score,
): AlphaTabNs.midi.MidiFile {
  const settings = new alphaTab.Settings()
  const midi = new alphaTab.midi.MidiFile()
  const handler = new alphaTab.midi.AlphaSynthMidiFileHandler(midi)
  const generator = new alphaTab.midi.MidiFileGenerator(score, settings, handler)
  generator.generate()
  return midi
}

/* ─── Minimal Typed EventEmitter for ISynthOutput ─── */

class SimpleEmitter {
  private readonly listeners = new Set<() => void>()
  on(fn: () => void): () => void {
    this.listeners.add(fn)
    return () => this.listeners.delete(fn)
  }
  off(fn: () => void): void {
    this.listeners.delete(fn)
  }
  trigger(): void {
    for (const fn of Array.from(this.listeners)) fn()
  }
}

class SimpleEmitterOfT<T> {
  private readonly listeners = new Set<(arg: T) => void>()
  on(fn: (arg: T) => void): () => void {
    this.listeners.add(fn)
    return () => this.listeners.delete(fn)
  }
  off(fn: (arg: T) => void): void {
    this.listeners.delete(fn)
  }
  trigger(arg: T): void {
    for (const fn of Array.from(this.listeners)) fn(arg)
  }
}

/**
 * Self-contained Web Audio `ISynthOutput` backed by `AudioBufferSourceNode`
 * scheduling. Runs without external AudioWorklet/Worker script URLs so it works
 * cleanly under any Vite base path or CSP.
 */
export class WebAudioSynthOutput implements AlphaTabNs.synth.ISynthOutput {
  readonly ready = new SimpleEmitter()
  readonly samplesPlayed = new SimpleEmitterOfT<number>()
  readonly sampleRequest = new SimpleEmitter()

  private ctx: AudioContext | null = null
  private sampleQueue: Float32Array[] = []
  private queuedFrames = 0
  private playing = false
  private destroyed = false
  private nextScheduleTime = 0
  private pumpTimer: number | null = null
  // The pieces at the speakers, first to last, and when each begins.
  private activeSources = new Map<AudioBufferSourceNode, { readonly at: number; readonly samples: Float32Array }>()
  private targetBufferFrames = SYNTH_SAMPLE_RATE * 0.35

  // The synth takes this rate when it is made, before there is a context.
  readonly sampleRate = SYNTH_SAMPLE_RATE

  open(bufferTimeInMilliseconds: number): void {
    if (typeof AudioContext === 'undefined') {
      throw new Error('이 환경에서는 Web Audio API(AudioContext)를 사용할 수 없습니다.')
    }
    if (!this.ctx) {
      // Speakers often run at another rate. The browser converts to it.
      this.ctx = new AudioContext({ sampleRate: this.sampleRate })
    }
    this.targetBufferFrames = Math.max(
      AUDIO_CHUNK_FRAMES * 2,
      Math.round((this.sampleRate * Math.max(bufferTimeInMilliseconds, 200)) / 1000),
    )
    this.ready.trigger()
  }

  activate(): void {
    void this.ctx?.resume().catch(this.unlessClosed)
  }

  play(): void {
    if (this.destroyed || !this.ctx) return
    void this.ctx.resume().catch(this.unlessClosed)
    this.playing = true
    this.nextScheduleTime = this.ctx.currentTime + 0.03
    this.requestMoreSamples()
    this.scheduleLoop()
    if (this.pumpTimer === null && typeof window !== 'undefined') {
      this.pumpTimer = window.setInterval(() => this.scheduleLoop(), AUDIO_PUMP_INTERVAL_MS)
    }
  }

  pause(): void {
    this.playing = false
    if (this.pumpTimer !== null && typeof window !== 'undefined') {
      window.clearInterval(this.pumpTimer)
      this.pumpTimer = null
    }
    // Play goes on where the sound stopped: what was not heard goes back in front of the rest.
    // Firefox does not always resume a context that was suspended.
    const now = this.ctx?.currentTime ?? 0
    const pieces = [...this.activeSources.values()]
    this.stopActiveSources()
    let heardFrames = 0
    const unheard = pieces.map(({ at, samples }) => {
      const heard = Math.min(Math.max(Math.round((now - at) * this.sampleRate), 0), samples.length / 2)
      heardFrames += heard
      this.queuedFrames += samples.length / 2 - heard
      return samples.subarray(heard * 2)
    })
    this.sampleQueue = [...unheard, ...this.sampleQueue]
    if (heardFrames > 0) this.samplesPlayed.trigger(heardFrames)
  }

  addSamples(samples: Float32Array): void {
    if (this.destroyed || samples.length === 0) return
    this.sampleQueue.push(samples)
    this.queuedFrames += Math.floor(samples.length / 2)
  }

  resetSamples(): void {
    this.sampleQueue = []
    this.queuedFrames = 0
    this.stopActiveSources()
    if (this.ctx) {
      this.nextScheduleTime = this.ctx.currentTime + 0.03
    }
  }

  destroy(): void {
    this.destroyed = true
    this.resetSamples()
    this.pause()
    if (this.ctx) {
      const toClose = this.ctx
      this.ctx = null
      void toClose.close().catch(() => {})
    }
  }

  async enumerateOutputDevices(): Promise<AlphaTabNs.synth.ISynthOutputDevice[]> {
    return []
  }

  async setOutputDevice(): Promise<void> {
    // Default system audio output.
  }

  async getOutputDevice(): Promise<AlphaTabNs.synth.ISynthOutputDevice | null> {
    return null
  }

  // A browser rejects a resume that is under way when the context closes.
  private readonly unlessClosed = (error: unknown): void => {
    if (!this.destroyed) throw error
  }

  private stopActiveSources(): void {
    for (const src of this.activeSources.keys()) {
      // A piece that ends counts as played. One that is taken back does not.
      src.onended = null
      try {
        src.stop()
        src.disconnect()
      } catch {
        // Ignore already-stopped nodes.
      }
    }
    this.activeSources.clear()
  }

  private requestMoreSamples(): void {
    let guard = 0
    while (this.playing && !this.destroyed && this.queuedFrames < this.targetBufferFrames && guard < 12) {
      const before = this.queuedFrames
      this.sampleRequest.trigger()
      guard += 1
      if (this.queuedFrames <= before) break
    }
  }

  private dequeueInterleavedFrames(frameCount: number): Float32Array | null {
    const available = Math.min(frameCount, this.queuedFrames)
    if (available <= 0) return null
    const out = new Float32Array(available * 2)
    let writtenSamples = 0
    const targetSamples = available * 2
    while (writtenSamples < targetSamples && this.sampleQueue.length > 0) {
      const head = this.sampleQueue[0]!
      const needed = targetSamples - writtenSamples
      if (head.length <= needed) {
        out.set(head, writtenSamples)
        writtenSamples += head.length
        this.sampleQueue.shift()
      } else {
        out.set(head.subarray(0, needed), writtenSamples)
        this.sampleQueue[0] = head.subarray(needed)
        writtenSamples += needed
      }
    }
    this.queuedFrames = Math.max(0, this.queuedFrames - available)
    return out
  }

  private scheduleLoop(): void {
    if (!this.playing || this.destroyed || !this.ctx) return
    this.requestMoreSamples()

    const now = this.ctx.currentTime
    if (this.nextScheduleTime < now + 0.015) {
      this.nextScheduleTime = now + 0.02
    }

    while (this.playing && this.nextScheduleTime < now + AUDIO_SCHEDULE_AHEAD_SEC && this.queuedFrames > 0) {
      const frames = Math.min(AUDIO_CHUNK_FRAMES, this.queuedFrames)
      const interleaved = this.dequeueInterleavedFrames(frames)
      if (!interleaved) break

      const audioBuffer = this.ctx.createBuffer(2, frames, this.ctx.sampleRate)
      const left = audioBuffer.getChannelData(0)
      const right = audioBuffer.getChannelData(1)
      for (let i = 0; i < frames; i += 1) {
        left[i] = interleaved[i * 2] ?? 0
        right[i] = interleaved[i * 2 + 1] ?? 0
      }

      const source = this.ctx.createBufferSource()
      source.buffer = audioBuffer
      source.connect(this.ctx.destination)
      this.activeSources.set(source, { at: this.nextScheduleTime, samples: interleaved })
      source.onended = () => {
        this.activeSources.delete(source)
        if (!this.destroyed) {
          this.samplesPlayed.trigger(frames)
        }
      }
      source.start(this.nextScheduleTime)
      this.nextScheduleTime += frames / this.ctx.sampleRate
      this.requestMoreSamples()
    }
  }
}

export function formatPlaybackTime(ms: number): string {
  if (!Number.isFinite(ms) || ms <= 0) return '0:00'
  const totalSec = Math.floor(ms / 1000)
  const mins = Math.floor(totalSec / 60)
  const secs = totalSec % 60
  return `${mins}:${secs.toString().padStart(2, '0')}`
}

export const SCORE_PLAYBACK_SPEEDS = [0.5, 0.75, 1, 1.25] as const
export type ScorePlaybackSpeed = (typeof SCORE_PLAYBACK_SPEEDS)[number]

interface SynthPlayerHookResult {
  readonly status: 'idle' | 'loading' | 'playing' | 'paused' | 'error'
  readonly error: string | null
  readonly currentTimeMs: number
  readonly endTimeMs: number
  readonly tempo: number | null
  readonly playbackSpeed: ScorePlaybackSpeed
  readonly setPlaybackSpeed: (speed: ScorePlaybackSpeed) => void
  readonly playPause: () => void
  readonly stop: () => void
  readonly seekToMs: (ms: number) => void
}

function useMidiSynthPlayer(
  midiProvider: (() => AlphaTabNs.midi.MidiFile) | null,
  alphaTab: AlphaTabModule | null,
  tempoBpm: number | null,
  resetKey: unknown,
): SynthPlayerHookResult {
  const [status, setStatus] = useState<'idle' | 'loading' | 'playing' | 'paused' | 'error'>('idle')
  const [error, setError] = useState<string | null>(null)
  const [currentTimeMs, setCurrentTimeMs] = useState(0)
  const [endTimeMs, setEndTimeMs] = useState(0)
  const [playbackSpeed, setPlaybackSpeedState] = useState<ScorePlaybackSpeed>(1)
  const playbackSpeedRef = useRef<ScorePlaybackSpeed>(1)
  playbackSpeedRef.current = playbackSpeed
  const synthRef = useRef<AlphaTabNs.synth.AlphaSynth | null>(null)
  const mountedRef = useRef(true)
  const playSessionRef = useRef(0)
  const loadingRef = useRef(false)

  const tempo = useMemo(
    () => (typeof tempoBpm === 'number' && Number.isFinite(tempoBpm) && tempoBpm > 0 ? Math.round(tempoBpm) : null),
    [tempoBpm],
  )

  const disposeCurrentSynth = useCallback(() => {
    const existing = synthRef.current
    synthRef.current = null
    if (existing) {
      try {
        existing.stop()
        existing.destroy()
      } catch {
        // Ignore teardown errors.
      }
    }
  }, [])

  const destroySynth = useCallback(() => {
    playSessionRef.current += 1
    loadingRef.current = false
    disposeCurrentSynth()
  }, [disposeCurrentSynth])

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      destroySynth()
    }
  }, [destroySynth])

  // Reset synth whenever the backing score/MIDI changes. A passive effect can
  // run after the new Play button is already clickable and would then cancel
  // the playback that click started.
  useLayoutEffect(() => {
    destroySynth()
    setStatus('idle')
    setError(null)
    setCurrentTimeMs(0)
    setEndTimeMs(0)
  }, [resetKey, destroySynth])

  const ensureSynthAndPlay = useCallback(async () => {
    if (!midiProvider || !alphaTab) return
    if (synthRef.current) {
      synthRef.current.playPause()
      return
    }
    if (loadingRef.current) return
    if (typeof AudioContext === 'undefined') {
      setStatus('error')
      setError('이 브라우저/환경에서는 Web Audio 재생을 지원하지 않습니다.')
      return
    }

    const session = ++playSessionRef.current
    loadingRef.current = true
    setStatus('loading')
    setError(null)

    let output: WebAudioSynthOutput | null = null
    try {
      const soundFontBytes = await loadSoundFontBytes()
      if (!mountedRef.current || session !== playSessionRef.current) return

      const midi = midiProvider()
      disposeCurrentSynth()
      output = new WebAudioSynthOutput()
      const synth = new alphaTab.synth.AlphaSynth(output, SYNTH_BUFFER_MS)
      synthRef.current = synth

      const isActiveSynth = () =>
        mountedRef.current && session === playSessionRef.current && synthRef.current === synth

      synth.stateChanged.on((ev) => {
        if (!isActiveSynth()) return
        if (ev.state === alphaTab.synth.PlayerState.Playing) {
          setStatus('playing')
        } else if (ev.stopped) {
          setStatus('idle')
          setCurrentTimeMs(0)
        } else {
          setStatus('paused')
        }
      })

      synth.positionChanged.on((ev) => {
        if (!isActiveSynth()) return
        setCurrentTimeMs(ev.currentTime)
        if (ev.endTime > 0) setEndTimeMs(ev.endTime)
      })

      synth.finished.on(() => {
        if (!isActiveSynth()) return
        setStatus('idle')
        setCurrentTimeMs(0)
      })

      synth.soundFontLoadFailed.on((e) => {
        if (!isActiveSynth()) return
        setStatus('error')
        setError(`사운드폰트 로드 실패: ${e.message}`)
      })

      synth.midiLoadFailed.on((e) => {
        if (!isActiveSynth()) return
        setStatus('error')
        setError(`MIDI 트랙 생성 실패: ${e.message}`)
      })

      synth.midiLoaded.on((ev) => {
        if (!isActiveSynth()) return
        if (ev.endTime > 0) setEndTimeMs(ev.endTime)
      })

      synth.loadSoundFont(soundFontBytes, false)
      synth.loadMidiFile(midi)
      synth.playbackSpeed = playbackSpeedRef.current
      synth.play()
    } catch (err) {
      if (synthRef.current === null && output !== null) {
        output.destroy()
      }
      if (!mountedRef.current || session !== playSessionRef.current) return
      destroySynth()
      setStatus('error')
      setError(err instanceof Error ? err.message : '오디오 합성 재생 초기화에 실패했습니다.')
    } finally {
      if (session === playSessionRef.current) {
        loadingRef.current = false
      }
    }
  }, [alphaTab, destroySynth, disposeCurrentSynth, midiProvider])

  const playPause = useCallback(() => {
    void ensureSynthAndPlay()
  }, [ensureSynthAndPlay])

  const stop = useCallback(() => {
    if (loadingRef.current) {
      destroySynth()
      setStatus('idle')
      setCurrentTimeMs(0)
      return
    }
    const synth = synthRef.current
    if (!synth) return
    synth.stop()
    setStatus('idle')
    setCurrentTimeMs(0)
  }, [destroySynth])

  const seekToMs = useCallback((ms: number) => {
    const synth = synthRef.current
    if (!synth) return
    synth.timePosition = Math.max(0, ms)
    setCurrentTimeMs(Math.max(0, ms))
  }, [])

  const setPlaybackSpeed = useCallback((speed: ScorePlaybackSpeed) => {
    setPlaybackSpeedState(speed)
    if (synthRef.current) {
      synthRef.current.playbackSpeed = speed
    }
  }, [])

  usePinVirtualRow(status === 'playing' || status === 'loading')

  return {
    status,
    error,
    currentTimeMs,
    endTimeMs,
    tempo,
    playbackSpeed,
    setPlaybackSpeed,
    playPause,
    stop,
    seekToMs,
  }
}

/* ─── Shared SVG Score Canvas Renderer ─── */

function ScoreSvgSurface({
  alphaTab,
  score,
  profile,
  onClickZoom,
}: {
  readonly alphaTab: AlphaTabModule
  readonly score: AlphaTabNs.model.Score
  readonly profile: ScoreProfileChoice
  readonly onClickZoom?: () => void
}) {
  const hostRef = useRef<HTMLDivElement>(null)
  const [chunks, setChunks] = useState<readonly string[]>([])
  const [renderError, setRenderError] = useState<string | null>(null)
  const [widthTick, setWidthTick] = useState(0)
  const themeRevision = useThemeRevision()

  useEffect(() => {
    const host = hostRef.current
    if (!host || typeof ResizeObserver === 'undefined') return
    let lastWidth = measureScoreRenderWidth(host)
    let timer: number | null = null
    const ro = new ResizeObserver(() => {
      const nextWidth = measureScoreRenderWidth(host)
      if (Math.abs(nextWidth - lastWidth) < 24) return
      lastWidth = nextWidth
      if (timer !== null && typeof window !== 'undefined') window.clearTimeout(timer)
      timer = window.setTimeout(() => setWidthTick((n) => n + 1), RESIZE_DEBOUNCE_MS)
    })
    ro.observe(host)
    return () => {
      ro.disconnect()
      if (timer !== null && typeof window !== 'undefined') window.clearTimeout(timer)
    }
  }, [])

  useEffect(() => {
    const host = hostRef.current
    try {
      const width = measureScoreRenderWidth(host)
      const palette = resolveAlphaTabThemePalette(host)
      const nextChunks = renderScoreToSvgChunks(alphaTab, score, width, profile, palette)
      setChunks(nextChunks)
      setRenderError(null)
    } catch (err) {
      setChunks([])
      setRenderError(err instanceof Error ? err.message : '악보 SVG 렌더링에 실패했습니다.')
    }
  }, [alphaTab, score, profile, widthTick, themeRevision])

  useEffect(() => {
    const host = hostRef.current
    if (!host) return
    // AlphaTab serializes user score text into SVG; shared scores must not
    // carry script or event-handler markup into the host page.
    host.innerHTML = sanitizeHtml(chunks.join(''))
  }, [chunks])

  if (renderError) {
    return html`
      <div className="rich-code-error" role="alert" data-testid="alphatex-render-error">
        <strong>악보 렌더링 오류:</strong> ${renderError}
      </div>
    `
  }

  return html`
    <div
      ref=${hostRef}
      className=${`rich-code-score${onClickZoom ? ' is-zoomable' : ''}`}
      data-testid="alphatex-score-svg"
      role=${onClickZoom ? 'button' : undefined}
      tabIndex=${onClickZoom ? 0 : undefined}
      aria-label=${onClickZoom ? '악보 크게 보기' : undefined}
      onClick=${onClickZoom}
      onKeyDown=${onClickZoom ? (e: ReactKeyboardEvent) => {
        if (!isUnmodifiedKeyDown(e)) return
        if (e.key !== 'Enter' && e.key !== ' ') return
        e.preventDefault()
        if (!e.repeat) onClickZoom()
      } : undefined}
      title=${onClickZoom ? '클릭하여 악보 확대 보기' : undefined}
    />
  `
}

function SynthTransportBar({
  player,
  label,
}: {
  readonly player: SynthPlayerHookResult
  readonly label?: string
}) {
  const isPlaying = player.status === 'playing'
  const isLoading = player.status === 'loading'
  const hasSeek = player.endTimeMs > 0

  return html`
    <div className="rich-synth-bar" data-testid="alphatab-synth-bar">
      <button
        type="button"
        className="rich-code-btn is-primary"
        disabled=${isLoading}
        onClick=${player.playPause}
        aria-label=${isPlaying ? '일시정지' : '악보 재생'}
      >
        ${isLoading ? '불러오는 중…' : isPlaying ? '⏸ 일시정지' : '▶ 재생'}
      </button>
      <button
        type="button"
        className="rich-code-btn"
        disabled=${player.status === 'idle' || player.status === 'error'}
        onClick=${player.stop}
        aria-label="정지"
      >
        ■ 정지
      </button>
      <input
        type="range"
        className="rich-synth-seek"
        min=${0}
        max=${Math.max(player.endTimeMs, 1)}
        value=${Math.min(player.currentTimeMs, Math.max(player.endTimeMs, 1))}
        disabled=${!hasSeek}
        aria-label="재생 위치"
        onInput=${(e: SyntheticEvent) => {
          const val = Number((e.currentTarget as HTMLInputElement).value)
          if (Number.isFinite(val)) player.seekToMs(val)
        }}
      />
      <span className="rich-synth-time mono">
        ${formatPlaybackTime(player.currentTimeMs)} / ${formatPlaybackTime(player.endTimeMs)}
      </span>
      <button
        type="button"
        className="rich-code-btn mono"
        data-testid="alphatab-speed-btn"
        aria-label=${`재생 속도 ${player.playbackSpeed}배속`}
        onClick=${() => {
          const idx = SCORE_PLAYBACK_SPEEDS.indexOf(player.playbackSpeed)
          const next = SCORE_PLAYBACK_SPEEDS[(idx + 1) % SCORE_PLAYBACK_SPEEDS.length] ?? 1
          player.setPlaybackSpeed(next)
        }}
      >
        ${player.playbackSpeed}x
      </button>
      ${player.tempo !== null && html`
        <span className="rich-synth-badge">♩=${player.tempo}</span>
      `}
      ${label && html`<span className="rich-synth-badge">${label}</span>`}
      ${player.error && html`
        <div className="rich-synth-error" role="alert" data-testid="alphatab-synth-error">
          ${player.error}
        </div>
      `}
    </div>
  `
}

/* ─── 1. AlphaTex Code Block Viewer ─── */

export interface AlphaTexScoreViewProps {
  readonly source: string
  readonly showSourceToggle?: boolean
}

const PROFILE_OPTIONS: ReadonlyArray<{ readonly id: ScoreProfileChoice; readonly label: string }> = [
  { id: 'score-tab', label: '악보+탭' },
  { id: 'tab', label: '탭' },
  { id: 'score', label: '악보' },
]

export function AlphaTexScoreView({ source, showSourceToggle = true }: AlphaTexScoreViewProps) {
  const [alphaTab, setAlphaTab] = useState<AlphaTabModule | null>(null)
  const [score, setScore] = useState<AlphaTabNs.model.Score | null>(null)
  const [parseError, setParseError] = useState<AlphaTexDiagnosticSummary | null>(null)
  const [loading, setLoading] = useState(true)
  const [profile, setProfile] = useState<ScoreProfileChoice>('score-tab')
  const [zoomOpen, setZoomOpen] = useState(false)
  const zoomButton = useRef<HTMLButtonElement>(null)
  const { feedback: copyFeedback, copy: copySource } = useCopyFeedback()
  const copiedSource = copyFeedback?.ok === true

  useEffect(() => {
    let active = true
    setLoading(true)
    setParseError(null)
    setScore(null)

    void loadAlphaTab()
      .then((mod) => {
        if (!active) return
        setAlphaTab(mod)
        try {
          const parsed = parseAlphaTexScore(mod, source)
          if (!active) return
          setScore(parsed)
          setProfile(pickDefaultScoreProfile(parsed))
          setParseError(null)
        } catch (err) {
          if (!active) return
          setScore(null)
          setParseError(formatAlphaTexError(err))
        }
      })
      .catch((err) => {
        if (!active) return
        setParseError(formatAlphaTexError(err))
      })
      .finally(() => {
        if (active) setLoading(false)
      })

    return () => {
      active = false
    }
  }, [source])

  const midiProvider = useMemo(
    () => (score && alphaTab ? () => buildMidiFileFromScore(alphaTab, score) : null),
    [score, alphaTab],
  )
  const player = useMidiSynthPlayer(midiProvider, alphaTab, score?.tempo ?? null, score)
  const scoreTitle = score?.title?.trim() || 'AlphaTex 악보'
  const trackCountLabel = score && score.tracks.length > 0 ? `${score.tracks.length} 트랙` : undefined

  if (loading) {
    return html`
      <div className="rich-code-card" data-kind="alphatex" data-testid="alphatex-card">
        <div className="rich-code-loading">악보 렌더링 준비 중…</div>
      </div>
    `
  }

  if (parseError || !score || !alphaTab) {
    return html`
      <div className="rich-code-card is-error" data-kind="alphatex" data-testid="alphatex-error-card">
        <div className="rich-code-toolbar">
          <span className="rich-code-badge">ALPHATEX · 오류</span>
        </div>
        <div className="rich-code-error" role="alert">
          <div><strong>AlphaTex 구문 오류:</strong> ${parseError?.message ?? '악보를 해석하지 못했습니다.'}</div>
          ${parseError && parseError.details.length > 0 && html`
            <ul className="rich-code-error-list mono">
              ${parseError.details.map((line, i) => html`<li key=${i}>${line}</li>`)}
            </ul>
          `}
        </div>
        <pre className="rich-code-source-fallback" tabIndex=${0} role="region" aria-label="AlphaTex 원본 소스"><code>${source}</code></pre>
      </div>
    `
  }

  return html`
    <div className="rich-code-card" data-kind="alphatex" data-testid="alphatex-card">
      <div className="rich-code-toolbar">
        <div className="rich-code-toolbar-left">
          <span className="rich-code-badge">ALPHATEX</span>
          ${score.title && html`<span className="rich-code-title">${score.title}</span>`}
        </div>
        <div className="rich-code-toolbar-right">
          <${MusicOpenButton} label="편곡 사본 열기" name=${scoreTitle} fallbackExtension=".gp" epoch=${sessionEpoch.value}
            bytes=${() => new alphaTab.exporter.Gp7Exporter().export(score, new alphaTab.Settings())} />
          <div className="rich-code-segmented" role="group" aria-label="악보 표시 형식">
            ${PROFILE_OPTIONS.map((opt) => html`
              <button
                key=${opt.id}
                type="button"
                className=${`rich-code-seg-btn${profile === opt.id ? ' is-active' : ''}`}
                aria-pressed=${profile === opt.id ? 'true' : 'false'}
                onClick=${() => setProfile(opt.id)}
              >
                ${opt.label}
              </button>
            `)}
          </div>
          <button
            type="button"
            className="rich-code-btn"
            data-testid="alphatex-copy-source"
            onClick=${() => { void copySource('default', source) }}
          >
            ${copiedSource ? '복사됨' : '원본 복사'}
          </button>
          <button
            type="button"
            className="rich-code-btn"
            ref=${zoomButton}
            ...${previewTrigger(() => setZoomOpen(true))}
            aria-label="악보 확대 보기"
          >
            확대
          </button>
        </div>
      </div>

      <${SynthTransportBar} player=${player} label=${trackCountLabel} />

      <${ScoreSvgSurface}
        alphaTab=${alphaTab}
        score=${score}
        profile=${profile}
        onClickZoom=${() => zoomButton.current?.click()}
      />

      ${showSourceToggle && html`
        <details className="rich-code-source">
          <summary>원본 AlphaTex 보기</summary>
          <pre><code>${source}</code></pre>
        </details>
      `}

      ${zoomOpen && html`
        <${ChatPreviewModal}
          title=${scoreTitle}
          subtitle=${[trackCountLabel, player.tempo ? `♩=${player.tempo}` : null].filter(Boolean).join(' · ') || undefined}
          onClose=${() => setZoomOpen(false)}
        >
          <div className="rich-code-modal-score">
            <${ScoreSvgSurface} alphaTab=${alphaTab} score=${score} profile=${profile} />
          </div>
        <//>
      `}
    </div>
  `
}

/* ─── 2. Inline SMF / MIDI Attachment Player ─── */

export interface MidiScorePlayerProps {
  readonly bytes: Uint8Array
  readonly title?: string
}

export function MidiScorePlayer({ bytes, title = 'MIDI 오디오' }: MidiScorePlayerProps) {
  const [alphaTab, setAlphaTab] = useState<AlphaTabModule | null>(null)
  const [bundle, setBundle] = useState<ParsedSmfBundle | null>(null)
  const [notationScore, setNotationScore] = useState<AlphaTabNs.model.Score | null>(null)
  const [parseError, setParseError] = useState<string | null>(null)
  const [loading, setLoading] = useState(true)
  const [showNotation, setShowNotation] = useState(false)
  const [profile, setProfile] = useState<ScoreProfileChoice>('score')

  useEffect(() => {
    let active = true
    setLoading(true)
    setParseError(null)
    setBundle(null)
    setNotationScore(null)

    void loadAlphaTab()
      .then((mod) => {
        if (!active) return
        setAlphaTab(mod)
        try {
          const parsed = parseSmfBytes(mod, bytes)
          if (!active) return
          setBundle(parsed)
          if (parsed.notationAlphaTex) {
            try {
              const previewScore = parseAlphaTexScore(mod, parsed.notationAlphaTex)
              setNotationScore(previewScore)
              setProfile('score')
            } catch {
              setNotationScore(null)
            }
          }
          setParseError(null)
        } catch (err) {
          if (!active) return
          setParseError(err instanceof Error ? err.message : 'MIDI 파일을 해석하지 못했습니다.')
        }
      })
      .catch((err) => {
        if (!active) return
        setParseError(err instanceof Error ? err.message : 'MIDI 엔진 로드에 실패했습니다.')
      })
      .finally(() => {
        if (active) setLoading(false)
      })

    return () => {
      active = false
    }
  }, [bytes])

  const midiProvider = useMemo(
    () => (bundle ? () => bundle.midiFile : null),
    [bundle],
  )
  const player = useMidiSynthPlayer(midiProvider, alphaTab, bundle?.tempoBpm ?? null, bundle)
  const trackCount = bundle?.trackCount ?? 0

  if (loading) {
    return html`<div className="rich-code-loading" data-testid="midi-player-loading">MIDI 분석 중…</div>`
  }

  if (parseError || !bundle || !alphaTab) {
    return html`
      <div className="rich-code-error" role="alert" data-testid="midi-player-error">
        MIDI 재생 불가 (${title}): ${parseError ?? '알 수 없는 오류'}
      </div>
    `
  }

  return html`
    <div className="att-midi-player" data-testid="midi-player">
      <${SynthTransportBar}
        player=${player}
        label=${trackCount > 0 ? `${trackCount} 트랙` : undefined}
      />
      ${notationScore && html`
        <div className="att-midi-actions">
          <button
            type="button"
            className="rich-code-btn"
            aria-expanded=${showNotation ? 'true' : 'false'}
            onClick=${() => setShowNotation((v) => !v)}
          >
            ${showNotation ? '악보 숨기기' : '악보 보기'}
          </button>
          ${showNotation && html`
            <div className="rich-code-segmented" role="group" aria-label="MIDI 악보 형식">
              ${PROFILE_OPTIONS.map((opt) => html`
                <button
                  key=${opt.id}
                  type="button"
                  className=${`rich-code-seg-btn${profile === opt.id ? ' is-active' : ''}`}
                  aria-pressed=${profile === opt.id ? 'true' : 'false'}
                  onClick=${() => setProfile(opt.id)}
                >
                  ${opt.label}
                </button>
              `)}
            </div>
          `}
        </div>
      `}
      ${showNotation && notationScore && html`
        <${ScoreSvgSurface} alphaTab=${alphaTab} score=${notationScore} profile=${profile} />
      `}
    </div>
  `
}
