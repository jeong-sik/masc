const args = arguments[0];
try {
  if (args.expectedUrl !== undefined && args.expectedUrl !== location.href) throw new Error('page_url_changed');
  const target = spec => {
    let element;
    if (spec.selector !== undefined) {
      let found;
      try { found = document.querySelectorAll(spec.selector); }
      catch { throw new Error('invalid_css_selector'); }
      if (found.length !== 1) throw new Error(found.length ? 'selector_is_ambiguous' : 'element_not_found');
      element = found[0];
    } else element = browserScene({...spec,mode:'resolve'});
    if (!element.isConnected) throw new Error('element_detached');
    if ((args.action === 'click' || args.action === 'double_click')) {
      const activationTarget = (element.localName === 'label' && element.control) || element;
      if (activationTarget.matches(':disabled')) throw new Error('element_disabled');
      for (const start of new Set([element,activationTarget]))
        for (let node = start; node; node = node.parentElement || node.getRootNode().host)
          if (node.getAttribute?.('aria-disabled') === 'true') throw new Error('element_disabled');
    }
    if (getComputedStyle(element).visibility !== 'visible') throw new Error('element_not_visible');
    for (let node = element; node; node = node.parentElement || node.getRootNode().host) {
      const style = getComputedStyle(node);
      if (style.display === 'none' || Number(style.opacity) === 0)
        throw new Error('element_not_visible');
    }
    const rects = Array.from(element.getClientRects());
    // display:contents labels have no box of their own. Their visible text
    // still activates the associated control through native label behavior.
    if ((args.action === 'click' || args.action === 'double_click') && element.localName === 'label') {
      const walker = document.createTreeWalker(element,NodeFilter.SHOW_TEXT);
      while (walker.nextNode()) {
        const text = walker.currentNode, parent = text.parentElement;
        if (!text.textContent.trim() || !parent || getComputedStyle(parent).visibility !== 'visible') continue;
        let hidden = false;
        for (let node = parent; node; node = node.parentElement) {
          const style = getComputedStyle(node);
          if (style.display === 'none' || Number(style.opacity) === 0) { hidden = true; break; }
        }
        if (hidden) continue;
        const range = document.createRange(); range.selectNodeContents(text);
        rects.push(...Array.from(range.getClientRects()).filter(rect => rect.width > 0 && rect.height > 0));
      }
    }
    const containsPointer = (x,y) => {
      let hit = document.elementFromPoint(x,y);
      while (hit?.shadowRoot?.elementFromPoint) {
        const next = hit.shadowRoot.elementFromPoint(x,y);
        if (!next || next === hit) break;
        hit = next;
      }
      for (let node = hit; node; node = node.parentElement || node.getRootNode().host)
        if (node === element) return true;
      return false;
    };
    const point = (x,y) => ({x:x/innerWidth,y:y/innerHeight});
    for (const rect of rects) {
      const left = Math.max(0,rect.left), right = Math.min(innerWidth,rect.right);
      const top = Math.max(0,rect.top), bottom = Math.min(innerHeight,rect.bottom);
      if (right <= left || bottom <= top) continue;
      const x = Math.floor((left+right)/2), y = Math.floor((top+bottom)/2);
      if (!containsPointer(x,y)) continue;
      return {point:point(x,y)};
    }
    if (!rects.some(rect =>
      rect.right > 0 && rect.bottom > 0 && rect.left < innerWidth && rect.top < innerHeight))
      throw new Error('element_outside_viewport');
    throw new Error('element_pointer_obstructed');
  };
  return {point:target(args).point,url:location.href,viewport:browserScene({mode:'viewport'})};
} catch (error) {
  return {interactionFailure:{message:String(error?.message ?? error),effectStarted:false}};
}
