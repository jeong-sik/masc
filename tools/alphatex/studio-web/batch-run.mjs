import { batchNames } from './batch-files.mjs'
import { convertScore } from './batch-convert.mjs'

const utf8 = new TextEncoder()
const zipEntryField = 0xffff
const zipSizeField = 0xffffffff

// fflate's classic ZIP writer accepts one entry at a time. Do not retain
// decoded scores or duplicate the accumulated output in one large array.
function bundle(zip) {
  const parts = []
  let count = 0, size = 0, ended = false
  const stream = new zip.Zip((error, data, final) => {
    if (error) throw error
    size += data.byteLength
    if (size >= zipSizeField) throw new Error('ZIP64가 필요한 크기입니다. 파일을 나누어 변환하세요.')
    parts.push(new Blob([data]))
    ended = final
  })
  function put(path, bytes) {
    if (++count >= zipEntryField || bytes.byteLength >= zipSizeField)
      throw new Error('ZIP64가 필요합니다. 더 적은 파일을 한 번에 고르세요.')
    if (utf8.encode(path).length > zipEntryField) throw new Error('ZIP에 담을 파일 경로가 너무 깁니다.')
    const writer = new zip.ZipPassThrough(path)
    stream.add(writer)
    writer.push(bytes, true)
  }
  function finish(report, target, results) {
    if (!count) return null
    put(report, utf8.encode(JSON.stringify({ target, results }, null, 2)))
    stream.end()
    if (!ended) throw new Error('ZIP 저장을 마치지 못했습니다.')
    const blob = new Blob(parts, { type: 'application/zip' })
    if (blob.size !== size) throw new Error('변환한 묶음을 기기에 보관할 수 없습니다.')
    return blob
  }
  return { put, finish, dispose() { if (!ended) stream.terminate() } }
}

function active(signal) {
  if (signal.aborted) throw new DOMException('변환을 취소했습니다.', 'AbortError')
}

async function read(file, limit) {
  if (file.size > limit) throw new Error('악보를 읽을 수 있는 크기를 넘었습니다.')
  try { return new Uint8Array(await file.arrayBuffer()) }
  catch { throw new Error('선택한 파일을 읽지 못했습니다. 파일 위치와 읽기 권한을 확인하세요.') }
}

// A pickup decision belongs to one source. Reuse its bytes but never
// carry the answer over to the next score in the folder.
async function selectedCopy(input, path, chooseFirstBar, signal) {
  try { return convertScore(input) }
  catch (error) {
    if (error.code !== 'PTB_FIRST_BAR' || !chooseFirstBar) throw error
    const { message, usedTicks, fullTicks } = error
    const firstBar = await chooseFirstBar({ path, message, usedTicks, fullTicks })
    active(signal)
    if (firstBar == null) throw new Error('첫 마디 길이를 선택하지 않아 이 파일을 건너뛰었습니다.')
    return convertScore({ ...input, firstBar })
  }
}

async function convert(job, names, { target, signal, engine, zip, limit, chooseFirstBar, gpEncoding }) {
  const { path, file } = job
  try {
    if (job.error) throw new Error(job.error)
    const bytes = await read(file, limit)
    active(signal)
    const { files, warnings } = await selectedCopy({ name: file.name, bytes, target, engine, zip, gpEncoding }, path, chooseFirstBar, signal)
    const outputs = files.map(({ suffix }) => names.output(job, suffix))
    return { result: { path, outputs, warnings }, files }
  } catch (error) {
    active(signal)
    return { result: { path, outputs: [], warnings: [], error: error.message }, files: [] }
  }
}

export async function convertBatch({ files, signal, target, progress, chooseFirstBar, gpEncoding }, bridge) {
  active(signal)
  const engine = bridge.notationEngine
  const limit = new engine.Settings().importer.maxDecodingBufferSize
  const names = batchNames(files)
  const zip = await bridge.loadScoreArchive()
  active(signal)
  const archive = bundle(zip), results = []
  const options = { engine, zip, limit, target, signal, chooseFirstBar, gpEncoding }
  const total = names.entries.length
  const show = path => progress({ completed: results.length, total, path })
  try {
    for (const job of names.entries) {
      active(signal)
      show(job.path)
      // Give the browser a turn before reading the next file. The notation
      // parser is synchronous. Never deliver its result to a newer selection.
      await new Promise(resolve => setTimeout(resolve, 0))
      active(signal)
      const { result, files } = await convert(job, names, options)
      active(signal)
      // ZIP failure invalidates the whole archive. Per-score exceptions
      // above are recoverable only before any bytes reach this stream.
      files.forEach(({ bytes }, index) => archive.put(result.outputs[index], bytes))
      results.push(result)
      show(job.path)
    }
    active(signal)
    return { blob: archive.finish(names.report, target, results), results }
  } finally { archive.dispose() }
}
