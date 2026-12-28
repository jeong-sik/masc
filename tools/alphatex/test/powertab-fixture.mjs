// This writes only the records exercised by the import tests. It deliberately
// shares neither constants nor packing code with the reader.
export function powerTabFixture({ title = 'Test', lesson = false, guitar = {}, bass = false,
  release = 3, traditional = false, wideCounts = false, wideClass = false } = {}) {
  const bytes = []
  const put = (...values) => { for (const x of values) bytes.push(x & 255) }
  const word = n => put(n, n >>> 8)
  const long = n => { word(n); word(n >>> 16) }
  const chars = s => { for (const c of s) put(c.charCodeAt(0)) }
  function text(s) {
    if (s.length < 255) put(s.length)
    else {
      put(255)
      if (s.length < 65534) word(s.length)
      else { word(65535); long(s.length) }
    }
    chars(s)
  }
  const types = new Map()
  let next = 1
  function list(name, entries, write) {
    if (wideCounts) { word(65535); long(entries.length) }
    else word(entries.length)
    for (const entry of entries) {
      if (!types.has(name)) {
        types.set(name, next++)
        word(65535)
        word(1)
        word(name.length)
        chars(name)
      } else if (wideClass) {
        word(32767)
        long(0x80000000 + types.get(name))
      } else word(32768 + types.get(name))
      next++
      write(entry)
    }
  }
  function font() {
    text('Dialog')
    long(8)
    long(400)
    put(0, 0, 0)
    long(0)
  }
  const rect = () => { long(0); long(0); long(800); long(200) }
  function bar({ position = 0, type = 0, key = 0, meter = 0x1a018000, pulses = 4,
    letter = 127, description = '' } = {}) {
    put(position, type, key)
    long(meter)
    put(pulses, letter)
    text(description)
  }
  function symbols(items = []) {
    put(items.length)
    items.forEach(long)
  }
  function position({ at, duration, flags = 0, group = 0, effects, notes = [] }) {
    put(at)
    word(group)
    long(duration * 0x1000000 + flags)
    symbols(effects)
    list('CLineData', notes, n => {
      put(n.packed)
      word(n.flags ?? 0)
      symbols(n.effects)
    })
  }
  const regular = [{ at: 0, duration: 4, notes: [{ packed: 0 }] },
    { at: 3, duration: 4, flags: 4 }, { at: 5, duration: 2, flags: 4 }]
  function score(source, low) {
    if (!source) {
      for (let i = 0; i < 8; i++) list('', [])
      return
    }
    const tuning = source.tuning ?? (low ? [43, 38, 33, 28] : [64, 59, 55, 50, 45, 40])
    list('CGuitar', [source], g => {
      put(0)
      text(low ? 'Bass' : 'Guitar')
      put(g.program ?? (low ? 33 : 25), 104, 64, 0, 0, 0, 0, g.capo ?? 0)
      text('Custom')
      put(g.offsetByte ?? 25, tuning.length, ...tuning)
    })
    list('CChordDiagram', source.decorations ? [1] : [], () => {
      long(0); word(0); put(0, 6, 0, 0, 0, 0, 0, 0)
    })
    list('CFloatingText', source.decorations ? ['Text'] : [], value => {
      text(value); rect(); put(0); font()
    })
    list('CGuitarIn', [source.mask ?? 1], mask => {
      word(0); put(0, 0, 0, mask)
    })
    list('CTempoMarker', source.tempos ?? (low ? [] : [0x09000078]), packed => {
      word(0); put(0); long(packed); text('')
    })
    list('CDynamic', source.decorations ? [100] : [], level => {
      word(0); put(0, 0); word(level)
    })
    list('CSectionSymbol', [])
    list('CSection', source.systems ?? [{}], row => {
      rect()
      put(row.end ?? 0, 20, 0, 0, 0)
      bar(row.first)
      list('CDirection', [])
      list('CChordText', source.decorations ? [0] : [], at => { put(at); long(0); word(0) })
      list('CRhythmSlash', row.slash ? [1] : [], () => { put(0, 0); long(0) })
      list('CStaff', [row], staff => {
        put((low ? 16 : 0) + tuning.length, 0, 0, 0, 0)
        list('CPosition', staff.upper ?? regular, position)
        list('CPosition', staff.lower ?? [], position)
      })
      list('CMusicBar', row.bars ?? [], bar)
    })
  }

  chars('ptab')
  word(4)
  if (lesson) {
    put(1); text(title); text('Study'); word(1); put(0); text('Author'); text('Memo'); text('')
  } else {
    put(0, (guitar ? 1 : 0) + (bass ? 2 : 0))
    text(title); text('Artist'); put(release)
    if (release === 0) { put(2); text('Audio'); word(2026); put(1) }
    if (release === 1) { text('Video'); put(0) }
    if (release === 2) { text('Tape'); word(11); word(30); word(2000) }
    put(traditional ? 1 : 0)
    if (!traditional) { text('Author'); text('') }
    for (const value of ['', '', '', 'Copyright', '', 'Memo', '']) text(value)
  }
  score(guitar, false)
  score(bass === true ? {} : bass, true)
  for (let i = 0; i < 3; i++) font()
  return Uint8Array.from(bytes)
}
