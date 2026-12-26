// The production console read, unchanged,
// behind a rules declaration like the one production puts before it. It
// needs the event drain of browser_ego_page_events_source.cjs before it.
const fs = require('node:fs');
const path = require('node:path');
const read = fs.readFileSync(path.join(__dirname, '../assets/browser/ego-console.js'), 'utf8');
module.exports = rules => 'const mascConsoleRules = ' + JSON.stringify(rules) + ';\n' + read;
