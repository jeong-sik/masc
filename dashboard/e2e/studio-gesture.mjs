// Switch between real controls on the fully populated page. The measured
// cost of focus() is diagnostic. Losing keyboard access is a test failure.
export async function focusTransfers([first, second]) {
  const pair = document.activeElement === first ? [second, first] : [first, second]
  const durations = []
  for (let cycle = 0; cycle < 3; cycle++) {
    for (const target of pair) {
      await new Promise(requestAnimationFrame)
      const start = performance.now()
      target.focus({ preventScroll: true })
      durations.push(performance.now() - start)
      if (document.activeElement !== target) throw new Error('The studio lost keyboard focus')
    }
  }
  return durations
}

// Measure on the page clock. Propagation is synchronous work between the
// capture and bubble listeners. rAF samples include the rendering schedule
// and are not a measurement of when the display presented the pixels.
export async function observeGesture(root) {
  const reading = await root.evaluateHandle(element => {
    const listener = new AbortController()
    const { signal } = listener
    const dispatch = {}, gaps = [], toPaint = {}
    let start, previous, frame, before, span, last
    // Event Timing includes input delay and rendering. Browsers round the
    // duration and omit short entries. An absent measurement is not zero.
    const collect = entries => {
      for (const event of entries) {
        if (start === undefined || event.startTime < start) continue
        if (['pointerdown', 'pointerup', 'click'].includes(event.name)) toPaint[event.name] = event.duration
      }
    }
    const timing = globalThis.PerformanceObserver?.supportedEntryTypes?.includes('event')
      ? new PerformanceObserver(list => collect(list.getEntries())) : null
    timing?.observe({ type: 'event', durationThreshold: 16 })
    function sample(time) {
      if (previous !== undefined) gaps.push(time - previous)
      previous = time
      frame = requestAnimationFrame(sample)
    }
    function around() {
      const now=performance.now()
      if(start!==undefined&&span===undefined&&last!==undefined) span=now-last
      last=now
      before=requestAnimationFrame(around)
    }
    before=requestAnimationFrame(around)
    for (const type of ['pointerdown', 'pointermove', 'pointerup', 'click']) {
      let began
      window.addEventListener(type, event => {
        if (start === undefined && type === 'pointerdown' && element.contains(event.target)) {
          start = event.timeStamp
          frame = requestAnimationFrame(sample)
        }
        if (start !== undefined) began = performance.now()
      }, { capture: true, signal })
      window.addEventListener(type, () => {
        if (began === undefined) return
        const elapsed = performance.now() - began
        ;(dispatch[type] ??= []).push(elapsed)
        began = undefined
      }, { signal })
    }
    return () => {
      cancelAnimationFrame(before)
      listener.abort()
      if (frame !== undefined) cancelAnimationFrame(frame)
      if (timing) {
        collect(timing.takeRecords())
        timing.disconnect()
      }
      return { dispatch, span, gaps, toPaint: timing ? toPaint : null }
    }
  })
  return async () => {
    try { return await reading.evaluate(stop => stop()) }
    finally { await reading.dispose() }
  }
}
