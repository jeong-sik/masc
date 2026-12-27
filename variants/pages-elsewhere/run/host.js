// Runs in the page that holds the frame.
const asked = new URLSearchParams(location.search), way = asked.get('way'), sandbox = asked.get('sandbox'), docs = await (await fetch('/docs.json')).json()
const heard = window.heard = []
const fresh = () => { const frame = document.createElement('iframe'); if (sandbox !== null) frame.setAttribute('sandbox', sandbox); return frame }
const GOAL = /^([a-z][a-z\d]*(?:-[a-z\d]+)*)\.html(?:\?[^#]*)?(#.+)?$/, pageOf = address => { const goal = GOAL.exec(address ?? ''); return goal && docs.pages[goal[1]] === undefined ? undefined : goal?.[1] }

/** The page itself, and this document hears what is pressed in it. Each page comes in a frame of its own, so that nothing is added to where the browser goes back to. */
function show(name) {
  const frame = fresh(), before = document.querySelector('iframe')
  frame.addEventListener('load', () => {
    before?.remove()
    const inside = frame.contentDocument
    heard.push(inside ? `opened ${name}` : `cannot look into ${name}`)
    if (!inside) return
    for (const a of inside.querySelectorAll('a[href^="#"]')) a.setAttribute('href', `about:srcdoc${a.getAttribute('href')}`)
    inside.addEventListener('click', event => {
      const href = event.target.closest?.('a[href]')?.getAttribute('href')
      heard.push(`click ${href ?? event.target.tagName}`)
      if (href === undefined || href.startsWith('about:srcdoc#')) return
      event.preventDefault()
      const to = pageOf(href)
      if (to) show(to)
    })
    inside.addEventListener('submit', event => {
      event.preventDefault()
      const to = pageOf(event.submitter?.getAttribute('formaction') ?? event.target.getAttribute('action'))
      heard.push(`submit ${to}`)
      if (to) show(to)
    })
  })
  frame.srcdoc = docs.pages[name]
  document.body.append(frame)
}

if (way === 'pages') show('a')
else {
  const frame = fresh(), html = docs[asked.get('doc')]
  if (way === 'srcdoc') frame.srcdoc = html
  else frame.src = URL.createObjectURL(new Blob([html], { type: 'text/html' }))
  frame.addEventListener('load', () => { heard.push('loaded') })
  document.body.append(frame)
}
window.ready = true
