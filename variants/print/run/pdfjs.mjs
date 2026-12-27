// Draws the first page of a PDF as Firefox does, with the program that Firefox has for it.
//   node pdfjs.mjs IN.pdf OUT.png SCALE     (installed in /tmp/js by run.sh)
import { readFileSync, writeFileSync } from 'node:fs'
const dist = '/tmp/js/node_modules/pdfjs-dist/', [, , file, to, scale] = process.argv
const { getDocument } = await import(`${dist}legacy/build/pdf.mjs`)
const pdf = await getDocument({ data: new Uint8Array(readFileSync(file)), cMapUrl: `${dist}cmaps/`, cMapPacked: true, standardFontDataUrl: `${dist}standard_fonts/` }).promise
const page = await pdf.getPage(1), viewport = page.getViewport({ scale: Number(scale) }), { canvas, context } = pdf.canvasFactory.create(Math.ceil(viewport.width), Math.ceil(viewport.height))
await page.render({ canvasContext: context, viewport }).promise
writeFileSync(to, canvas.toBuffer('image/png'))
process.exit(0)
