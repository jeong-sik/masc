import { gpTree, sameGpXml, textOf } from './gp-tree.mjs'

const decoder = new TextDecoder('utf-8', { fatal: true })
const encoder = new TextEncoder()
const gpif = 'score.gpif'
const localHeader = [0x50, 0x4b, 0x03, 0x04]

export function sameBytes(a, b) {
  if (!a || !b || a.byteLength !== b.byteLength) return false
  for (let i = 0; i < a.byteLength; i++) if (a[i] !== b[i]) return false
  return true
}

const keyOf = path => path.normalize('NFC').toLowerCase()
function pathParts(name) {
  const parts = name.split('/')
  if (parts.at(-1) === '') parts.pop()
  if (!parts.length || /[\\:\p{Cc}]/u.test(name) ||
      parts.some(part => !part || part === '.' || part === '..' || Object.hasOwn(Object.prototype, part)))
    throw new Error('GP 파일 안에 사용할 수 없는 경로가 있습니다.')
  return parts
}

function limitOf(size, limit) {
  if (!Number.isSafeInteger(size) || size < 0 || size > limit)
    throw new Error('반주를 포함해 압축을 푼 GP 파일이 악보 읽기 한도를 넘습니다.')
}

// fflate reads the central directory. alphaTab walks local headers. Match
// the two inventories without starting a second set of decompressors.
function matchHeaders(source, zip, entries) {
  const seen = new Set()
  const local = new zip.Unzip(({ name, size, originalSize, compression }) => {
    const entry = entries.get(name)
    if (!entry || seen.has(name) || entry.compression !== compression ||
        size !== undefined && size !== entry.size ||
        originalSize !== undefined && originalSize !== entry.originalSize)
      throw new Error('GP 압축 파일의 목록과 실제 항목의 경로나 크기가 다릅니다.')
    seen.add(name)
  })
  local.push(source, true)
  if (seen.size !== entries.size) throw new Error('GP 압축 파일의 일부 항목을 확인할 수 없습니다.')
}

// Check declared sizes before fflate expands each member. The same limit
// covers the source, the new recording, and the enlarged score.gpif.
export function unpackGp(source, zip, limit, reserve = 0) {
  if (!(source instanceof Uint8Array) || !localHeader.every((byte, i) => source[i] === byte))
    throw new Error('원래 GP7 또는 GP8 파일을 열어 반주를 넣으세요.')
  limitOf(reserve, limit)
  const entries = new Map(), paths = new Set(), folders = new Set()
  let total = 0, path
  const files = zip.unzipSync(source, {
    filter({ name, size, originalSize, compression }) {
      limitOf(originalSize, limit)
      if (compression === 0 && originalSize !== size) throw new Error('GP에 담긴 파일의 크기가 올바르지 않습니다.')
      total += originalSize
      limitOf(total + reserve, limit)
      const parts = pathParts(name)
      const key = keyOf(parts.join('/'))
      const directory = name.endsWith('/')
      if (paths.has(key) || (!directory && folders.has(key)) || (directory && originalSize))
        throw new Error('GP 파일 안에 중복되거나 구별할 수 없는 경로가 있습니다.')
      paths.add(key)
      if (directory) folders.add(key)
      let prefix = ''
      for (const part of parts.slice(0, -1)) {
        prefix = prefix ? prefix + '/' + keyOf(part) : keyOf(part)
        if (paths.has(prefix) && !folders.has(prefix)) throw new Error('GP 파일과 폴더의 경로가 겹칩니다.')
        folders.add(prefix)
      }
      if (parts.at(-1) === gpif && !directory) {
        if (path) throw new Error('GP 파일에 악보가 둘 이상 있습니다.')
        path = name
      }
      entries.set(name, { size, originalSize, compression })
      return true
    },
  })
  if (!path) throw new Error('GP 파일 안에서 score.gpif를 찾지 못했습니다.')
  matchHeaders(source, zip, entries)
  for (const [name, entry] of entries) {
    if (!Object.hasOwn(files, name) || files[name].byteLength !== entry.originalSize)
      throw new Error('GP 파일 안의 항목을 온전히 읽지 못했습니다.')
  }
  const tree = gpTree(new DOMParser().parseFromString(decoder.decode(files[path]), 'application/xml'))
  const version = /^([78])(?:\.\d+)*$/u.exec(textOf(tree.root, 'GPVersion').trim())
  if (!version) throw new Error('GP7과 GP8의 기보에만 반주를 넣을 수 있습니다.')
  function free(candidate) {
    const parts = pathParts(candidate), id = keyOf(candidate)
    for (let i = 1; i < parts.length; i++) {
      const prefix = keyOf(parts.slice(0, i).join('/'))
      if (paths.has(prefix) && !folders.has(prefix)) throw new Error('GP 파일의 반주 폴더 경로가 이미 쓰입니다.')
    }
    return !paths.has(id) && !folders.has(id)
  }
  return { files, path, tree, free, total, version: Number(version[1]) }
}

export function packGp(bundle, zip, limit, assetPath, audio) {
  const { files, path, tree, total } = bundle
  const xml = encoder.encode(new XMLSerializer().serializeToString(tree.doc))
  limitOf(total - files[path].length + xml.length + audio.length, limit)
  // Store attachments verbatim. Recompressing a small, previously stored
  // attachment can produce a one-code distance tree alphaTab cannot read.
  const copy = zip.zipSync({ ...files, [path]: [xml, { level: 6 }], [assetPath]: audio }, { level: 0 })
  const saved = unpackGp(copy, zip, limit)
  if (saved.path !== path || !sameGpXml(saved.tree.root, tree.root))
    throw new Error('반주를 넣은 뒤 GP 기보가 달라 사본을 만들지 않았습니다.')
  for (const [name, original] of Object.entries(files)) {
    if (name !== path && !sameBytes(original, saved.files[name]))
      throw new Error('기존 GP 첨부 파일이 달라 사본을 만들지 않았습니다.')
  }
  if (!sameBytes(audio, saved.files[assetPath])) throw new Error('새 반주를 온전히 담지 못했습니다.')
  return copy
}
