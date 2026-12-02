#!/usr/bin/env node
import { readFileSync, writeSync } from 'node:fs';
import { renderDocument } from './engine.mjs';

const protocolVersion = 2;

if (process.argv.length === 3 && process.argv[2] === '--help') {
  console.log('masc-pele: read {format:mermaid|svg|graph|chart,source,maxWidth,fontSize?,now?,colors?,raster?:{width,height,crop?:{left,top,right,bottom}}} JSON from stdin; write PNG to stdout');
} else {
  try {
    const request = JSON.parse(readFileSync(0, 'utf8'));
    let onProgress;
    if (Object.hasOwn(request, 'protocol')) {
      if (request.protocol !== protocolVersion) throw new TypeError('unsupported Pele protocol');
      writeSync(1, `masc-pele-protocol:${protocolVersion}\n`);
      if (request.progress === true) {
        // Write the frame before entering synchronous SVG/font or pixel work.
        // PNG starts with 0x89, so the zero marker cannot collide with it.
        onProgress = phase => writeSync(1, Buffer.from([0, phase]));
      }
    }
    const result = renderDocument(request, onProgress);
    process.stdout.write(result.png);
  } catch (error) {
    // Errors can contain untrusted source. Emit plain diagnostics only on stderr.
    const diagnostic = error.message.replace(/[\u0000-\u0008\u000b-\u001f\u007f-\u009f]/g,
      value => `\\u${value.charCodeAt(0).toString(16).padStart(4, '0')}`);
    process.stderr.write(`${diagnostic}\n`);
    process.exitCode = 1;
  }
}
