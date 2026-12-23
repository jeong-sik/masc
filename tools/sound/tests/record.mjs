// node record.mjs <out>: a few sounds of the FluidSynth on the path
import { mkdirSync, writeFileSync } from 'node:fs'
import { execFileSync } from 'node:child_process'
import { font, play, RATE } from './pulse.mjs'
const out = process.argv[2]; mkdirSync(out, { recursive: true })
writeFileSync(out + '/version.txt', execFileSync('fluidsynth', ['--version']).toString())
writeFileSync(out + '/help.txt', execFileSync('fluidsynth', ['-o', 'help']).toString())
const save = (n, a) => writeFileSync(`${out}/${n}.f32`, Buffer.from(a.buffer, a.byteOffset, a.byteLength))
const n = 3 * RATE, noise = new Int16Array(n); let s = 7
for (let i = 0; i < n; i++) { s ^= s << 13; s ^= s >>> 17; s ^= s << 5; noise[i] = i < RATE ? (s >> 17) * 0.5 : 0 }
const flat = new Int16Array(RATE).fill(16384), short = new Int16Array(200).fill(16384, 0, 66)
const e = [[0, 0x90, 60, 127]], off = ['-R', '0', '-C', '0'], on = ['-R', '1', '-C', '0'], ch = ['-R', '0', '-C', '1']
save('noise-dry', play(font(noise, []), e, 2900, off))
save('noise-reverb', play(font(noise, [[16, 1000]]), e, 2900, on))
save('noise-chorus', play(font(noise, [[15, 1000]]), e, 2900, ch))
save('noise-both', play(font(noise, [[15, 1000], [16, 1000]]), e, 2900, ['-R', '1', '-C', '1']))
save('flat', play(font(flat, []), e, 700, off))
save('flat-later', play(font(flat, []), [[100, 0x90, 60, 127], [300, 0x90, 60, 127], [500, 0xb0, 7, 40]], 700, off))
save('flat-attack-10ms', play(font(flat, [[34, -7973]]), e, 700, off))
save('flat-delay', play(font(flat, [[33, -6000]]), e, 700, off))
save('flat-release', play(font(flat, [[38, -6000]]), [...e, [200, 0x80, 60, 0]], 700, off))
save('flat-half-note', play(font(flat, []), [[0, 0x90, 61, 127]], 700, off))
save('short', play(font(short, []), e, 300, off))
save('flat-volume', play(font(flat, []), [...e, [100, 0xb0, 7, 40], [200, 0xb0, 10, 0], [300, 0xb0, 7, 127], [400, 0xe0, 0, 127]], 700, off))
save('flat-filter', play(font(flat, [[8, 6000], [9, 200], [11, 6000], [26, -4000]]), e, 700, off))

// how the send grows in the first blocks: one pulse at frame p of the note
for (const p of [5, 20, 40, 60, 70, 100, 300]) { const one = new Int16Array(RATE); one[p] = 30000; one[p + 1] = -30000
  for (const [k, gens] of [['now', []], ['late', [[33, -6000]]]]) { const f = font(one, [[15, 1000], [16, 1000], ...gens])
    save(`pulse-${k}-${p}-dry`, play(f, e, 400, off)); save(`pulse-${k}-${p}-chorus`, play(f, e, 400, ch)) } }
