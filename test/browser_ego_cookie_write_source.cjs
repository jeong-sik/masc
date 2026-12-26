// The production cookie write, unchanged:
// an async function of the Page, the step's arguments and the error reason.
const fs = require('node:fs');
const path = require('node:path');
module.exports = fs.readFileSync(path.join(__dirname, '../assets/browser/ego-cookie-write.js'), 'utf8');
