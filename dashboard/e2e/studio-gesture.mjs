// Switch between real controls on the fully populated page. The measured
// cost of focus() is diagnostic. Losing keyboard access is a test failure.
export async function focusTransfers([first, second]) {
  const pair = document.activeElement === first ? [second, first] : [first, second]
  const candidates=[]
  function findRules(style) {for(const rule of style.cssRules??[]) {
    if(rule.selectorText?.includes('.dtable-wrap') && rule.style?.getPropertyValue('--dtable-selection'))candidates.push(rule)
    if(rule.cssRules)findRules(rule)
    if(rule.styleSheet)findRules(rule.styleSheet)
  }}
  for(const style of document.styleSheets)try{findRules(style)}catch{}
  if(candidates.length!==1)throw Error('expected the shared selection rule')
  const rule=candidates[0], selector=rule.selectorText, text=rule.style.cssText
  const trials=[]
  const music=!!first.closest('.music-studio')
  for(const mode of music?['before','after','after','before']:['after','before','before','after']){
    rule.selectorText=mode==='before'?'.dtable-wrap:not(:focus-within) .dtable tbody tr[data-selected="true"]':selector
    rule.style.cssText=mode==='before'?'background:var(--selection-bg-inactive)':text
    await new Promise(requestAnimationFrame)
    await new Promise(requestAnimationFrame)
    const durations = []
    const gaps=[]
    let last=await new Promise(requestAnimationFrame)
    for (let cycle = 0; cycle < 3; cycle++) {
      for (const target of pair) {
        const start = performance.now()
        target.focus({ preventScroll: true })
        durations.push(performance.now() - start)
        if (document.activeElement !== target) throw new Error('The studio lost keyboard focus')
        const now=await new Promise(requestAnimationFrame)
        gaps.push(now-last);last=now
      }
    }
    trials.push({mode,durations,gaps})
  }
  rule.selectorText=selector
  rule.style.cssText=text
  return {trials,elements:document.querySelectorAll('*').length,tables:document.querySelectorAll('.dtable-wrap').length}
}

// Measure on the page clock. Propagation is synchronous work between the
// capture and bubble listeners. rAF samples include the rendering schedule
// and are not a measurement of when the display presented the pixels.
export async function observeGesture(root) {
  const reading = await root.evaluateHandle(element => {
    const listener = new AbortController()
    const { signal } = listener
    const dispatch = {}, gaps = [], toPaint = {}
    let start, previous, frame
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
      listener.abort()
      if (frame !== undefined) cancelAnimationFrame(frame)
      if (timing) {
        collect(timing.takeRecords())
        timing.disconnect()
      }
      return { dispatch, gaps, toPaint: timing ? toPaint : null }
    }
  })
  return async () => {
    try { return await reading.evaluate(stop => stop()) }
    finally { await reading.dispose() }
  }
}
