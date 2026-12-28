// Measure on the page clock. Propagation is synchronous work between the
// capture and bubble listeners. rAF samples include the rendering schedule
// and are not a measurement of when the display presented the pixels.
export async function observeGesture(root) {
  const reading = await root.evaluateHandle(element => {
    const listener = new AbortController()
    const { signal } = listener
    const dispatch = {}, gaps = []
    let start, previous, frame
    function sample(time) {
      if (previous !== undefined) gaps.push(time - previous)
      previous = time
      frame = requestAnimationFrame(sample)
    }
    for (const type of ['pointerdown', 'pointermove', 'pointerup', 'click']) {
      let began
      window.addEventListener(type, event => {
        if (start === undefined && type === 'pointerdown' && element.contains(event.target)) {
          start = performance.now()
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
      listener.abort()
      if (frame !== undefined) cancelAnimationFrame(frame)
      return { dispatch, gaps }
    }
  })
  return async () => {
    try { return await reading.evaluate(stop => stop()) }
    finally { await reading.dispose() }
  }
}
