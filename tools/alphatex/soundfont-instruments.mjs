// The instruments of a SoundFont and the notes each has a sample for, read from
// the file's own tables (SoundFont 2.04, section 7).
import { closeSync, openSync, readSync } from 'node:fs'

// The generators of section 8.1.2 that say where a zone sounds and what it plays.
const keyRange = 43
const velocityRange = 44
const playsInstrument = 41
const playsSample = 53
const everywhere = { keys: [0, 127], velocities: [0, 127] }
// The flag of a sample that lies in a sound card's ROM, not in the file.
const romSample = 0x8000

const programs = 128
const drumBank = 128
const drumChannel = 9

function tablesOf(path) {
  const file = openSync(path, 'r')
  const at = (position, length) => {
    const bytes = Buffer.alloc(length)
    if (readSync(file, bytes, 0, length, position) < length) throw new Error(`${path} is not a whole SoundFont`)
    return bytes
  }
  const name = (bytes, from) => bytes.toString('latin1', from, from + 4)
  try {
    const riff = at(0, 12)
    if (name(riff, 0) !== 'RIFF' || name(riff, 8) !== 'sfbk') throw new Error(`${path} is not a SoundFont`)
    // The samples come first and can fill gigabytes, so the lists are stepped over.
    let position = riff.length, list = at(position, 12)
    while (name(list, 8) !== 'pdta') {
      const length = list.readUInt32LE(4)
      position += 8 + length + length % 2
      list = at(position, 12)
    }
    const data = at(position + list.length, list.readUInt32LE(4) - 4), tables = {}
    for (let from = 0; from < data.length;) {
      const length = data.readUInt32LE(from + 4)
      tables[name(data, from)] = data.subarray(from + 8, from + 8 + length)
      from += 8 + length + length % 2
    }
    return tables
  } finally { closeSync(file) }
}

const rows = (table, bytes, read) => Array.from({ length: table.length / bytes }, (_, index) => read(table.subarray(index * bytes)))
const firstRow = row => row.readUInt16LE(0)
const generator = row => ({ kind: row.readUInt16LE(0), low: row[2], high: row[3], value: row.readUInt16LE(2) })

// The zones of every preset, or of every instrument: where each sounds and the
// number of what it plays. A first zone that plays nothing sets the ranges the
// others start from. The last owner only marks the end.
function zonesOf(owners, bags, generators, plays) {
  return owners.slice(0, -1).map(({ bag: first }, index) => {
    const zones = []
    let usual = everywhere
    for (let bag = first; bag < owners[index + 1].bag; bag++) {
      const own = generators.slice(bags[bag], bags[bag + 1])
      const zone = { ...usual, plays: own.find(({ kind }) => kind === plays)?.value }
      // A range counts only at the front of its zone, the keys before the velocities.
      const [keys, velocities] = own[0]?.kind === keyRange ? own : [undefined, own[0]]
      if (keys) zone.keys = [keys.low, keys.high]
      if (velocities?.kind === velocityRange) zone.velocities = [velocities.low, velocities.high]
      if (zone.plays !== undefined) zones.push(zone)
      else if (bag === first) usual = zone
    }
    return zones
  })
}

const within = ([low, high], value) => value >= low && value <= high
const sounds = (key, velocity) => zone => within(zone.keys, key) && within(zone.velocities, velocity)
const address = (bank, program) => bank * programs + program

export function readSoundFont(path) {
  const { phdr, pbag, pgen, inst, ibag, igen, shdr } = tablesOf(path)
  const presets = rows(phdr, 38, row => ({ name: row.toString('latin1', 0, 20).split('\0')[0].trim(),
    program: row.readUInt16LE(20), bank: row.readUInt16LE(22), bag: row.readUInt16LE(24) }))
  const audible = rows(shdr, 46, row => row.readUInt32LE(20) < row.readUInt32LE(24) && !(row.readUInt16LE(44) & romSample))
  const samples = zonesOf(rows(inst, 22, row => ({ bag: row.readUInt16LE(20) })), rows(ibag, 4, firstRow), rows(igen, 4, generator), playsSample)
    .map(zones => zones.filter(zone => audible[zone.plays]))
  return new Map(zonesOf(presets, rows(pbag, 4, firstRow), rows(pgen, 4, generator), playsInstrument).map((zones, index) => {
    const { name, bank, program } = presets[index]
    return [address(bank, program), { name, plays: (key, velocity) => {
      const sounding = sounds(key, velocity)
      return zones.some(zone => sounding(zone) && samples[zone.plays].some(sounding))
    } }]
  }))
}

// The notes of a performance that make no sound with these instruments, in
// words. A program the SoundFont lacks is played by the one fluidsynth takes in
// its place: the first drum kit, or the same program of bank 0, or program 0.
export function unplayedNotes(events, instruments) {
  const channels = new Map(), unplayed = new Map()
  for (const { kind, port, bytes } of events) {
    if (kind !== 'channel') continue
    const [status, number, value] = bytes, drums = (status & 15) === drumChannel, id = port * 16 + (status & 15)
    if (!channels.has(id)) channels.set(id, { msb: 0, lsb: 0, bank: 0, program: 0 })
    const channel = channels.get(id)
    if ((status & 0xf0) === 0xb0 && number === 0) channel.msb = value
    else if ((status & 0xf0) === 0xb0 && number === 32) channel.lsb = value
    else if ((status & 0xf0) === 0xc0) Object.assign(channel, { program: number, bank: channel.msb * 128 + channel.lsb })
    else if ((status & 0xf0) === 0x90 && value > 0) {
      const { bank, program } = channel
      const choices = drums ? [[drumBank, program], [drumBank, 0]] : [[bank, program], [0, program], [0, 0]]
      const instrument = choices.map(choice => instruments.get(address(...choice))).find(Boolean)
      if (instrument?.plays(number, value)) continue
      const name = instrument?.name ?? `program ${program + 1}`
      if (!unplayed.has(name)) unplayed.set(name, { notes: 0, keys: new Set() })
      const missing = unplayed.get(name)
      missing.notes++
      missing.keys.add(number)
    }
  }
  return Array.from(unplayed, ([name, { notes, keys }]) =>
    `${name}: ${notes} ${notes === 1 ? 'note' : 'notes'} at MIDI ${[...keys].sort((a, b) => a - b).join(', ')}`)
}
