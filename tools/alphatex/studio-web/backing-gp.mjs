import { scorePerformance } from '../score-performance.mjs'
import { alignmentOf } from './backing-track-grid.mjs'
import { packGp, sameBytes, unpackGp } from './backing-gp-archive.mjs'
import { gpClock, readMarkers, writtenPoints } from './backing-gp-points.mjs'
import { attr, child, children, field, one, textOf } from './gp-tree.mjs'

// The alphaTab score retains the embedded bytes, not the source path or
// filename. Name the download after its container and never transcode it.
function container(bytes) {
  if (bytes.length < 12) return undefined
  const tag = (start, end) => String.fromCharCode(...bytes.subarray(start, end))
  const first = tag(0, 4)
  if (['RIFF', 'RF64', 'RIFX', 'BW64'].includes(first) && tag(8, 12) === 'WAVE') return 'wav'
  if (first === 'FORM' && ['AIFF', 'AIFC'].includes(tag(8, 12))) return 'aiff'
  if (first === 'fLaC') return 'flac'
  if (first === 'OggS') return 'ogg'
  if (tag(4, 8) === 'ftyp') return 'm4a'
  // ADTS has the same leading sync bits but reserves the MPEG layer field.
  const mpeg = bytes[0] === 0xff && (bytes[1] & 0xe0) === 0xe0 &&
    (bytes[1] & 0x18) !== 0x08 && (bytes[1] & 0x06) !== 0
  if (tag(0, 3) === 'ID3' || mpeg) return 'mp3'
  return undefined
}

export function embeddedAudio(score) {
  if (!score.backingTrack) return null
  const audio = score.backingTrack.rawAudioFile
  if (!(audio instanceof Uint8Array) || !audio.length) throw new Error('GP 반주에 포함된 오디오 파일을 찾을 수 없습니다.')
  return { bytes: new Uint8Array(audio), name: 'backing-track.' + (container(audio) ?? 'bin') }
}

export function embeddedBacking(score, bars) {
  const file = embeddedAudio(score)
  if (!file) return null
  const markers = readMarkers(score, bars)
  // The editor can start an unaligned recording at zero. Verification of
  // a newly saved point must still distinguish it from no point at all.
  if (!markers.length) markers.push({ bar: 1, seconds: 0 })
  return { ...file, markers }
}

function single(parent, tag) {
  const nodes = children(parent, tag)
  if (nodes.length > 1) throw new Error('GP 악보의 ' + tag + ' 항목이 겹쳐 반주를 넣을 수 없습니다.')
  return nodes[0]
}

function assetSlot(bundle) {
  const { root } = bundle.tree
  const assets = single(root, 'Assets'), master = single(root, 'MasterTrack')
  const automations = single(master, 'Automations')
  if (one(root, 'BackingTrack') || single(root, 'AudioTracks')?.childElementCount)
    throw new Error('기존 GP의 반주나 외부 연결은 덮어쓸 수 없습니다. 반주가 없는 원본을 고르세요.')
  if (children(automations, 'Automation').some(event => textOf(event, 'Type').trim() === 'SyncPoint'))
    throw new Error('기존 반주 동기화점이 있는 악보에는 새 반주를 넣을 수 없습니다.')
  const used = new Set()
  for (const item of children(assets, 'Asset')) {
    const id = attr(item, 'id')
    const embedded = single(item, 'EmbeddedFilePath')
    if (!id.trim() || used.has(id) || embedded &&
        (embedded.textContent.endsWith('/') || !Object.hasOwn(bundle.files, embedded.textContent)))
      throw new Error('기존 GP 첨부 파일의 번호나 경로를 구별할 수 없습니다.')
    used.add(id)
  }
  // Do not satisfy a previously unresolved reference in another table.
  for (const ref of root.getElementsByTagName('AssetId')) used.add(ref.textContent.trim())
  let id = 0
  while (used.has(String(id))) id++
  return { assets, master, id: String(id) }
}

function readScore(bytes, engine) {
  try {
    return engine.importer.ScoreLoader.loadScoreFromBytes(bytes, new engine.Settings())
  } catch (cause) {
    throw new Error('반주를 담을 GP 기보를 다시 읽을 수 없습니다.', { cause })
  }
}

// Use the pinned GP writer to produce the channel strip and modified
// tempos. Its rebuilt score and files never replace the musician's own.
function audioNodes(score, points, engine, zip, limit) {
  score.applyFlatSyncPoints(points)
  score.backingTrack = new engine.model.BackingTrack()
  // Only ask for the metadata here. packGp writes the recording once.
  score.backingTrack.rawAudioFile = new Uint8Array()
  const data = new engine.exporter.Gp7Exporter().export(score)
  const { root } = unpackGp(data, zip, limit).tree
  const track = one(root, 'BackingTrack')
  const asset = one(one(root, 'Assets'), 'Asset')
  const timeline = one(one(root, 'MasterTrack'), 'Automations')
  const events = children(timeline, 'Automation').filter(event => textOf(event, 'Type') === 'SyncPoint')
  if (!track || !asset || events.length !== points.length)
    throw new Error('GP 반주나 동기화점을 기록할 수 없습니다.')
  // The writer truncates the initial padding to integer frames. Set every
  // offset relative to the same rounded frame, including a negative pickup.
  field(track, 'FramePadding', -points[0].frame)
  const ordered = points.toSorted((a, b) =>
    a.barIndex - b.barIndex || a.barOccurence - b.barOccurence || a.barPosition - b.barPosition)
  for (const [i, event] of events.entries()) {
    const point = ordered[i], value = one(event, 'Value')
    const bpm = Number(textOf(value, 'ModifiedTempo'))
    if (!Number.isFinite(bpm) || bpm <= 0 || textOf(value, 'BarIndex') !== String(point.barIndex) ||
        textOf(value, 'BarOccurrence') !== String(point.barOccurence) ||
        textOf(event, 'Position') !== String(point.barPosition))
      throw new Error('GP의 동기화점과 반복 차수를 확인할 수 없습니다.')
    field(value, 'FrameOffset', point.frame - points[0].frame)
  }
  return { root, track, asset, events }
}

function upgradeHeader(root, sample) {
  // GP7 has no audio lane. Only the GPIF writer metadata changes to GP8.
  // The outer container's VERSION stays as it was in the source ZIP.
  const version = single(root, 'GPVersion')
  version.textContent = textOf(sample, 'GPVersion')
  const revision = single(root, 'GPRevision'), source = one(sample, 'GPRevision')
  if (revision) {
    for (const key of ['required', 'recommended']) revision.setAttribute(key, attr(source, key))
    revision.textContent = source.textContent
  } else root.insertBefore(root.ownerDocument.importNode(source, true), version.nextSibling)
  const encoding = single(root, 'Encoding')
  if (encoding) field(encoding, 'EncodingDescription', textOf(one(sample, 'Encoding'), 'EncodingDescription'))
}

function attach(bundle, slot, sample, name) {
  const { doc, root } = bundle.tree
  const { master, assets, id } = slot
  if (bundle.version === 7) upgradeHeader(root, sample.root)
  const track = doc.importNode(sample.track, true), asset = doc.importNode(sample.asset, true)
  const stem = textOf(asset, 'EmbeddedFilePath')
  let path = stem, suffix = 1
  while (!bundle.free(path)) path = stem + '-' + suffix++
  one(asset, 'EmbeddedFilePath').replaceChildren(doc.createCDATASection(path))
  asset.setAttribute('id', id)
  field(track, 'AssetId', id)
  one(track, 'Name').replaceChildren(doc.createCDATASection(name))
  const timeline = child(master, 'Automations')
  for (const event of sample.events) timeline.append(doc.importNode(event, true))
  // alphaTab resolves assets as it reads them, so the reference must
  // precede the table even when the original has reordered GPIF sections.
  const table = assets ?? doc.createElement('Assets')
  if (!assets) root.insertBefore(table, one(root, 'Bars') ?? null)
  const order = Array.from(root.children)
  root.insertBefore(track, order.indexOf(master) < order.indexOf(table) ? master.nextSibling : table)
  table.append(asset)
  return path
}

export function embedBacking(sourceBytes, { engine, zip, bars, markers, bytes, name, duration }) {
  if (!(bytes instanceof Uint8Array) || !bytes.length || !container(bytes))
    throw new Error('GP에 넣을 수 있는 MPEG, M4A, WAV, FLAC, AIFF 또는 OGG 반주를 고르세요.')
  if (typeof name !== 'string' || !name.trim() || /[\\/\p{Cc}\p{Cs}]|\]\]>/u.test(name))
    throw new Error('폴더 경로 없이 반주 파일 이름을 확인하세요.')
  const settings = new engine.Settings(), limit = settings.importer.maxDecodingBufferSize
  const bundle = unpackGp(sourceBytes, zip, limit, bytes.byteLength)
  const slot = assetSlot(bundle)
  const score = readScore(sourceBytes, engine)
  if (score.backingTrack || score.masterBars.some(bar => bar.syncPoints?.length))
    throw new Error('기존 GP 반주와 동기화점을 유지하려면 반주가 없는 원본을 고르세요.')
  const points = writtenPoints(score, bars, markers, duration)
  const played = scorePerformance(engine, { score, settings }, { preserveSilentTracks: true }).bars
  if (played.length !== bars.length || played.some(({ index, tick, end }, i) =>
    index !== bars[i].index || tick !== bars[i].tick || end !== bars[i].end))
    throw new Error('현재 마디와 GP 원본의 연주 순서가 다릅니다. 같은 악보에서 반주를 맞추세요.')
  const sample = audioNodes(score, points, engine, zip, limit)
  const path = attach(bundle, slot, sample, name)
  const copy = packGp(bundle, zip, limit, path, bytes)
  const restored = readScore(copy, engine)
  if (!sameBytes(restored.backingTrack?.rawAudioFile, bytes))
    throw new Error('GP 사본에서 반주 파일을 다시 읽을 수 없습니다.')
  const actual = readMarkers(restored, bars)
  const timeline = { timing: { bars: played }, maxTick: played.at(-1).end }
  const aligned = actual.length === points.length ? alignmentOf(timeline, actual, duration) : null
  if (!aligned || actual.some(({ bar, seconds }, i) =>
    bar !== markers[i].bar || aligned[i].tick !== points[i].tick || Math.round(seconds * gpClock) !== points[i].frame))
    throw new Error('다시 연 GP의 반주 동기화점이 달라 저장을 중단했습니다.')
  return copy
}
