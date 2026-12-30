const assert = require('node:assert/strict');
const {readFileSync} = require('node:fs');
const {webcrypto} = require('node:crypto');
const path = require('node:path');
const vm = require('node:vm');

const root = path.resolve(__dirname, '..');
const source = readFileSync(path.join(root, 'assets/browser/scene.js'), 'utf8');
const limit = 1024 * 1024;
const rect = {x:0, y:0, width:10, height:10, right:10, bottom:10};

// The DOM seam preserves SHOW_TEXT source order without mutating nodes.
const NodeFilter = {SHOW_TEXT:4};
function createTreeWalker(root, whatToShow) {
  assert.equal(whatToShow, NodeFilter.SHOW_TEXT);
  const pending=Array.from(root.childNodes || []).reverse();
  return {currentNode:root, nextNode() {
    while (pending.length) {
      const node=pending.pop();
      if (node.nodeType===3) {this.currentNode=node;return true;}
      for (let i=(node.childNodes || []).length-1;i>=0;i--) pending.push(node.childNodes[i]);
    }
    return false;
  }};
}

function fixture({extraNodes = () => [], extraGlobals = {}} = {}) {
  const document = {title:'ordinary HTTP page', documentElement:{}, body:{childNodes:[]},
    baseURI:'http://example.test/path', createTreeWalker,
    createRange:() => ({selectNodeContents() {}, getClientRects:() => [rect]})};
  const style = {display:'block', visibility:'visible', opacity:'1', color:'rgb(0, 0, 0)',
    fontSize:'16px', fontWeight:'400', whiteSpace:'normal'};
  const link = {nodeType:1, localName:'a', innerText:'A', parentElement:null,
    isConnected:true, ownerDocument:document, childNodes:[],
    hasAttribute:name => name === 'href', getAttribute:() => null, matches:selector => selector !== ':disabled',
    getClientRects:() => [rect], click:() => {}};
  link.href='http://example.test/observed';
  document.body.childNodes.push(link);
  for (const node of extraNodes(document)) document.body.childNodes.push(node);
  const context = vm.createContext({document, NodeFilter, ...extraGlobals,
    location:{href:'http://example.test/path?identity=exact#fragment'},
    innerWidth:800, innerHeight:600, scrollX:0, scrollY:0,
    getComputedStyle:element => element.style ? {...style, ...element.style} : style, HTMLInputElement:class {}, HTMLTextAreaElement:class {},
    // Model insecure-context WebCrypto: getRandomValues exists, randomUUID does not.
    crypto:{getRandomValues:array => webcrypto.getRandomValues(array)}, TextEncoder, URL});
  vm.runInContext('globalThis.window = globalThis', context);
  vm.runInContext(source, context);
  return {document, style, link, context,
    read:() => vm.runInContext("browserScene({mode:'read',maxChars:1})", context)};
}

const normal = fixture();
const first = normal.read();
assert.match(first.documentId, /^[a-f0-9]{32}$/);
assert.equal(normal.read().documentId, first.documentId, 'repeat read preserves document identity');
assert.equal(first.url, normal.context.location.href, 'complete URL identity survives');
assert.equal(first.nodes.length, 1);
assert.equal(first.nodes[0].href, 'http://example.test/observed');
assert.ok(Buffer.byteLength(JSON.stringify(first), 'utf8') <= limit);
const oldId = first.documentId;
normal.document.documentElement = {};
assert.notEqual(normal.read().documentId, oldId, 'new document gets fresh random identity');

// XLink is the SVG spelling of href. An HTML anchor that carries only an
// xlink:href has an empty .href, and resolving "" against baseURI advertised
// the current page as the destination -- selecting that control reloaded the
// page instead of following anything.
class SVGAElement {}
const xlinkNode = (document, {svg, id}) => {
  const node = {nodeType:1, localName:'a', innerText:id, parentElement:null,
    isConnected:true, ownerDocument:document, childNodes:[],
    hasAttribute:() => false,
    hasAttributeNS:(ns, name) =>
      ns === 'http://www.w3.org/1999/xlink' && name === 'href',
    getAttribute:() => null, matches:selector => selector !== ':disabled',
    getClientRects:() => [rect]};
  if (!svg) { node.href = ''; return node; }
  return Object.assign(new SVGAElement(),
    {...node, href:{baseVal:'http://example.test/svg-destination'}});
};
const xlink = fixture({
  extraGlobals:{SVGAElement},
  extraNodes:document =>
    [xlinkNode(document, {svg:false, id:'H'}), xlinkNode(document, {svg:true, id:'S'})],
});
const withXlink = vm.runInContext("browserScene({mode:'read',maxChars:1000})", xlink.context);
assert.equal(withXlink.nodes.length, 3, 'both XLink anchors stay observed controls');
const [, htmlXlink, svgXlink] = withXlink.nodes;
assert.equal('href' in htmlXlink, false,
  'an HTML anchor with only xlink:href advertises no destination');
assert.equal(svgXlink.href, 'http://example.test/svg-destination',
  'an SVG anchor is still followed through XLink');
const follow = node => {
  xlink.context.reference = {mode:'resolve_link',documentId:withXlink.documentId,nodeId:node.nodeId};
  return vm.runInContext('browserScene(reference)', xlink.context);
};
assert.throws(() => follow(htmlXlink), /scene_link_not_observed/,
  'an anchor without a destination cannot be followed');
assert.equal(follow(svgXlink), xlink.document.body.childNodes[2]);

// A recycled anchor remains the same DOM object, but not the same observation.
const recycled = fixture();
const observed = recycled.read();
recycled.context.reference = {mode:'resolve_link',documentId:observed.documentId,nodeId:observed.nodes[0].nodeId};
assert.equal(vm.runInContext('browserScene(reference)',recycled.context),recycled.link);
recycled.link.href='http://example.test/recycled';
assert.throws(() => vm.runInContext('browserScene(reference)',recycled.context), /scene_link_destination_changed/);
const reread=recycled.read();
assert.notEqual(reread.nodes[0].nodeId,observed.nodes[0].nodeId);
assert.throws(() => vm.runInContext('browserScene(reference)',recycled.context), /scene_node_detached/,
  'a newer read retires the old reference instead of repinning it');
recycled.context.reference.nodeId=reread.nodes[0].nodeId;
assert.equal(vm.runInContext('browserScene(reference)',recycled.context),recycled.link);

for (const [name, alter] of [
  ['UTF-8 title', f => { f.document.title = '🙂'.repeat(300000); }],
  ['JSON escaping', f => { f.document.title = '"'.repeat(600000); }],
  ['complete URL', f => { f.context.location.href = 'http://example.test/' + 'x'.repeat(9 * limit); }],
]) {
  const f = fixture();
  alter(f);
  assert.throws(f.read, /scene_response_exceeds_1_mib/, `${name} identity must remain complete`);
}
for (const [name, alter] of [
  ['observed href', f => { f.link.href = 'http://example.test/' + 'x'.repeat(9 * limit); }],
  ['node style metadata', f => { f.style.fontWeight = 'x'.repeat(2 * limit); }],
  ['rectangle arrays', f => { f.link.getClientRects = () => Array(30000).fill(rect); }],
]) {
  const f = fixture(); alter(f);
  const scene=f.read();
  assert.equal(scene.truncated,true,`${name} cannot erase the identity envelope`);
  assert.equal(scene.nodes.length,0,`${name} cannot cross the byte ceiling`);
  assert.equal(scene.url,f.context.location.href);
  assert.equal(scene.documentId,f.read().documentId);
  assert.ok(Buffer.byteLength(JSON.stringify(scene),'utf8') <= limit);
}
const dense=fixture({extraNodes:document => Array.from({length:6000},() => ({
  nodeType:1,localName:'a',innerText:'🙂"',parentElement:null,isConnected:true,
  ownerDocument:document,childNodes:[],href:'http://example.test/item',
  hasAttribute:name => name === 'href',getAttribute:() => null,
  matches:selector => selector !== ':disabled',getClientRects:() => [rect],click:() => {},
}))});
const denseScene=vm.runInContext("browserScene({mode:'read',maxChars:100000})",dense.context);
assert.equal(denseScene.truncated,true,'dense short nodes stop at the actual byte ceiling');
assert.ok(denseScene.nodes.length > 0 && denseScene.nodes.length < 6001);
assert.equal(denseScene.url,dense.context.location.href);
assert.equal(denseScene.documentId,dense.read().documentId);
const denseBytes=Buffer.byteLength(JSON.stringify(denseScene),'utf8');
assert.ok(denseBytes <= limit,'partial result remains valid JSON within the actual ceiling');
const nextNode=denseScene.nodes.at(-1);
assert.ok(Buffer.byteLength(JSON.stringify({...denseScene,
  nodes:[...denseScene.nodes,nextNode],chars:denseScene.chars+Array.from(nextNode.text).length}),'utf8') > limit,
  'one more representative node exceeds the actual ceiling; there is no hidden node quota or reserve');
const firstDense=denseScene.nodes[0];
dense.context.reference={mode:'resolve_link',documentId:denseScene.documentId,nodeId:firstDense.nodeId};
assert.equal(vm.runInContext('browserScene(reference)',dense.context),dense.link,
  'partial payload retains usable observed node identity');

// innerText also holds what the page hides, so a control with a hidden part is
// read piece by piece. The pieces must not run together.
const text = value => ({nodeType:3, textContent:value});
const nested = (localName, style, ...childNodes) => {
  const node = {nodeType:1, localName, style, childNodes, parentElement:null, isConnected:true,
    innerText:'text with a hidden part', hasAttribute:() => false, getAttribute:() => null,
    matches:selector => localName === 'button' && selector !== ':disabled',
    getClientRects:() => [rect], click:() => {}};
  for (const child of childNodes) child.parentElement = node;
  return node;
};
const hidden = () => nested('span', {opacity:'0'}, text('secret'));
const pieces = fixture({extraNodes:document => [
  nested('button', {}, nested('span', {display:'block'}, text('Save')),
    nested('span', {display:'block'}, text('draft')), hidden()),
  nested('button', {}, nested('span', {display:'table-cell'}, text('Left')),
    nested('span', {display:'table-cell'}, text('Right')), hidden()),
  nested('button', {}, text('Save'), nested('br', {display:'inline'}), text('draft'), hidden()),
].map(node => Object.assign(node, {ownerDocument:document}))});
const pieced = vm.runInContext("browserScene({mode:'read',maxChars:1000})", pieces.context);
assert.deepEqual(Array.from(pieced.nodes, node => node.text),
  ['A', 'Save\ndraft', 'Left\tRight', 'Save\ndraft']);
