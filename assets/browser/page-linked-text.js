// The words of this document as they are drawn, up to [arguments[0]] Unicode
// code points, with the address of each link beside it. An address on the site
// of the page is written from its slash on. It is all read in one step, so the
// words are those of the document that [url] names. A frame is another
// document, which can be of another site: its address stands in its place.
// A link to a part of the page has no address here, since that part is read
// already. One whose part is a path, as pages that route by it write, has.
const cap = arguments[0], here = location.href.split('#')[0], site = location.origin + '/';
const wordless = new Set(['script', 'style', 'noscript', 'template', 'svg', 'canvas', 'video', 'audio', 'object', 'textarea']);
const lines = [];
let line = '';
const end = () => { if (line.trim() !== '') lines.push(line.trimEnd()); line = ''; };
const say = words => { line += line === '' || line.endsWith(' ') ? words.trimStart() : words; };
const address = href => {
  const [page, part] = href.split('#');
  if (!/^https?:/.test(href) || (page === here && part !== undefined && !/^[!/]/.test(part))) return '';
  return href.startsWith(site) && href[site.length] !== '/' ? href.slice(site.length - 1) : href;
};
const read = (node, around) => {
  if (node.nodeType === Node.TEXT_NODE) {
    if (around.visibility !== 'visible') return;
    if (!/^(pre|break-spaces)/.test(around.whiteSpace)) return say(node.data.replace(/\s+/g, ' '));
    const [first, ...rest] = node.data.split('\n');
    line += first;
    for (const next of rest) { end(); line = next; }
    return;
  }
  if (node.nodeType !== Node.ELEMENT_NODE || wordless.has(node.localName)) return;
  const style = getComputedStyle(node), name = node.localName;
  if (style.display === 'none') return;
  const cell = style.display === 'table-cell', block = !cell && !/^(inline|contents|ruby)/.test(style.display);
  if (block || name === 'br') end();
  if (name === 'iframe' || name === 'frame') {
    const to = node.offsetWidth > 1 && node.offsetHeight > 1 ? address(node.src) : '';
    if (to !== '') say(` [frame: ${to}] `);
  } else if (name === 'select') {
    say(` ${Array.from(node.selectedOptions, option => option.label).join(', ')} `);
  } else {
    if (name === 'img') say(node.alt);
    const [before, said] = [lines.length, line];
    const slotted = name === 'slot' ? node.assignedNodes() : [];
    for (const child of node.shadowRoot?.childNodes ?? (slotted.length > 0 ? slotted : node.childNodes)) read(child, style);
    const to = name === 'a' && node.href !== '' ? address(node.href) : '';
    if (to !== '' && style.visibility === 'visible') {
      if (lines.length === before && line === said) say(node.getAttribute('aria-label') ?? node.title);
      say(` (${to})`);
    }
  }
  if (cell && line.trim() !== '') say(' | ');
  if (block) end();
};
if (document.body !== null) read(document.body, getComputedStyle(document.body));
end();
const chars = Array.from(lines.join('\n'));
return {url:location.href,title:document.title,text:chars.slice(0,cap).join(''),chars:chars.length,truncated:chars.length>cap};
