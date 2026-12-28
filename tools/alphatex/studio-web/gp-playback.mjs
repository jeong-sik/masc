import { writtenPractice } from './gp-practice.mjs'
import { writeLabel } from './studio-labels.mjs'
import { scoreTransport } from './gp-transport.mjs'

// The score, bottom strip, practice controls and elapsed time follow one
// player. Transport position never becomes an edit or a new bar selection.
export function scorePlayback(ui, { bridge, archive, active, commit, stopPreview, mastering, highlight,
  rangeOf, repeatLabel, playbackChanged, fail }) {
  let player, playing, paused, prepared, recording, level
  function prepare(part, { backing = false } = {}) {
    // A stem ignores mute and solo. Keep it out of the live mix cache.
    if (part !== undefined) return archive.performance({ part })
    const revision = archive.current.id
    if (prepared?.revision !== revision || prepared.backing !== backing)
      prepared = { revision, backing, ...archive.performance({ listen: true, backing }) }
    return prepared
  }
  const live = () => prepare(undefined, { backing: !!recording && level > 0 })
  const practice = writtenPractice(ui.practice, {
    adjust() { if (playing) player.change(playing.make, practice.wish(playing.range)) },
    start() { toggle(true, true) }, fail,
  })
  const transport = scoreTransport(ui.transport, { commit, prepare: live, playAt, pause, stop, fail })

  function labels() {
    writeLabel(ui.play, playing && !playing.range ? '정지' : '처음부터 재생')
    writeLabel(ui.repeat, playing?.range ? '정지' : repeatLabel())
  }
  function ended() {
    playing = paused = null
    practice.stopped()
    transport.stop()
    highlight(undefined)
    labels()
    playbackChanged?.()
  }
  function stop() {
    stopPreview()
    player?.stop()
    ended()
  }
  function pause() {
    if (!playing) return
    paused = { range: playing.range, tick: transport.tick }
    playing = null
    player.stop()
    practice.paused()
    transport.pause()
    labels()
    playbackChanged?.()
  }
  function place(tick) {
    if (!active() || !playing) return
    const { bars, lookup } = playing
    const bar = bars.findLast(b => b.tick <= tick)
    highlight(bar?.index, tick, lookup)
    transport.place(tick)
  }
  function listen(performance, range, tick, { change = false, resume = false } = {}) {
    const make = () => performance.bytes
    const settings = practice.wish(range)
    const wish = resume ? { ...settings, countIn: false } : settings
    playing = { range, make, bars: performance.bars, lookup: performance.lookup }
    paused = null
    transport.start(performance, range, tick)
    labels()
    playbackChanged?.()
    place(tick)
    if (change) player.change(make, wish)
    else player.play(make, wish, tick)
  }
  function playAt(tick, range, resume = false) {
    stopPreview()
    if (playing) player.stop()
    if (!player) {
      player = bridge.createPlayer({
        began() {}, loading() {}, ended, failed: fail,
        pulse(value) { if (active() && playing) practice.pulse(value) },
        practice: progress => practice.progress(progress), place,
      })
      if (recording) {
        player.setBacking(recording)
        player.setBackingVolume(level)
      }
    }
    const settings = mastering()
    if (settings.enabled) player.setMastering(settings)
    listen(live(), range, tick, { resume })
  }
  function toggle(repeat, restart = false) {
    if (!commit()) {
      if (restart) throw new Error('현재 입력을 확인한 뒤 다시 시작하세요.')
      return
    }
    if (playing && Boolean(playing.range) === repeat && !restart) return stop()
    try {
      const range = repeat ? rangeOf(live()) : null
      playAt(range?.startTick ?? 0, range)
    } catch (error) {
      if (restart) { stop(); throw error }
      fail(error)
    }
  }
  function space() {
    if (!commit()) return
    if (playing) return pause()
    if (!paused) return toggle(false)
    try { playAt(paused.tick, paused.range, true) }
    catch (error) { fail(error) }
  }
  return {
    toggle, space, stop, prepare,
    get playing() { return !!playing },
    get tick() { return playing || paused ? transport.tick : null },
    get backingTime() { return player?.backingTime ?? null },
    setBacking(next) {
      player?.setBacking(next)
      recording = next
    },
    setBackingVolume(next) {
      player?.setBackingVolume(next)
      level = next
    },
    setMastering(next) { player?.setMastering(next) },
    moved() {
      if (playing?.range || paused?.range) stop()
      practice.reset()
    },
    update(current, pos) {
      if (prepared && prepared.revision !== current.id) {
        prepared = null
        if (paused) stop()
      }
      transport.update(current, pos)
      labels()
    },
    change() {
      if (!playing) return
      const tick = transport.tick
      const performance = live()
      listen(performance, playing.range ? rangeOf(performance) : null, tick, { change: true })
    },
    destroy() {
      recording = prepared = null
      transport.destroy()
      practice.destroy()
      player?.close()
    },
  }
}
