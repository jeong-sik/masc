// Exercise the synchronous decoder boundary of the actual GP loader on
// the exact local headers and byte lengths of the exporter fixture only.
({ mode, entries, program }) => {
  const input = Uint8Array.from(atob(program), c => c.charCodeAt(0))
  const measurements = { inflate: 0, init: 0 }
  const outputs = []
  let api
  function wasm(src, size) {
    if (!api) {
      const begin = performance.now()
      api = new WebAssembly.Instance(new WebAssembly.Module(input), {}).exports
      measurements.init = performance.now() - begin
    }
    if (size >= 0xffffff) throw Error('This experiment only uses small entries')
    const a = api.malloc(src.length), b = api.malloc(size + 1)
    const stream = api.inflate_new()
    try {
      if (!a || !b || !stream || api.inflate_init_raw(stream) !== 0) throw Error('zlib allocation failed')
      new Uint8Array(api.memory.buffer, a, src.length).set(src)
      const result = api.inflate_process(stream, a, src.length, b, size + 1, 4)
      if ((result >>> 24) !== 1 || (result & 0xffffff) !== size || api.inflate_last_consumed(stream) !== src.length)
        throw Error('Unexpected inflate result ' + result + ' for ' + src.length + ' → ' + size)
      return new Uint8Array(api.memory.buffer, b, size).slice()
    } finally {
      api.inflate_end(stream)
      api.free(a)
      api.free(b)
    }
  }
  function wrap(owner, key, name) {
    const original = owner[key]
    if (typeof original !== 'function') throw Error('Missing ' + key)
    owner[key] = function (...args) {
      const begin = performance.now()
      try {
        return original.apply(this, args)
      } finally {
        measurements[name] = (measurements[name] ?? 0) + (performance.now() - begin)
      }
    }
  }
  globalThis.__measureGP = ({ Inflater, XmlDocument, GpifParser, ScoreLoader, ScoreRenderer }) => {
    const original = Inflater.prototype.inflate
    Inflater.prototype.inflate = function (size, limit) {
      const which = outputs.length
      const file = entries[which]
      const stream = this._input
      if (!file || file.offset !== stream.position || size !== file.size || size > limit)
        throw Error('Unexpected fixture or input position at entry ' + which)
      const begin = performance.now()
      let decoded
      if (mode === 'current') decoded = original.call(this, size, limit)
      else {
        const part = stream.getBuffer().subarray(file.offset, file.offset + file.packed)
        decoded = mode === 'wasm' ? wasm(part, size) : globalThis.__inflateSync(part, { out: new Uint8Array(size) })
        stream.skip(file.packed)
      }
      measurements.inflate += performance.now() - begin
      outputs.push(decoded)
      return decoded
    }
    wrap(ScoreLoader, 'loadScoreFromBytes', 'read')
    wrap(GpifParser.prototype, 'parseXml', 'gpif')
    wrap(XmlDocument.prototype, 'parse', 'xml')
    wrap(GpifParser.prototype, '_parseDom', 'dom')
    wrap(GpifParser.prototype, '_buildModel', 'model')
    wrap(ScoreRenderer.prototype, 'renderScore', 'layout')
  }
  globalThis.__resultsGP = async () => {
    // Verify bytes only after the first score has appeared and settled.
    const hashes = []
    for (const data of outputs) {
      const hash = new Uint8Array(await crypto.subtle.digest('SHA-256', data))
      hashes.push(btoa(String.fromCharCode(...hash)))
    }
    return { measurements, hashes }
  }
}
