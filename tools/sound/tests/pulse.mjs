// Makes a font with a single pulse and lets FluidSynth play it.
import { execFileSync } from 'node:child_process'
import { readFileSync, writeFileSync } from 'node:fs'
export const RATE = +(process.env.RATE ?? 44100)
const u16 = (v) => { const b = Buffer.alloc(2); b.writeUInt16LE(v & 65535); return b }
const u32 = (v) => { const b = Buffer.alloc(4); b.writeUInt32LE(v); return b }
const cat = Buffer.concat
const chunk = (n, b) => cat([Buffer.from(n), u32(b.length), b, Buffer.alloc(b.length & 1)])
const list = (n, c) => chunk('LIST', cat([Buffer.from(n), ...c]))
const name = (s) => { const b = Buffer.alloc(20); b.write(s); return b }
/** samples: Int16Array; gens: [[gen, amount]] of the zone */
export function font(samples, gens) {
  const pcm = cat([Buffer.from(samples.buffer, samples.byteOffset, 2 * samples.length), Buffer.alloc(92)])
  const g = (l) => cat(l.map(([a, b]) => cat([u16(a), u16(b)])))
  const pdta = [
    chunk('phdr', cat([name('p'), u16(0), u16(0), u16(0), Buffer.alloc(12), name('EOP'), u16(0), u16(0), u16(1), Buffer.alloc(12)])),
    chunk('pbag', cat([u16(0), u16(0), u16(1), u16(0)])), chunk('pmod', Buffer.alloc(10)), chunk('pgen', cat([g([[41, 0]]), Buffer.alloc(4)])),
    chunk('inst', cat([name('i'), u16(0), name('EOI'), u16(1)])), chunk('ibag', cat([u16(0), u16(0), u16(gens.length + 1), u16(0)])),
    chunk('imod', Buffer.alloc(10)), chunk('igen', cat([g([...gens, [53, 0]]), Buffer.alloc(4)])),
    chunk('shdr', cat([name('s'), u32(0), u32(samples.length), u32(0), u32(0), u32(RATE), Buffer.from([60, 0]), u16(0), u16(1), name('EOS'), Buffer.alloc(26)])),
  ]
  const body = cat([Buffer.from('sfbk'), list('INFO', [chunk('ifil', cat([u16(2), u16(4)])), chunk('isng', Buffer.from('EMU8000\0')), chunk('INAM', Buffer.from('p\0'))]), list('sdta', [chunk('smpl', pcm)]), list('pdta', pdta)])
  return chunk('RIFF', body)
}
/** events: [ms, status, a, b] */
export function midi(events, ms) {
  const track = []
  let now = 0
  const wait = (t) => { const d = t - now; now = t; for (const s of [21, 14, 7]) if (d >> s > 0) track.push(((d >> s) & 127) | 128); track.push(d & 127) }
  for (const [t, ...m] of events) { wait(t); track.push(...m) }
  wait(ms); track.push(0xff, 0x2f, 0)
  const h = Buffer.alloc(22); h.write('MThd'); h.writeUInt32BE(6, 4); h.writeUInt16BE(1, 10); h.writeUInt16BE(500, 12); h.write('MTrk', 14); h.writeUInt32BE(track.length, 18)
  return cat([h, Buffer.from(track)])
}
export function play(sf2, events, ms, options = []) {
  writeFileSync('t.sf2', sf2); writeFileSync('t.mid', midi(events, ms))
  execFileSync('fluidsynth', ['-niq', '-g', '1', '-r', String(RATE), ...options, '-T', 'raw', '-O', 'float', '-F', 't.raw', 't.sf2', 't.mid'], { stdio: 'ignore' })
  const b = readFileSync('t.raw'); return new Float32Array(b.buffer.slice(b.byteOffset, b.byteOffset + b.length))
}
