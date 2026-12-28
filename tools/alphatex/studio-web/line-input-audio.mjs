// The output of the analyser stays detached until monitoring is requested.
// Its input still supplies the unprocessed level for the selected channel.
const linear = db => 10 ** (db / 20)
const dbfs = amplitude => 20 * Math.log10(amplitude)
const smoothing = 0.01
const meterSize = 2048
const ceiling = linear(-3)
const curveSteps = 2048
const transfer = fn => Float32Array.from({ length: curveSteps + 1 }, (_, i) => fn(2 * i / curveSteps - 1))

export function lineGraph(context, stream, channels) {
  const nodes = []
  const keep = node => { nodes.push(node); return node }
  const release = () => {
    for (const node of nodes.reverse()) node.disconnect()
    nodes.length = 0
  }
  function equalizer(type, frequency) {
    const filter = keep(context.createBiquadFilter())
    filter.type = type
    filter.frequency.value = frequency
    return filter
  }
  function shape(curve) {
    const shaper = keep(context.createWaveShaper())
    shaper.curve = transfer(curve)
    return shaper
  }
  function set(node, value) {
    node.gain.setTargetAtTime(value, context.currentTime, smoothing)
  }

  try {
    const source = keep(context.createMediaStreamSource(stream))
    const split = channels > 1 ? keep(context.createChannelSplitter(channels)) : null
    const meter = keep(context.createAnalyser())
    meter.fftSize = meterSize
    const buffer = new Float32Array(meter.fftSize)
    if (split) source.connect(split)
    else source.connect(meter)

    const pre = keep(context.createGain())
    const drive = shape(Math.tanh)
    drive.oversample = '2x'
    const low = equalizer('lowshelf', 120)
    const mid = equalizer('peaking', 800)
    const high = equalizer('highshelf', 3200)
    const post = keep(context.createGain())
    pre.connect(drive)
    drive.connect(low)
    low.connect(mid)
    mid.connect(high)
    high.connect(post)

    const compressor = keep(context.createDynamicsCompressor())
    compressor.threshold.value = -6
    compressor.ratio.value = 20
    compressor.knee.value = 0
    compressor.attack.value = 0
    compressor.release.value = 0.1
    // Even a high compression ratio leaves transient peaks. Cap the last
    // stage before monitor volume when the limiter is engaged.
    const limit = shape(value => Math.max(-ceiling, Math.min(ceiling, value)))
    const volume = keep(context.createGain())
    volume.gain.value = 0
    compressor.connect(limit)
    limit.connect(volume)

    let listening = false, bypass, limiter
    function route() {
      meter.disconnect()
      post.disconnect()
      if (!listening) return
      meter.connect(bypass ? post : pre)
      post.connect(limiter ? compressor : volume)
    }
    function monitor(on, db) {
      if (on === listening) return
      listening = on
      volume.gain.cancelScheduledValues(context.currentTime)
      volume.gain.setValueAtTime(0, context.currentTime)
      route()
      if (on) {
        volume.connect(context.destination)
        set(volume, linear(db))
      } else volume.disconnect()
    }
    function effects(settings) {
      set(pre, linear(settings.drive))
      set(low, settings.low)
      set(mid, settings.mid)
      set(high, settings.high)
      if (bypass === settings.bypass && limiter === settings.limiter) return
      bypass = settings.bypass
      limiter = settings.limiter
      route()
    }
    function channel(index) {
      if (!split) return
      split.disconnect()
      split.connect(meter, index)
    }
    function read() {
      meter.getFloatTimeDomainData(buffer)
      let peak = 0, sum = 0
      for (const sample of buffer) {
        peak = Math.max(peak, Math.abs(sample))
        sum += sample * sample
      }
      if (!Number.isFinite(sum)) throw new Error('입력 신호를 측정하지 못했습니다.')
      return { peak: dbfs(peak), rms: dbfs(Math.sqrt(sum / buffer.length)) }
    }
    return { channel, effects, read, monitor, volume: db => set(volume, linear(db)), release }
  } catch (error) {
    release()
    throw error
  }
}
