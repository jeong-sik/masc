// page.html in an app built with Electron. What the page says of itself goes into the file that DIARY names. Electron
// itself writes warnings to the same console.
const { appendFileSync } = require('node:fs')
const { join } = require('node:path')
const { app, BrowserWindow } = require('electron')

app.whenReady().then(async () => {
  const window = new BrowserWindow({ width: 700, height: 560, show: false })
  // What a button does that the page cannot do itself. The first window over it is as large as it is, and the next one
  // larger.
  let more = 0
  const does = {
    Show: () => window.showInactive(),
    Cover: () => {
      const { x, y, width, height } = window.getBounds()
      const place = { x: x - more, y: y - more, width: width + 2 * more, height: height + 2 * more }
      new BrowserWindow({ ...place, title: 'Over it', show: false }).showInactive()
      more += 20
    },
  }
  window.webContents.on('console-message', ({ message }) => {
    if (!message.startsWith('{')) return
    appendFileSync(process.env.DIARY, message + '\n')
    does[JSON.parse(message).name]?.()
  })
  await window.loadFile(join(__dirname, 'page.html'))
  window.once('show', () => appendFileSync(process.env.DIARY, JSON.stringify({ what: 'shown' }) + '\n'))
  window.showInactive()
})
