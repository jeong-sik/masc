// The production event drain, unchanged,
// behind the rules declaration production puts before it. A test that runs a
// step script which drains a Page's events loads this text first.
const fs = require('node:fs');
const path = require('node:path');
const drain = fs.readFileSync(path.join(__dirname, '../assets/browser/ego-page-events.js'), 'utf8');
const productionRules = {requests: 200, pathBytes: 500, headerNames: 64, egoBuffer: 10000, redacted: 'REDACTED'};
module.exports = (rules = productionRules) => 'const mascNetworkRules = ' + JSON.stringify(rules) + ';\n' + drain;
