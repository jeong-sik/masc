// Execute the shipped wrapper of the text and scene reads against a document
// in each state. A real browser's parser is not exercised here.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const test = require('node:test');

const script = fs.readFileSync(path.resolve(__dirname, '../assets/browser/say-loading.js'), 'utf8');
const page = { url: 'https://example.invalid/', text: 'the first part', truncated: false };
const read = readyState => JSON.parse(vm.runInNewContext(
  `${script}\nJSON.stringify(sayLoading(${JSON.stringify(page)}))`, { document: { readyState } }));

test('a page still being parsed is answered and says so', () => {
  assert.deepEqual(read('loading'), { ...page, documentLoading: true });
});

test('a parsed page is answered as it was', () => {
  assert.deepEqual(read('interactive'), page);
  assert.deepEqual(read('complete'), page);
});
