import { constants } from 'node:fs'
import { link, lstat, mkdir, mkdtemp, open, readdir, realpath, rename, rm, writeFile } from 'node:fs/promises'
import { createHash, randomUUID } from 'node:crypto'
import { basename, extname, isAbsolute, join } from 'node:path'
import { checkedAudioEdit, fullAudioEdit, importStudioAudio, renderStudioAudio, zoomStudioAudio } from './studio-audio.mjs'
import { importMidiSource, midiSourceInfo } from './midi-source.mjs'
import { checkedSheet, keepStaves, storedSheet } from './studio-sheet.mjs'
import { copySheet } from './studio-web/gp-harmony.mjs'
import { gpBinaryFile, gpTextEncodings, isPowerTab } from './studio-web/score-formats.mjs'
import { nativeCommand, nativeEntries } from './studio-native.mjs'
import { recordStudioDiagnostic } from './studio-diagnostics.mjs'
import { blankBacking, importBacking, importedNotation } from './studio-import.mjs'
import { applySourceEdits, describePerformance, normalizeParts, normalizeSounds, performanceMidi, trackSounds, validatePartRoutes } from './studio-performance.mjs'
import { cubaseAudioFiles, cubaseProjectArrangement, importCubase } from './studio-cubase.mjs'
import { clipKey, clipWaves, pickedWaves } from './studio-cubase-waves.mjs'
import { cubaseTrackLevels } from './studio-cubase-levels.mjs'

const uuid = /^[\da-f]{8}-[\da-f]{4}-4[\da-f]{3}-[89ab][\da-f]{3}-[\da-f]{12}$/
const directoryName = id => 'studio-' + id
export const fault = (code, message) => Object.assign(new Error(message), { studioCode: code })
const hash = data => createHash('sha256').update(data).digest('hex')

async function directory(path) {
  const info = await lstat(path)
  if (!info.isDirectory()) throw fault('invalid', 'Music Studio requires an owned project directory')
  return realpath(path)
}

async function withOwnedFile(path, read) {
  const file = await open(path, constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK)
  try {
    if (!(await file.stat()).isFile()) throw fault('invalid', 'Expected a regular Studio project file')
    return await read(file)
  } finally { await file.close() }
}

function readOwned(path) { return withOwnedFile(path, file => file.readFile()) }

function nameOf(name) {
  if (typeof name !== 'string' || !name.trim() || basename(name) !== name || /[\x00-\x1f\\/]/u.test(name)) {
    throw fault('invalid', 'Choose a file name without a path')
  }
  return name
}
function originalBytes(value) {
  if (typeof value !== 'string' || !value.length) throw fault('invalid', 'Choose a nonempty file')
  const bytes = Buffer.from(value, 'base64')
  if (bytes.toString('base64') !== value) throw fault('invalid', 'Invalid file encoding')
  return bytes
}
async function loadMetadata(root, id) {
  if (typeof id !== 'string' || !uuid.test(id)) throw fault('invalid', 'Invalid Studio project ID')
  const folder = await directory(join(root, directoryName(id)))
  const info = JSON.parse(await readOwned(join(folder, 'info.json')))
  if (info.id !== id || !['gp', 'midi', 'phrase', 'dawproject', 'audio', 'cubase'].includes(info.kind) || typeof info.title !== 'string') {
    throw fault('invalid', 'Invalid Studio project metadata')
  }
  if (info.gpEncoding !== undefined && (info.kind !== 'gp' || typeof info.sourceName !== 'string' ||
      !gpBinaryFile(info.sourceName) || !gpTextEncodings.has(info.gpEncoding)))
    throw fault('invalid', '저장된 GP 문자셋을 확인하세요.')
  return { folder, info }
}

export async function studioList(projectRoot) {
  let root
  try { root = await directory(projectRoot) }
  catch (error) { if (error.code === 'ENOENT') return []; throw error }
  const projects = await nativeEntries(root)
  for (const item of await readdir(root, { withFileTypes: true })) {
    if (!item.isDirectory() || !item.name.startsWith('studio-')) continue
    const id = item.name.slice(7)
    if (!uuid.test(id)) continue
    const { info } = await loadMetadata(root, id)
    // A Cubase project is matched again by the file name it was first put in under.
    projects.push({ id, kind: info.kind, title: info.title, ...(info.kind === 'cubase' ? { sourceName: info.sourceName } : {}) })
  }
  return projects.sort((a, b) => a.title.localeCompare(b.title) || a.id.localeCompare(b.id))
}

// A Cubase project keeps each imported CPR under its own hash with the MIDI
// made from it and the name and warnings it came with, so every revision
// names the source it was saved against. Its arrangement is read from the
// CPR on each request, so a newer reader is seen by a project imported
// before it.
const cubaseSourceKey = original => hash(original)
const cubaseFiles = ['original', 'backing.mid', 'source.json']
// The folder the project's CPR was last read from, which only the TUI knows.
// The host also looks for clip files in its Audio folder, as Cubase does for
// a moved project. It belongs to the project, like its waveform summaries.
const cprFolderFile = 'cpr-folder.json'
function cprFolderOf(folder) {
  if (folder === undefined) return null
  if (typeof folder !== 'string' || !isAbsolute(folder) || folder.includes('\0')) throw fault('invalid', 'Give the CPR folder as an absolute path')
  return folder
}
// Writes a source unless a complete one is there. Returns whether it wrote one.
async function writeCubaseSource(folder, source) {
  await mkdir(join(folder, 'sources'), { recursive: true, mode: 0o700 })
  const sources = await directory(join(folder, 'sources'))
  const target = join(sources, source.key)
  try {
    await readCubaseSource(folder, source.key)
    return false
  } catch (error) {
    if (error.code !== 'ENOENT' && error.studioCode !== 'invalid') throw error
  }
  // An incomplete or damaged source is replaced.
  await rm(target, { recursive: true, force: true })
  const staging = await mkdtemp(join(sources, '.import-'))
  try {
    await writeFile(join(staging, 'original'), source.original, { mode: 0o600 })
    await writeFile(join(staging, 'backing.mid'), source.backing, { mode: 0o600 })
    await writeFile(join(staging, 'source.json'), JSON.stringify({ name: source.name, warnings: source.warnings }), { mode: 0o600 })
    try { await rename(staging, target) } catch (error) { if (error.code !== 'ENOTEMPTY' && error.code !== 'EEXIST') throw error }
  } finally { await rm(staging, { recursive: true, force: true }) }
  return true
}
async function readCubaseSource(folder, key) {
  if (typeof key !== 'string' || !/^[0-9a-f]{64}$/.test(key)) throw fault('invalid', 'Invalid Cubase source')
  const base = await directory(join(await directory(join(folder, 'sources')), key))
  const [original, backing, meta] = await Promise.all(cubaseFiles.map(name => readOwned(join(base, name))))
  if (hash(original) !== key) throw fault('invalid', 'Damaged Cubase source')
  const { name, warnings } = JSON.parse(meta)
  return { key, original, backing, name, warnings }
}
async function cprFolderRead(folder) {
  try { return JSON.parse(await readOwned(join(folder, cprFolderFile))).folder } catch (error) {
    if (error.code === 'ENOENT') return null
    throw error
  }
}

async function publishProject(root, info, document, { original, backingMidi, waveform, cubase }, markSaveEffect) {
  const staging = await mkdtemp(join(root, '.studio-import-'))
  try {
    if (cubase) await writeCubaseSource(staging, cubase)
    if (cubase?.cprFolder) await writeFile(join(staging, cprFolderFile), JSON.stringify({ folder: cubase.cprFolder }), { mode: 0o600 })
    await writeFile(join(staging, 'info.json'), JSON.stringify(info), { mode: 0o600 })
    await writeFile(join(staging, 'document.json'), document, { mode: 0o600 })
    await link(join(staging, 'document.json'), join(staging, 'revision-' + hash(document)))
    if (original) await writeFile(join(staging, 'original'), original, { mode: 0o600 })
    if (backingMidi) await writeFile(join(staging, 'backing.mid'), backingMidi, { mode: 0o600 })
    if (waveform) await writeFile(join(staging, 'waveform.json'), JSON.stringify(waveform), { mode: 0o600 })
    // An I/O failure during the visible rename may lose its receipt.
    markSaveEffect()
    await rename(staging, join(root, directoryName(info.id)))
  } finally { await rm(staging, { recursive: true, force: true }) }
}

function describeAudio(info, waveform, edit, revision) {
  return { id: info.id, kind: info.kind, title: info.title, revision,
    source: { name: info.sourceName }, audio: { ...waveform, edit } }
}

async function createAudioProject(root, title, sourceName, original, waveform, edit, markSaveEffect) {
  const info = { id: randomUUID(), kind: 'audio', title, sourceName }
  const document = Buffer.from(JSON.stringify({ audioEdit: edit }))
  await publishProject(root, info, document, { original, waveform }, markSaveEffect)
  return describeAudio(info, waveform, edit, hash(document))
}

const storedSounds = sounds => Object.keys(sounds).length ? { sounds } : {}

const textChoice = ({ gpEncoding }) => gpEncoding === undefined ? {} : { gpEncoding }
const projectSource = (info, original) => original === null ? null
  : { name: info.sourceName, data: original.toString('base64'), ...textChoice(info) }

// The library title belongs to the project. Renaming the GP score itself
// would also change the title on printed pages and subsequent exports.
async function copyTitle(root, title) {
  const titles = new Set((await studioList(root)).map(project => project.title))
  for (let number = 1; ; number++) {
    const candidate = title + ' (GP 사본 ' + number + ')'
    if (!titles.has(candidate)) return candidate
  }
}

async function createProject(root, request, fork = null, markSaveEffect) {
  if (request.gpHarmony !== undefined && (fork || request.op !== 'import' || request.gpCopy !== true))
    throw fault('invalid', '기보 사본을 저장할 때만 마디별 음계를 지정할 수 있습니다.')
  const id = randomUUID()
  let sourceName = null, original = null, backing
  if (fork) {
    if (typeof request.title !== 'string' || !request.title.trim()) throw fault('invalid', 'Name the new project')
    sourceName = fork.info.sourceName; original = fork.original
    backing = { ...fork.info, title: request.title.trim(), bytes: Buffer.from(fork.midi.original, 'base64') }
  } else if (request.op === 'new') {
    const title = request.title
    if (typeof title !== 'string' || !title.trim()) throw fault('invalid', 'Name the new project')
    backing = { kind: 'phrase', title: title.trim(), bytes: blankBacking() }
  } else {
    sourceName = nameOf(request.name)
    original = originalBytes(request.data)
    const extension = extname(sourceName)
    if (request.gpCopy !== undefined && (request.gpCopy !== true || extension.toLowerCase() !== '.gp' ||
      original[0] !== 0x50 || original[1] !== 0x4b))
      throw fault('invalid', '기보 사본은 GP 파일로 저장하세요.')
    if (extension.toLowerCase() === '.wav' || extension.toLowerCase() === '.wave') {
      const waveform = await importStudioAudio(original)
      return createAudioProject(root, basename(sourceName, extension), sourceName, original, waveform, fullAudioEdit(waveform.frames), markSaveEffect)
    }
    backing = extension.toLowerCase() === '.cpr' ? await cubaseBacking(sourceName, original, [])
      : await importBacking(sourceName, original, { firstBar: request.firstBar, gpEncoding: request.gpEncoding })
    if (request.gpCopy) backing.title = await copyTitle(root, backing.title)
  }
  // Parse the generated performance before anything becomes visible in the library.
  const source = fork?.midi ?? importMidiSource(backing.bytes)
  const info = { id, kind: backing.kind, title: backing.title, sourceName, ...textChoice(backing),
    ...(backing.firstBar === undefined ? {} : { firstBar: backing.firstBar }),
    ...(backing.warnings ? { warnings: backing.warnings } : {}),
    ...(backing.trackNames ? { trackNames: backing.trackNames, bars: backing.bars } : {}) }
  const notation = storedSheet(request.gpHarmony === undefined ? fork?.sheet : copySheet(request.gpHarmony, backing.bars))
  const projection = describePerformance({ ...info, ...notation }, source, fork?.sounds)
  const parts = fork?.parts ?? (request.op === 'new' ? [firstPart(request.instrument)] : [])
  validatePartRoutes(parts, projection.tracks)
  const cubase = info.kind === 'cubase'
    ? { key: cubaseSourceKey(original), original, backing: backing.bytes,
        cprFolder: fork ? fork.cprFolder : cprFolderOf(request.folder),
        name: sourceName, warnings: backing.warnings ?? [] } : null
  const document = Buffer.from(JSON.stringify({ parts, ...notation, ...storedSounds(trackSounds(projection.tracks)), changes: source.changes, insertions: source.insertions,
    ...(source.orders ? { orders: source.orders } : {}), ...(cubase ? { source: cubase.key } : {}) }))
  const imported = await importedNotation(info, original, backing.gpBytes)
  await publishProject(root, info, document, cubase ? { cubase }
    : { original, backingMidi: info.kind === 'midi' ? null : backing.bytes }, markSaveEffect)
  return { id, title: info.title, kind: info.kind, revision: hash(document), parts, midi: source, ...notation,
    source: projectSource(info, original), ...imported, ...projection }
}

function firstPart(instrument) {
  const part = { id: randomUUID(), channel: 0, notes: [] }
  if (instrument === undefined) return { ...part, name: 'Part 1' }
  if (instrument === 'guitar') return { ...part, name: 'Clean Guitar', program: 27 }
  throw fault('invalid', 'Choose a known starting instrument')
}

async function latestDocument(folder) {
  let bytes = await readOwned(join(folder, 'document.json'))
  // A writer may have published its successor just before exiting, or a late
  // writer may have replaced the fast-path head with an earlier revision.
  for (;;) {
    const parent = hash(bytes)
    let next
    try { next = await readOwned(join(folder, 'next-' + parent)) }
    catch (error) { if (error.code === 'ENOENT') return bytes; throw error }
    if (JSON.parse(next).parent !== parent) throw fault('invalid', 'Damaged Studio revision history')
    bytes = next
  }
}

async function readProject(root, id, historicalRevision) {
  const { folder, info } = await loadMetadata(root, id)
  let bytes = await (historicalRevision === undefined ? latestDocument(folder) : readOwned(join(folder, 'document.json')))
  if (historicalRevision !== undefined && hash(bytes) !== historicalRevision) {
    if (typeof historicalRevision !== 'string' || !/^[0-9a-f]{64}$/.test(historicalRevision)) throw fault('invalid', 'Invalid base revision')
    bytes = await readOwned(join(folder, 'revision-' + historicalRevision))
    if (hash(bytes) !== historicalRevision) throw fault('invalid', 'Invalid saved revision')
  }
  const doc = JSON.parse(bytes)
  if (info.kind === 'audio') {
    const waveform = JSON.parse(await readOwned(join(folder, 'waveform.json')))
    const audioEdit = checkedAudioEdit(doc.audioEdit, waveform.frames)
    return { folder, info, revision: hash(bytes), waveform, audioEdit }
  }
  const cubase = info.kind === 'cubase' ? await readCubaseSource(folder, doc.source) : null
  const original = cubase?.original ?? (info.kind === 'phrase' ? null : await readOwned(join(folder, 'original')))
  const backing = cubase?.backing ?? (info.kind === 'midi' ? original : await readOwned(join(folder, 'backing.mid')))
  const midi = { ...importMidiSource(backing), changes: doc.changes, insertions: doc.insertions, ...(doc.orders ? { orders: doc.orders } : {}) }
  // A Cubase revision shows the name and warnings of the CPR it was saved against.
  const described = cubase ? { ...info, sourceName: cubase.name, warnings: cubase.warnings } : info
  const sheet = doc.sheet === undefined ? null : checkedSheet(doc.sheet, info.kind, midiSourceInfo(midi).timing.ppq)
  return { folder, info: described, revision: hash(bytes), original, midi, sheet, parts: normalizeParts(doc.parts), sounds: normalizeSounds(doc.sounds ?? {}),
    ...(cubase ? { cubaseSource: cubase.key } : {}) }
}

async function cubaseBacking(name, original, reserved) {
  try { return await importCubase(name, original, { reserved }) }
  catch (error) { throw fault('invalid', error.message) }
}

// The tracks of a newer CPR can have other places and channels, so a sound goes
// to the track of the same name: of several, to the one that has its turn in the
// project. A layer the older CPR had no need of sounds like the first layer of
// its track.
function carriedSounds(before, after, layers) {
  const named = tracks => {
    const turns = new Map()
    return tracks.toSorted((a, b) => a.index - b.index).map(track => {
      const turn = turns.get(track.name) ?? 0
      turns.set(track.name, turn + 1)
      return [JSON.stringify([track.name, turn]), track]
    })
  }
  const old = new Map(named(before)), next = named(after)
  const kept = new Map(next.filter(([key]) => old.has(key)).map(([key, { index }]) => [index, old.get(key).sound]))
  return Object.fromEntries(next.map(([, { id, index }]) => [id, kept.get(kept.has(index) ? index : index - layers[index])])
    .filter(([, sound]) => sound))
}

// A Cubase project imported again becomes a new revision of the same project.
// Parts added in Studio stay; the source tracks come from the new CPR.
async function reimportCubase(state, request, markSaveEffect) {
  if (state.info.kind !== 'cubase') throw fault('invalid', 'Import a Cubase project again only into a Cubase project')
  const name = nameOf(request.name)
  if (extname(name).toLowerCase() !== '.cpr') throw fault('invalid', 'Choose a Cubase project file')
  const original = originalBytes(request.data)
  // Source tracks keep clear of the channels the added parts use.
  const backing = await cubaseBacking(name, original, state.parts.map(part => part.channel))
  const midi = importMidiSource(backing.bytes)
  const { tracks } = describePerformance(state.info, midi)
  validatePartRoutes(state.parts, tracks)
  const sounds = carriedSounds(describePerformance(state.info, state.midi, state.sounds).tracks, tracks, backing.layers)
  const key = cubaseSourceKey(original)
  const cprFolder = cprFolderOf(request.folder)
  const wrote = await writeCubaseSource(state.folder, { key, original, backing: backing.bytes, name, warnings: backing.warnings })
  await readCubaseSource(state.folder, key)
  try {
    const revision = await saveDraft(state.folder, state.revision, { parts: state.parts, ...storedSheet(keepStaves(state.sheet, state.parts)), ...storedSounds(sounds), changes: midi.changes, insertions: midi.insertions,
      ...(midi.orders ? { orders: midi.orders } : {}), source: key }, markSaveEffect)
    if (cprFolder) await replaceFile(join(state.folder, cprFolderFile), JSON.stringify({ folder: cprFolder }))
    return revision
  } catch (error) {
    // A source no revision names is removed with the attempt that wrote it.
    if (wrote && error.studioCode === 'conflict') await rm(join(state.folder, 'sources', key), { recursive: true, force: true })
    throw error
  }
}

// The first committed successor permanently identifies which writer won the CAS,
// including when that writer stopped before returning its receipt.
export async function savedArrangementRevision(root, id, revision, partId) {
  if (!/^[0-9a-f]{64}$/.test(revision) || !uuid.test(partId)) throw fault('invalid', 'Invalid arrangement receipt')
  const { folder } = await loadMetadata(await directory(root), id)
  let bytes
  try { bytes = await readOwned(join(folder, 'next-' + revision)) }
  catch (error) { if (error.code === 'ENOENT') return null; throw error }
  const doc = JSON.parse(bytes)
  if (doc.parent !== revision || !Array.isArray(doc.parts)) throw fault('invalid', 'Damaged Studio revision history')
  if (!doc.parts.some(part => part.id === partId)) throw fault('conflict', 'Another editor already saved this revision')
  return hash(bytes)
}

async function saveDraft(folder, expectedRevision, value, markSaveEffect) {
  // Exactly one successor can claim this revision. The successful link is
  // the commit point even if the process exits before updating document.json.
  const temporary = join(folder, '.draft-' + randomUUID())
  const bytes = Buffer.from(JSON.stringify({ ...value, parent: expectedRevision }))
  const revision = hash(bytes)
  try {
    const file = await open(temporary, 'wx', 0o600)
    try { await file.writeFile(bytes); await file.sync() } finally { await file.close() }
    try { await link(temporary, join(folder, 'revision-' + revision)) }
    catch (error) { if (error.code !== 'EEXIST') throw error }
    try { await link(temporary, join(folder, 'next-' + expectedRevision)) }
    catch (error) {
      if (error.code === 'EEXIST') throw fault('conflict', 'Another editor already saved this revision')
      markSaveEffect()
      throw error
    }
    markSaveEffect()
    await rename(temporary, join(folder, 'document.json'))
    return revision
  } finally { await rm(temporary, { force: true }) }
}

async function audioCommand(root, state, request, markSaveEffect) {
  const { folder, info, waveform } = state
  if (['parts', 'edits', 'sounds', 'audibleTracks', 'sheet'].some(field => request[field] !== undefined)) {
    throw fault('invalid', 'Audio projects accept an audioEdit')
  }
  if (request.op === 'waveform') {
    return withOwnedFile(join(folder, 'original'), file => zoomStudioAudio(file, request.startFrame, request.endFrame, waveform))
  }
  const edit = request.audioEdit === undefined ? state.audioEdit : checkedAudioEdit(request.audioEdit, waveform.frames)
  if (request.op === 'export') {
    if (!['wav', 'original'].includes(request.format)) throw fault('invalid', 'Choose WAV or original export')
    const original = await readOwned(join(folder, 'original'))
    if (request.format === 'original') return { name: info.sourceName, data: original.toString('base64') }
    const rendered = await renderStudioAudio(original, edit)
    return { name: info.title.replace(/[\\/]/gu, '-') + '-edited.wav', data: rendered.toString('base64') }
  }
  if (request.op === 'save-as') {
    if (typeof request.title !== 'string' || !request.title.trim()) throw fault('invalid', 'Name the new project')
    const original = await readOwned(join(folder, 'original'))
    return createAudioProject(root, request.title.trim(), info.sourceName, original, waveform, edit, markSaveEffect)
  }
  const revision = request.op === 'save' ? await saveDraft(folder, state.revision, { audioEdit: edit }, markSaveEffect) : state.revision
  return describeAudio(info, waveform, edit, revision)
}

export const publishes = ['new', 'import', 'save', 'save-as', 'reimport']
export async function studioCommand(projectRoot, request) {
  if (!publishes.includes(request?.op)) return dispatch(projectRoot, request)
  // A failed publication syscall or a lost receipt after publication can
  // leave the user's edit visible. Keep the boundary local to this invocation.
  let disposition = 'rejected'
  try {
    return await dispatch(projectRoot, request, () => { disposition = 'unconfirmed' })
  } catch (error) {
    error.studioSaveDisposition = disposition
    throw error
  }
}

async function dispatch(projectRoot, request, markSaveEffect) {
  if (!request || typeof request !== 'object' || Array.isArray(request)) throw fault('invalid', 'Expected a Studio command')
  if (request.firstBar !== undefined && (request.op !== 'import' || !isPowerTab(request.name)))
    throw fault('invalid', '첫 마디 길이는 PowerTab 파일을 처음 열 때만 지정할 수 있습니다.')
  if (request.gpEncoding !== undefined && (request.op !== 'import' || typeof request.name !== 'string' ||
      !gpBinaryFile(request.name) || !gpTextEncodings.has(request.gpEncoding)))
    throw fault('invalid', 'GP3·4·5 파일을 열 때 목록에서 문자셋을 고르세요.')
  if (request.op === 'record-diagnostic') {
    if (Object.keys(request).some(key => !['op', 'event', 'outcome', 'reason'].includes(key))) {
      throw fault('invalid', 'Unexpected Studio diagnostic fields')
    }
    return recordStudioDiagnostic(projectRoot, 'dashboard', request.event, request.outcome, request.reason)
  }
  if (request.op === 'list') return { projects: await studioList(projectRoot) }
  if (['new', 'import'].includes(request.op)) {
    await mkdir(projectRoot, { recursive: true, mode: 0o700 })
    return createProject(await directory(projectRoot), request, null, markSaveEffect)
  }
  if (!['revision', 'open', 'save', 'save-as', 'export', 'waveform', 'reimport', 'arrangement', 'waves', 'put_waves', 'levels'].includes(request.op)) {
    throw fault('invalid', 'Unknown Studio command')
  }
  const root = await directory(projectRoot)
  if (typeof request.id === 'string' && request.id.startsWith('native-')) {
    if (request.sheet != null) throw fault('invalid', '악보 설정을 저장하려면 Studio MIDI 사본을 만드세요.')
    if (request.op === 'waveform' || request.audioEdit !== undefined) throw fault('invalid', 'Audio edits require a WAV project')
    if (request.op === 'reimport') throw fault('invalid', 'Import a Cubase project again only into a Cubase project')
    if (request.op === 'arrangement') throw fault('invalid', 'Arrangement events are kept for Cubase projects')
    if (['waves', 'put_waves', 'levels'].includes(request.op)) throw fault('invalid', 'Waveform summaries are kept for Cubase projects')
    return nativeCommand(root, request, { readOwned, markSaveEffect, fork: (midi, parts, sounds) => createProject(root, request, {
      midi, parts, sounds, info: { kind: 'midi', sourceName: basename(midi.name) }, original: Buffer.from(midi.original, 'base64'),
    }, markSaveEffect) })
  }
  // Which save is the latest, for an editor that has the project open.
  if (request.op === 'revision') return { revision: hash(await latestDocument((await loadMetadata(root, request.id)).folder)) }
  let state = await readProject(root, request.id, request.op === 'save-as' ? request.revision : undefined)
  if (['save', 'reimport'].includes(request.op) || request.revision !== undefined) {
    if (request.revision !== state.revision) throw fault('conflict', 'Project changed in another editor; reopen to use its latest revision')
  }
  if (request.op === 'reimport') {
    if (Object.keys(request).some(key => !['op', 'id', 'revision', 'name', 'data', 'folder'].includes(key))) throw fault('invalid', 'Unexpected import fields')
    state = await readProject(root, request.id, await reimportCubase(state, request, markSaveEffect))
  }
  const { info, original } = state
  // A Cubase project's arrangement: its tracks with their events, markers and
  // how much of the CPR was read.
  if (request.op === 'arrangement') {
    if (!state.cubaseSource) throw fault('invalid', 'Arrangement events are kept for Cubase projects')
    return cubaseProjectArrangement(original)
  }
  if (['waves', 'put_waves', 'levels'].includes(request.op)) {
    if (!state.cubaseSource) throw fault('invalid', 'Waveform summaries are kept for Cubase projects')
    return request.op === 'levels' ? cubaseLevels(state, request) : cubaseWaves(state, request)
  }
  if (info.kind === 'audio') return audioCommand(root, state, request, markSaveEffect)
  if (request.op === 'waveform' || request.audioEdit !== undefined) throw fault('invalid', 'Audio edits require a WAV project')
  const parts = request.parts === undefined ? state.parts : normalizeParts(request.parts)
  const midi = applySourceEdits(info.kind, state.midi, request.edits ?? [])
  const sounds = request.sounds === undefined ? state.sounds : normalizeSounds(request.sounds)
  const score = request.sheet === undefined ? state.sheet : checkedSheet(request.sheet, info.kind, midiSourceInfo(midi).timing.ppq)
  const projection = describePerformance({ ...info, sheet: score }, midi, sounds)
  validatePartRoutes(parts, projection.tracks)
  const carried = request.sheet === undefined && (request.parts !== undefined || request.edits !== undefined)
  const sheet = keepStaves(score, [...projection.tracks, ...parts], carried ? 'carry' : 'write')
  if (request.op === 'save-as') {
    if (request.format === 'midi' && info.kind === 'gp') {
      const { editableGuitarPro } = await import('./studio-gp-copy.mjs')
      const copy = await editableGuitarPro({ info, original, midi, sheet, parts }, projection)
      return createProject(root, request, copy, markSaveEffect)
    }
    const cubase = state.cubaseSource ? { cprFolder: await cprFolderRead(state.folder) } : {}
    return createProject(root, request, { ...state, midi, parts, sounds, sheet, ...cubase }, markSaveEffect)
  }
  if (request.op === 'export') {
    if (request.format === 'original' && original !== null) return { name: info.sourceName, data: original.toString('base64') }
    if (request.format === 'gp') {
      if (info.kind === 'gp' && isPowerTab(info.sourceName)) {
        if (parts.length || sheet || Object.keys(sounds).length)
          throw fault('invalid', 'Studio에서 추가한 파트나 설정까지 내보내려면 먼저 편집용 MIDI 사본을 만드세요.')
        return (await importedNotation(info, original)).gpSource
      }
      if (!['phrase', 'midi', 'dawproject'].includes(info.kind)) throw fault('invalid', '편집용 MIDI 사본에서 GP 악보를 만드세요.')
      const { guitarProBytes } = await import('./studio-gp.mjs')
      const bytes = guitarProBytes({ ...info, ...projection, midi, parts, sheet })
      return { name: info.title.replace(/[\\/]/gu, '-') + '.gp', data: Buffer.from(bytes).toString('base64') }
    }
    if (request.format !== 'midi') throw fault('invalid', 'Choose an available export format')
    const bytes = Buffer.from(await performanceMidi({ ...info, sheet }, midi, parts, request.audibleTracks, sounds))
    const suffix = bytes.subarray(0, 4).toString('latin1') === 'RIFF' ? '.rmi' : '.mid'
    return { name: info.title.replace(/[\\/]/gu, '-') + suffix, data: bytes.toString('base64') }
  }
  const imported = await importedNotation(info, original)
  const revision = request.op === 'save' ? await saveDraft(state.folder, state.revision,
    { parts, ...storedSheet(sheet), ...storedSounds(trackSounds(projection.tracks)), changes: midi.changes, insertions: midi.insertions, ...(midi.orders ? { orders: midi.orders } : {}),
      ...(state.cubaseSource ? { source: state.cubaseSource } : {}) }, markSaveEffect) : state.revision
  return { id: info.id, title: info.title, kind: info.kind, revision, parts, midi, ...storedSheet(sheet),
    source: projectSource(info, original), ...imported, ...projection }
}

// Waveform summaries of the audio files a Cubase project's clips name. A file
// is named by its folder and name as the CPR stores them, never by a path the
// host would read: without them, the files and whether a summary is kept;
// with them, that file's summary, which the host makes when it has none or
// the file changed; as put_waves, one Studio made from a picked folder.
async function cubaseWaves(state, request) {
  const one = request.folder !== undefined || request.file !== undefined
  const fields = ['op', 'id', ...(one ? ['folder', 'file'] : []), ...(request.op === 'put_waves' ? ['data'] : [])]
  if (Object.keys(request).some(key => !fields.includes(key))) throw fault('invalid', 'Unexpected waveform fields')
  if (!one && request.op === 'put_waves') throw fault('invalid', 'Choose an audio file of the project')
  const clips = cubaseAudioFiles(state.original), cprFolder = await cprFolderRead(state.folder)
  const waves = await wavesFolder(state)
  if (!one) {
    const kept = new Set(await readdir(waves))
    return { files: clips.map(({ folder, file }) => ({ folder, file, kept: kept.has(clipKey({ folder, file }) + '.bin') })) }
  }
  const clip = clips.find(c => c.folder === request.folder && c.file === request.file)
  if (!clip) throw fault('invalid', 'The Cubase project names no such audio file')
  if (request.op === 'put_waves') {
    const bytes = originalBytes(request.data), path = join(waves, clipKey(clip) + '.bin')
    await pickedWaves(clip, cprFolder, bytes, await keptWaves(path))
    await replaceFile(path, bytes)
    return { status: 'ready' }
  }
  const read = await clipSummary(waves, clip, cprFolder)
  return { status: read.status, ...(read.bytes ? { data: read.bytes.toString('base64') } : {}) }
}

// What one track plays over a range, per column, for a Keeper. Summaries
// its files lack are made as for Studio, within the same limits.
async function cubaseLevels(state, request) {
  const fields = ['op', 'id', 'revision', 'track', 'start_tick', 'end_tick', 'columns']
  if (Object.keys(request).some(key => !fields.includes(key))) throw fault('invalid', 'Unexpected level fields')
  const cprFolder = await cprFolderRead(state.folder), waves = await wavesFolder(state)
  return cubaseTrackLevels(state.original, request, (clip, options) => clipSummary(waves, clip, cprFolder, options))
}

async function wavesFolder(state) {
  await mkdir(join(state.folder, 'waves'), { recursive: true, mode: 0o700 })
  return directory(join(state.folder, 'waves'))
}
async function keptWaves(path) {
  try { return await readOwned(path) } catch (error) {
    if (error.code === 'ENOENT') return null
    throw error
  }
}
// One file's summary: the kept one, or one the host makes now and keeps.
async function clipSummary(waves, clip, cprFolder, options) {
  const path = join(waves, clipKey(clip) + '.bin')
  const read = await clipWaves(clip, cprFolder, await keptWaves(path), options)
  if (read.made) await replaceFile(path, read.bytes)
  return read
}

async function replaceFile(path, bytes) {
  const staging = `${path}.${randomUUID()}.tmp`
  try {
    await writeFile(staging, bytes, { mode: 0o600, flag: 'wx' })
    await rename(staging, path)
  } finally { await rm(staging, { force: true }) }
}
