import { readScaleRows, scalePath, scaleRows } from './gp-scale-data.mjs'
import { refreshTimers } from './gp-notation-timer.mjs'
import { measureKeys } from './gp-backing-time.mjs'
import { concertSignature } from './gp-concert-key.mjs'
import { gpTree, sameGpXml } from './gp-tree.mjs'
import { editPitched, writePitched } from './gp-pitched-xml.mjs'
import { inputPath, restorePitched, studioGp } from './gp-staff-input.mjs'
import { trackViews } from './gp-track-views.mjs'
import { assignHarmony, bindHarmony, harmonyOf } from './gp-harmony-edit.mjs'
import { bindMix, mixOf } from './gp-mix-edit.mjs'
import { mixPath, readMix } from '../score-mix.mjs'
import { decodeExpression, expressionPath, scoreExpression } from '../score-expression.mjs'
import { bindExpression, expressionRows } from './gp-expression.mjs'
import { GpBinarySource, parseAlphaTex } from './score-formats.mjs'
import { keepSimileSources } from './gp-simile-links.mjs'
import { checkPickup } from './gp-pickup.mjs'
import { hasXmlOpening, sourceHeadings } from './musicxml-header.mjs'
import { scorePerformance } from '../score-performance.mjs'
import { exportMidiSource } from '../midi-source.mjs'

const encoder = new TextEncoder()
const decoder = new TextDecoder('utf-8', { fatal: true })
const xmlOf = (bytes, parts) => gpTree(new DOMParser().parseFromString(decoder.decode(bytes), 'application/xml'), parts)
const bytesOf = doc => encoder.encode(new XMLSerializer().serializeToString(doc))
const hasExpression = ({ notes, drums, tracks }) => notes.length || drums.length || tracks.length

function studioEntries({ mix, diagrams, expression }) {
  return [[mixPath, mix.length ? mix : null], [scalePath, diagrams.length ? diagrams : null],
    [expressionPath, hasExpression(expression) ? expression : null]]
}

function unpack(bytes, zip, limit) {
  const paths = new Set()
  let total = 0
  const files = zip.unzipSync(bytes, {
    filter({ name, originalSize }) {
      if (paths.has(name) || Object.hasOwn(Object.prototype, name) || name.split('/').includes('..'))
        throw new Error('GP 파일에 중복되거나 사용할 수 없는 항목이 있습니다.')
      total += originalSize
      if (total > limit) throw new Error('압축을 푼 악보가 읽기 한도를 넘습니다.')
      paths.add(name)
      return true
    },
  })
  return { files, entries: [...paths].filter(name => name.split('/').at(-1) === 'score.gpif') }
}

// Keep unfamiliar GPIF elements, fonts, audio, and stylesheet files. Passing
// every edition through a fresh GP7 exporter would rebuild these from scratch.
export function openGpArchive(source, { engine, zip, harmony = new Map() }) {
  const archiveId = Symbol('GP')
  const limit = new engine.Settings().importer.maxDecodingBufferSize
  const read = bytes => engine.importer.ScoreLoader.loadScoreFromBytes(bytes, new engine.Settings())
  const packed = source[0] === 0x50 && source[1] === 0x4b ? unpack(source, zip, limit) : null
  const converted = !packed || (!packed.entries.length && Object.hasOwn(packed.files, 'META-INF/container.xml'))
  let input
  if (source instanceof GpBinarySource) input = source.read(engine).score
  else if (typeof source === 'string') input = parseAlphaTex(engine, source)
  else if (converted) {
    input = read(source)
    if (packed || hasXmlOpening(source)) sourceHeadings(input, source, packed?.files)
  }
  const original = converted ? studioGp(engine, zip, input) : source
  const { files, entries } = converted ? unpack(original, zip, limit) : packed
  if (entries.length !== 1) throw new Error('GP 파일에는 편집할 악보가 하나 있어야 합니다.')
  const path = entries[0]
  const before = [], after = []
  let serial = 0, saved = 0
  function playable(bytes, input) {
    const score = read(bytes)
    restorePitched(engine, score, input)
    return score
  }
  function snapshot(bytes, tree, id, views, entries) {
    const score = read(bytes)
    const input = entries[inputPath]
    editPitched(engine, score, tree, input)
    if (score.masterBars.length !== tree.masters.length || score.tracks.length !== tree.order.length)
      throw new Error('다시 연 악보에서 마디나 트랙 수가 달라졌습니다.')
    readScaleRows(tree, entries[scalePath])
    const mix = readMix(entries[mixPath], tree.order.length, tree.masters.length)
    bindMix(tree, mix)
    const { rows: expression } = scoreExpression(engine, score, decodeExpression(entries[expressionPath]))
    bindExpression(tree, score, expression)
    if (hasExpression(expression)) {
      // Check performed positions (including graces, jumps and overlaps)
      // before committing a copy. The generator writes back to its score.
      scorePerformance(engine, { score: playable(bytes, input), settings: new engine.Settings() },
        { mix, expression, preserveSilentTracks: true })
    }
    return { archiveId, tree, bytes, score, id, views, mix, expression, input }
  }
  function initial(id, choices, parts, keys) {
    const tree = bindHarmony(xmlOf(files[path], parts), choices)
    return { ...snapshot(original, tree, id, trackViews(files, path), files), gpif: files[path],
      measureKeys: keys ?? measureKeys(tree)() }
  }
  let state = initial(0, harmony)
  if (input && (input.masterBars.length !== state.score.masterBars.length || input.tracks.length !== state.score.tracks.length))
    throw new Error('GP로 옮기는 동안 마디나 트랙 수가 달라졌습니다. 원본을 확인하세요.')
  if (source instanceof GpBinarySource && (input.title !== state.score.title || input.artist !== state.score.artist ||
      input.tracks.some((track, index) => track.name !== state.score.tracks[index].name)))
    throw new Error('GP 사본에서 제목, 아티스트 또는 트랙 이름이 달라졌습니다. 원본을 확인하세요.')

  // Compare the editor's own projection, not the formatting, extra fields
  // or order of a file's JSON. Even an explicit empty entry is an attachment.
  const originalSettings = new Map()
  for (const [name, rows] of studioEntries({ mix: state.mix, diagrams: scaleRows(state.tree),
    expression: expressionRows(state.tree) })) {
    if (files[name]) originalSettings.set(name, JSON.stringify(rows))
  }

  function candidate(xml, detail, previous) {
    const { id, views, choices, savedXml } = detail
    const tree = bindHarmony(xmlOf(xml, detail.parts ?? previous.tree.parts), choices)
    const packed = { ...files, [path]: xml }
    delete packed[inputPath]
    for (const [key, bytes] of Object.entries(views ?? {})) if (bytes) packed[key] = bytes
    const extra = {}
    // alphaTab inflates every entry, even ones it doesn't use. Its decoder
    // requires both branches of a distance tree. Tiny JSON records can
    // legitimately have only one distance code, so store them verbatim.
    for (const [name, rows] of studioEntries(detail)) {
      const json = JSON.stringify(rows)
      if (originalSettings.get(name) === json) packed[name] = extra[name] = files[name]
      else if (rows) packed[name] = extra[name] = encoder.encode(json)
      else delete packed[name]
    }
    // An untouched GPIF (including undo) still has its exported fingerings.
    // Reopen it with the same keyboard addresses as the saved file.
    if (detail.input) packed[inputPath] = extra[inputPath] = detail.input
    const total = Object.values(packed).reduce((n, file) => n + file.byteLength, 0)
    if (total > limit) throw new Error('편집한 악보가 다시 열 수 있는 크기를 넘습니다.')
    for (const [name, data] of Object.entries(extra)) packed[name] = [data, { level: 0 }]
    // Rebuild the ZIP from the saved XML and shared attachments on undo.
    // Use the edit time for every entry, including the central directory.
    const pack = () => zip.zipSync(packed, { mtime: detail.modified })
    const next = snapshot(pack(), tree, id, views, extra)
    if (!savedXml && previous && refreshTimers(tree, next.score, engine, previous))
      return candidate(bytesOf(tree.doc), { ...detail, input: undefined, parts: tree.parts, diagrams: scaleRows(tree) })
    // A native GP may have an unfretted staff without a Studio input file.
    // Re-encode positions only when the editor supplied new logical XML.
    const pitched = savedXml ? null : writePitched(engine, zip, next)
    if (pitched) {
      if (total - xml.length + pitched.xml.length + pitched.input.length > limit)
        throw new Error('GP 운지를 포함한 악보가 읽기 한도를 넘습니다.')
      packed[path] = pitched.xml
      packed[inputPath] = [pitched.input, { level: 0 }]
      next.input = pitched.input
      next.bytes = pack()
      pitched.verify(next.bytes)
    }
    return { ...next, gpif: packed[path], measureKeys: detail.measureKeys, modified: detail.modified }
  }
  function checkpoint() {
    return { id: state.id, compressed: state.bytes === original ? null : zip.deflateSync(state.gpif),
      parts: state.tree.parts, views: state.views, choices: harmonyOf(state.tree), mix: state.mix, measureKeys: state.measureKeys,
      diagrams: scaleRows(state.tree), expression: expressionRows(state.tree), modified: state.modified,
      savedXml: true, input: state.input }
  }
  function commit(next) {
    before.push(checkpoint())
    after.length = 0
    serial = next.id
    state = next
  }
  function restore(source, destination) {
    const entry = source.at(-1)
    if (!entry) return
    const next = entry.compressed === null ? initial(entry.id, entry.choices, entry.parts, entry.measureKeys)
      : candidate(zip.inflateSync(entry.compressed), entry)
    destination.push(checkpoint())
    source.pop()
    state = next
  }
  // An edit only sees a private copy. Don't consume an undo slot or replace
  // the redo chain until both the GP reader and the edit agree on the file.
  function prepare(operation) {
    const change = keepSimileSources(operation, engine.model)
    const initialState = state
    const draft = bindHarmony(gpTree(state.tree.doc.cloneNode(true)), harmonyOf(state.tree))
    bindMix(draft, state.mix)
    for (const [id, diagram] of state.tree.diagrams) draft.diagrams.set(id, diagram)
    for (const [id, sound] of state.tree.noteSound) draft.noteSound.set(id, sound)
    for (const [id, kit] of state.tree.drumMix) draft.drumMix.set(id, kit)
    for (const [id, style] of state.tree.interpretation) draft.interpretation.set(id, style)
    const views = trackViews(state.views, path)
    const keys = measureKeys(draft, state.measureKeys)
    const check = change(draft, state.score, views, archiveId, engine)
    // A stylesheet or part flag can change without touching the GPIF.
    // Retain its original declaration, CDATA and whitespace in that case.
    const unchanged = sameGpXml(draft.doc, state.tree.doc)
    const xml = unchanged ? state.gpif : bytesOf(draft.doc)
    const next = candidate(xml, { id: serial + 1, modified: Date.now(), views, measureKeys: keys(),
      savedXml: unchanged, input: unchanged ? state.input : undefined,
      choices: harmonyOf(draft), mix: mixOf(draft), diagrams: scaleRows(draft), expression: expressionRows(draft) }, state)
    checkPickup(state.score, next)
    check?.(next)
    return () => {
      if (state !== initialState) throw new Error('악보가 바뀌었습니다. 변경할 내용을 다시 확인하세요.')
      commit(next)
    }
  }
  return {
    converted,
    get current() { return state },
    get dirty() { return state.id !== saved },
    get canUndo() { return before.length > 0 },
    get canRedo() { return after.length > 0 },
    saved(id) { saved = id },
    undo() { restore(before, after) },
    redo() { restore(after, before) },
    setHarmony(span, choice) {
      // This changes the Studio sheet alone. Leave even the original GP ZIP
      // bytes untouched when there is no change to a note or layout.
      const tree = bindHarmony({ ...state.tree, harmony: new WeakMap() }, harmonyOf(state.tree))
      assignHarmony(span, choice)(tree)
      commit({ ...state, tree, id: serial + 1 })
    },
    prepare,
    edit(change) { prepare(change)() },
    performance({ listen = false, part, backing = false } = {}) {
      const score = playable(state.bytes, state.input)
      let tracks, lookup
      if (part !== undefined) tracks = [part]
      else if (listen) {
        const solo = score.tracks.some(t => t.playbackInfo.isSolo)
        tracks = score.tracks.flatMap(({ playbackInfo: info }, index) =>
          !info.isMute && (!solo || info.isSolo) ? [index] : [])
        if (!tracks.length && !backing) throw new Error('들을 트랙의 음소거를 해제하세요.')
      }
      const { midi, bars } = scorePerformance(engine, { score, settings: new engine.Settings() }, {
        preserveSilentTracks: true, tracks, mix: state.mix, expression: state.expression,
        concertKeyAtBar(index) {
          const value = concertSignature(state.tree.masters[index])
          return value && { fifths: value.fifths, minor: Number(value.key.scale === 'minor') }
        },
        onTickLookup(table, shift) { lookup = { table, shift } },
      })
      return { bars, bytes: exportMidiSource(midi), lookup }
    },
  }
}
