import { scoreExtensions } from './score-formats.mjs'

const known = new Set(scoreExtensions)
const key = path => path.normalize('NFC').toLowerCase()
const extension = name => name.slice(name.lastIndexOf('.')).toLowerCase()

export function pickScores(files, { recursive, extensions }) {
  const selected = [], excluded = [], unsupported = []
  const allowed = new Set(extensions)
  for (const file of files) {
    const ext = extension(file.name)
    if (!known.has(ext)) unsupported.push(file)
    else if (!allowed.has(ext) || (!recursive && file.webkitRelativePath?.split('/').length > 2)) excluded.push(file)
    else selected.push(file)
  }
  return { selected, excluded, unsupported }
}

// Keep relative names portable on extraction. Do not rewrite an invalid
// directory or flatten it into an unrelated directory of the same name.
function checkName(name, kind) {
  if (!name || /[\\/<>:"|?*\p{Cc}\p{Cs}]/u.test(name) || /[ .]$/u.test(name) ||
      /^(?:con|prn|aux|nul|com[1-9]|lpt[1-9])(?:\.|$)/iu.test(name) || Object.hasOwn(Object.prototype, name))
    throw new Error(kind + ' 이름 ' + JSON.stringify(name) + '은 ZIP을 풀 때 사용할 수 없습니다.')
}

function entry(file) {
  // The source label belongs in the report even if a path component
  // cannot be used in the ZIP. Never include an absolute device path.
  const path = file.webkitRelativePath || file.name
  if (/^(?:[\\/]|[a-zA-Z]:[\\/])/u.test(path))
    return { path: file.name, error: '선택한 폴더 안의 상대 경로만 쓸 수 있습니다.' }
  try {
    const items = path.split('/')
    const name = items.pop()
    for (const folder of items) checkName(folder, '폴더')
    checkName(name, '파일')
    if (name !== file.name || !known.has(extension(name)) || name.lastIndexOf('.') <= 0)
      throw new Error('악보의 이름과 확장자를 확인하세요.')
    return { file, path, folder: items.length ? items.join('/') + '/' : '',
      stem: name.slice(0, name.lastIndexOf('.')) }
  } catch (error) {
    return { path, error: error.message }
  }
}

// Reserve folders before output names, including folders that occur later
// in the selection. Keep one spelling per directory on case-folding systems.
export function batchNames(files) {
  const entries = Array.from(files, entry)
  const folders = new Map(), used = new Set(), next = new Map()
  for (const job of entries) {
    if (!job.folder) continue
    let folder = ''
    for (const part of job.folder.slice(0, -1).split('/')) {
      const path = folder + part, id = key(path)
      if (!folders.has(id)) folders.set(id, path)
      used.add(id)
      folder = folders.get(id) + '/'
    }
    job.folder = folder
  }
  function allocate(folder, base, suffix) {
    const dot = suffix.lastIndexOf('.')
    const prefix = folder + base + suffix.slice(0, dot)
    const ext = suffix.slice(dot)
    const first = key(prefix + ext)
    let index = next.get(first) ?? 1
    let path
    do {
      path = prefix + (index === 1 ? '' : ' (' + index + ')') + ext
      index++
    } while (used.has(key(path)))
    checkName(path.slice(path.lastIndexOf('/') + 1), '사본 파일')
    used.add(key(path))
    next.set(first, index)
    return path
  }
  const report = allocate('', 'conversion-report', '.json')
  return { entries, report, output: (job, suffix) => allocate(job.folder, job.stem, suffix) }
}
