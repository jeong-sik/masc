import { gpTree } from './gp-tree.mjs'
import { assignHarmony, bindHarmony, harmonyOf } from './gp-harmony-edit.mjs'
import { bindMix, mixOf } from './gp-mix-edit.mjs'
import { mixPath, readMix } from '../score-mix.mjs'
import { parseAlphaTex } from './score-formats.mjs'
import { keepSimileSources } from './gp-simile-links.mjs'
import { hasXmlOpening, sourceHeadings } from './musicxml-header.mjs'
import { scorePerformance } from '../score-performance.mjs'
import { exportMidiSource } from '../midi-source.mjs'

const encoder = new TextEncoder()
const decoder = new TextDecoder('utf-8', { fatal: true })
const xmlOf = bytes => gpTree(new DOMParser().parseFromString(decoder.decode(bytes), 'application/xml'))
const bytesOf = doc => encoder.encode(new XMLSerializer().serializeToString(doc))
const viewFiles = ['Content/PartConfiguration', 'Content/LayoutConfiguration']
function trackViews(files) {
  const views = {}
  for (const key of viewFiles) if (Object.hasOwn(files, key)) views[key] = files[key].slice()
  return Object.seal(views)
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
  const input = typeof source === 'string'
    ? parseAlphaTex(engine, source) : converted ? read(source) : null
  if (converted && typeof source !== 'string' && (packed || hasXmlOpening(source)))
    sourceHeadings(input, source, packed?.files)
  const original = converted ? new engine.exporter.Gp7Exporter().export(input) : source
  const { files, entries } = converted ? unpack(original, zip, limit) : packed
  if (entries.length !== 1) throw new Error('GP 파일에는 편집할 악보가 하나 있어야 합니다.')
  const path = entries[0]
  const before = [], after = []
  let serial = 0, saved = 0
  function snapshot(bytes, tree, id, views, settings) {
    const score = read(bytes)
    if (score.masterBars.length !== tree.masters.length || score.tracks.length !== tree.order.length)
      throw new Error('다시 연 악보에서 마디나 트랙 수가 달라졌습니다.')
    const mix = readMix(settings, tree.order.length, tree.masters.length)
    bindMix(tree, mix)
    return { archiveId, tree, bytes, score, id, views, mix }
  }
  function initial(id, choices) {
    return snapshot(original, bindHarmony(xmlOf(files[path]), choices), id, trackViews(files), files[mixPath])
  }
  let state = initial(0, harmony)
  if (input && (input.masterBars.length !== state.score.masterBars.length || input.tracks.length !== state.score.tracks.length))
    throw new Error('GP로 옮기는 동안 마디나 트랙 수가 달라졌습니다. 원본을 확인하세요.')

  function candidate(xml, id, views, choices, mix) {
    const tree = bindHarmony(xmlOf(xml), choices)
    const packed = { ...files, ...views, [path]: xml }
    if (mix.length) packed[mixPath] = encoder.encode(JSON.stringify(mix))
    else delete packed[mixPath]
    const total = Object.values(packed).reduce((n, file) => n + file.byteLength, 0)
    if (total > limit) throw new Error('편집한 악보가 다시 열 수 있는 크기를 넘습니다.')
    // alphaTab inflates every entry, even ones it doesn't use. Its decoder
    // requires both branches of a distance tree. Tiny JSON records can
    // legitimately have only one distance code, so store them verbatim.
    const settings = packed[mixPath]
    if (settings) packed[mixPath] = [settings, { level: 0 }]
    const bytes = zip.zipSync(packed)
    return snapshot(bytes, tree, id, views, settings)
  }
  function checkpoint() {
    return { id: state.id, compressed: state.bytes === original ? null : zip.deflateSync(bytesOf(state.tree.doc)),
      views: state.views, choices: harmonyOf(state.tree), mix: state.mix }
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
    const next = entry.compressed === null ? initial(entry.id, entry.choices)
      : candidate(zip.inflateSync(entry.compressed), entry.id, entry.views, entry.choices, entry.mix)
    destination.push(checkpoint())
    source.pop()
    state = next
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
    // An edit only sees a private copy. Don't consume an undo slot or replace
    // the redo chain until both the GP reader and the edit agree on the file.
    edit(operation) {
      const change = keepSimileSources(operation, engine.model)
      const draft = bindHarmony(gpTree(state.tree.doc.cloneNode(true)), harmonyOf(state.tree))
      bindMix(draft, state.mix)
      const views = trackViews(state.views)
      const check = change(draft, state.score, views, archiveId, engine)
      const next = candidate(bytesOf(draft.doc), serial + 1, views, harmonyOf(draft), mixOf(draft))
      check?.(next)
      commit(next)
    },
    performance({ listen = false, part } = {}) {
      const score = read(state.bytes)
      let tracks
      if (part !== undefined) tracks = [part]
      else if (listen) {
        const solo = score.tracks.some(t => t.playbackInfo.isSolo)
        tracks = score.tracks.flatMap(({ playbackInfo: info }, index) =>
          !info.isMute && (!solo || info.isSolo) ? [index] : [])
        if (!tracks.length) throw new Error('들을 트랙의 음소거를 해제하세요.')
      }
      const { midi, bars } = scorePerformance(engine, { score, settings: new engine.Settings() },
        { preserveSilentTracks: true, tracks, mix: state.mix })
      return { bars, bytes: exportMidiSource(midi) }
    },
  }
}
