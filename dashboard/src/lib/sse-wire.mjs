/** A streaming endpoint's successful response has the SSE media type. */
export function isSseResponse(response) {
  const mime = response.headers.get('content-type')?.split(';', 1)[0]?.trim().toLowerCase()
  if (response.status === 200 && response.body && mime === 'text/event-stream') return true
  void response.body?.cancel().catch(() => {})
  return false
}

/** Feed decoded text in arrival order. Only an empty line completes a block. */
export function createSseParser(onEvent, options = {}) {
  let line = '', event = '', data = [], id = null
  let afterCR = false
  function processLine(text) {
    if (text === '') {
      if (data.length) onEvent(event || 'message', data.join('\n'), id)
      else if (id !== null) options.onCursor?.(id)
      event = ''
      data = []
      id = null
      return
    }
    const colon = text.indexOf(':')
    const field = colon < 0 ? text : text.slice(0, colon)
    const value = colon < 0 ? '' : text.slice(colon + (text.charAt(colon + 1) === ' ' ? 2 : 1))
    switch (field) {
      case 'event': event = value; break
      case 'data': data.push(value); break
      case 'id': if (!value.includes('\0')) id = value; break
      case 'retry':
        if (/^[0-9]+$/.test(value) && Number.isSafeInteger(Number(value))) options.onRetry?.(Number(value))
        break
    }
  }

  return (text) => {
    if (!text.length) return
    let start = afterCR && text[0] === '\n' ? 1 : 0
    afterCR = false
    const endings = /\r\n|[\r\n]/g
    endings.lastIndex = start
    let ending
    while ((ending = endings.exec(text)) !== null) {
      processLine(line + text.slice(start, ending.index))
      line = ''
      if (options.until?.()) return
      start = endings.lastIndex
      afterCR = ending[0] === '\r' && start === text.length
    }
    line += text.slice(start)
  }
}
