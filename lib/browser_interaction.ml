(** Closed browser interactions. Caller strings are values, never script source. *)
type request = { route : Browser_selection.preference; tab_id : int;
  expected_url : string option; action : Browser_lane.interaction }
open Result.Syntax
let route_names = ["clientId"]
let wire_fields = "tabId" :: "expectedUrl" :: "action" :: Browser_interaction_arguments.names

(* An action on what the caller saw names the page it was seen on. A selector,
   a scene node and a scroll of the page stand on their own. *)
let needs_expected_url : Browser_lane.interaction -> bool = function
  | Click _ | Click_node _ | Fill _ | Fill_node _ | Select_option _ | Scroll _ -> false
  | Click_target _ | Fill_target _ | Hover_target _ | Double_click_target _
  | Double_click _ | Hover _ | Drag_to _ | Follow_link _ | Type_text _ | Press_key _
  | Click_at _ | Double_click_at _ | Hover_at _ | Scroll_at _ | Tap_at _ | Swipe _
  | Set_viewport _ | Activate_tab -> true

let parse json =
  (* The Add-on wire, the HTTP view and the ego worker also name the live
     lane; a Keeper names only the client (see [route_names]). *)
  let* fields = Json_decode_fields.object_fields ~context:"browser interaction" ~required:[]
    ~optional:("lane" :: route_names @ wire_fields) json in
  let place, rest = List.partition (fun (key, _) -> List.mem key ["lane"; "tabId"; "clientId"]) fields in
  let* { Browser_surface.route; tab_id } = Browser_surface.parse_request (`Assoc place) in
  let* tab_id = Option.to_result ~none:"tabId is required" tab_id in
  let* expected_url = match List.assoc_opt "expectedUrl" rest with
    | None -> Ok None
    | Some (`String url) when String.trim url <> "" -> Ok (Some url)
    | Some _ -> Error "expectedUrl must be a nonempty string" in
  let* action = match List.assoc_opt "action" rest with
    | Some (`String action) ->
      List.filter (fun (key, _) -> not (List.mem key ["expectedUrl"; "action"])) rest
      |> Browser_interaction_arguments.read ~action
    | None | Some _ -> Error "action must be text" in
  let refused reason = Error (Browser_lane.interaction_verb action ^ " requires " ^ reason) in
  let* () = match route with
    | Automatic when action = Browser_lane.Activate_tab -> refused "the observed clientId"
    | Automatic | Exact _ -> Ok () in
  let+ () = match expected_url with
    | None when needs_expected_url action -> refused "expectedUrl, the URL of the page you observed"
    | None | Some _ -> Ok () in
  { route; tab_id; expected_url; action }

let script = {js|function interactInPage(args) {
  let effectStarted = false;
  let selectedValues;
  try {
  if (args.expectedUrl !== undefined && args.expectedUrl !== location.href)
    throw new Error("page_url_changed");
  const before = location.href;
  // The same predicate the scene admits a control by (browser_scene_script.ml
  // `rendered`/`visible`). display and opacity take effect through ancestors,
  // so a page that withdrew the target by setting opacity 0 on a wrapper
  // leaves an element that still reports client rects and its own computed
  // display. Checking only the element acted on a link the read surface had
  // already stopped showing.
  const labelTextRects = (element, admit = rects => Array.from(rects)) => {
    if (element.localName !== 'label') return [];
    const walker = document.createTreeWalker(element, NodeFilter.SHOW_TEXT), rects = [];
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
      rects.push(...admit(range.getClientRects(), parent).filter(r => r.width > 0 && r.height > 0));
    }
    return rects;
  };
  const observable = element => {
    if (!element.getClientRects().length && !labelTextRects(element).length) return false;
    if (getComputedStyle(element).visibility !== 'visible') return false;
    for (let node = element; node; node = node.parentElement) {
      const style = getComputedStyle(node);
      if (style.display === 'none' || Number(style.opacity) === 0) return false;
    }
    return true;
  };
  if (args.action === "follow_link") {
    const element = browserScene({...args,mode:'resolve_link'});
    if (!(element instanceof HTMLAnchorElement) && !(typeof SVGAElement !== 'undefined' && element instanceof SVGAElement))
      throw new Error('follow_link_requires_anchor');
    if (!observable(element)) throw new Error('element_not_visible');
    const target = element.getAttribute('target') ?? document.querySelector('base[target]')?.getAttribute('target') ?? '';
    const normalizedTarget = target.toLowerCase();
    const sameTab = normalizedTarget === '' || normalizedTarget === '_self'
      || (window === window.top && (normalizedTarget === '_top' || normalizedTarget === '_parent'));
    if (!sameTab) throw new Error('follow_link_requires_same_tab');
    const rel = (element.getAttribute('rel') || '').toLowerCase().split(/\s+/);
    if (rel.includes('noreferrer') || element.hasAttribute('referrerpolicy'))
      throw new Error('follow_link_referrer_policy_unsupported');
    if (element.hasAttribute('download')) throw new Error('follow_link_rejects_download');
    const rawHref = typeof element.href === 'string' ? element.href : element.href.baseVal;
    const destination = new URL(rawHref, element.baseURI || document.baseURI || location.href);
    if (!['http:','https:'].includes(destination.protocol)) throw new Error('follow_link_requires_http_url');
    const result = {action:args.action,urlBefore:before,url:before,destinationUrl:destination.href,
      navigationSource:{url:before,documentId:args.documentId},
      title:document.title,scrollX:scrollX,scrollY:scrollY};
    // Follow the observed href directly: page click handlers cannot redirect
    // this primitive into window.open or an unrelated application action.
    effectStarted = true;
    location.assign(destination.href);
    return result;
  }
  if (args.action === "click_at" || args.action === "scroll_at") {
    const current = browserScene({mode:'viewport'}), expected = args.viewport;
    if (!expected || Object.keys(current).some(key => current[key] !== expected[key]))
      throw new Error('observed_viewport_changed');
    const point = args.point;
    if (!point || !Number.isFinite(point.x) || !Number.isFinite(point.y)
        || point.x < 0 || point.x >= 1 || point.y < 0 || point.y >= 1)
      throw new Error('invalid_viewport_point');
    let element = document.elementFromPoint(point.x * innerWidth, point.y * innerHeight);
    if (!element) throw new Error('point_has_no_element');
    if (args.action === 'click_at') {
      if (typeof element.click !== 'function') throw new Error('point_has_no_clickable_element');
      if (element.matches(':disabled')) throw new Error('element_disabled');
    effectStarted = true;
      element.click();
    } else {
      if (!Number.isSafeInteger(args.x) || !Number.isSafeInteger(args.y))
        throw new Error('scroll_coordinates_must_be_integers');
      // Hit testing stops at shadow hosts and frame elements. Resolve both
      // before scrolling; never redirect an inaccessible frame hit to its page.
      let hitWindow = window, hitX = point.x * innerWidth, hitY = point.y * innerHeight;
      for (;;) {
        if (element.shadowRoot && typeof element.shadowRoot.elementFromPoint === 'function') {
          const inner = element.shadowRoot.elementFromPoint(hitX, hitY);
          if (inner && inner !== element) { element = inner; continue; }
        }
        if (element.localName !== 'iframe' && element.localName !== 'frame') break;
        let childDocument;
        try { childDocument = element.contentDocument; }
        catch { throw new Error('scroll_frame_inaccessible'); }
        if (!childDocument || !childDocument.defaultView) throw new Error('scroll_frame_inaccessible');
        // A bounding rectangle cannot invert rotation, skew or perspective.
        // Reject transformed frames/ancestors before either scroll axis acts.
        for (let node = element; node; node = node.parentElement || node.getRootNode().host) {
          const style = hitWindow.getComputedStyle(node);
          if (style.transform !== 'none' || style.perspective !== 'none'
              || (style.rotate && style.rotate !== 'none')
              || (style.scale && style.scale !== 'none')
              || (style.translate && style.translate !== 'none')
              || (style.zoom && style.zoom !== 'normal' && Number(style.zoom) !== 1))
            throw new Error('scroll_frame_geometry_unsupported');
        }
        const rect = element.getBoundingClientRect(), style = hitWindow.getComputedStyle(element);
        hitX -= rect.left + element.clientLeft + Number.parseFloat(style.paddingLeft);
        hitY -= rect.top + element.clientTop + Number.parseFloat(style.paddingTop);
        hitWindow = childDocument.defaultView;
        if (hitX < 0 || hitY < 0 || hitX >= hitWindow.innerWidth || hitY >= hitWindow.innerHeight)
          throw new Error('scroll_point_outside_frame_content');
        element = childDocument.elementFromPoint(hitX, hitY);
        if (!element) throw new Error('point_has_no_element');
      }
      // Follow actual scroll containers under the pointer. Slack's message
      // pane scrolls independently of document.body and its channel sidebar.
      const scrollAxis = (delta, axis) => {
        if (delta === 0) return;
        const vertical = axis === 'y';
        for (let node = element; node; node = node.parentElement || node.getRootNode().host) {
          const style = hitWindow.getComputedStyle(node);
          const overflow = vertical ? style.overflowY : style.overflowX;
          const position = vertical ? node.scrollTop : node.scrollLeft;
          const maximum = vertical ? node.scrollHeight-node.clientHeight : node.scrollWidth-node.clientWidth;
          if ((overflow === 'auto' || overflow === 'scroll') && maximum > 0) {
            node.scrollBy({left:vertical ? 0 : delta,top:vertical ? delta : 0,behavior:'instant'});
            const after = vertical ? node.scrollTop : node.scrollLeft;
            // Reverse-flow chat and RTL scrollers may have negative positions.
            // The browser's actual movement establishes consumption, not a range guess.
            if (after !== position) return;
            const chain = vertical ? style.overscrollBehaviorY : style.overscrollBehaviorX;
            if (chain === 'contain' || chain === 'none') return;
          }
        }
        hitWindow.scrollBy({left:vertical ? 0 : delta,top:vertical ? delta : 0,behavior:'instant'});
      };
    effectStarted = true;
      scrollAxis(args.x,'x'); scrollAxis(args.y,'y');
    }
  } else if (args.action === "scroll") {
    if (!Number.isSafeInteger(args.x) || !Number.isSafeInteger(args.y))
      throw new Error("scroll_coordinates_must_be_integers");
    effectStarted = true;
    window.scrollBy({left: args.x, top: args.y, behavior: "instant"});
  } else if (args.action === "click" || args.action === "fill" || args.action === "select_option") {
    let element;
    if (args.nodeId !== undefined || args.documentId !== undefined) {
      if (args.selector !== undefined || typeof args.nodeId !== "string" || typeof args.documentId !== "string")
        throw new Error("invalid_scene_reference");
      element = browserScene({...args,mode:'resolve'});
    } else {
      if (typeof args.selector !== "string" || !args.selector.trim()) throw new Error("selector_required");
      let elements;
      try { elements = document.querySelectorAll(args.selector); }
      catch { throw new Error("invalid_css_selector"); }
      if (elements.length !== 1)
        throw new Error(elements.length === 0 ? "element_not_found" : "selector_is_ambiguous");
      element = elements[0];
    }
    if (!observable(element)) throw new Error("element_not_visible");
    const activationTarget=(element.localName === 'label' && element.control) || element;
    if (activationTarget.matches(":disabled")) throw new Error("element_disabled");
    for (const start of new Set([element,activationTarget]))
      for (let parent=start; parent; parent=parent.parentElement)
      if (parent.getAttribute?.('aria-disabled') === 'true') throw new Error("element_disabled");
    if (args.action === "click") {
      if (typeof element.click !== "function") throw new Error("element_not_clickable");
    effectStarted = true;
      element.click();
    } else if (args.action === "select_option") {
      if (!(element instanceof HTMLSelectElement)) throw new Error("element_is_not_a_select");
      const multiple = args.values !== undefined;
      if (multiple && args.value !== undefined) throw new Error("option_selection_conflict");
      if (multiple && !element.multiple) throw new Error("element_is_not_a_multiple_select");
      if (!multiple && element.multiple) throw new Error("multiple_select_requires_values");
      const requested = multiple ? args.values : [args.value];
      if (!Array.isArray(requested) || requested.some(value => typeof value !== "string"))
        throw new Error("option_value_required");
      if (new Set(requested).size !== requested.length) throw new Error("option_values_are_not_distinct");
      const options = Array.from(element.options);
      const chosen = requested.map(value => {
        const matches = options.filter(option => option.value === value);
        if (matches.length !== 1) throw new Error(matches.length === 0 ? "option_not_found" : "option_is_ambiguous");
        if (matches[0].matches(":disabled")) throw new Error("option_disabled");
        return matches[0];
      });
      const desired = new Set(chosen), previous = options.map(option => option.selected);
      const expectedValues = new Map(chosen.map((option, index) => [option, requested[index]]));
      const selected = () => Array.from(element.options).filter(option => option.selected);
      const applied = () => {
        const observed = selected();
        return observed.length === desired.size
          && observed.every(option => desired.has(option) && option.value === expectedValues.get(option));
      };
    effectStarted = true;
      if (multiple) options.forEach(option => { option.selected = desired.has(option); });
      else element.selectedIndex = chosen[0].index;
      if (!applied()) {
        options.forEach((option, index) => { option.selected = previous[index]; });
        throw new Error("select_rejected_value");
      }
      element.dispatchEvent(new Event("input", {bubbles: true}));
      element.dispatchEvent(new Event("change", {bubbles: true}));
      if (!element.isConnected || !applied()) throw new Error("select_changed_during_events");
      selectedValues = selected().map(option => option.value);
    } else {
      if (typeof args.text !== "string") throw new Error("fill_text_required");
      const input = element instanceof HTMLInputElement;
      const textarea = element instanceof HTMLTextAreaElement;
      if (!input && !textarea && element.isContentEditable === true) {
        if (args.text === "" && element.textContent === "") return {action: args.action, urlBefore: before, url: location.href,
          title: document.title, scrollX: window.scrollX, scrollY: window.scrollY};
        element.focus();
        const selection = window.getSelection();
        const range = document.createRange();
        range.selectNodeContents(element);
        selection.removeAllRanges();
        selection.addRange(range);
    effectStarted = true;
        const applied = args.text === "" ? document.execCommand("delete") : document.execCommand("insertText", false, args.text);
        if (!applied) throw new Error("editable_rejected_text");
        if (!args.text.includes("\n") && element.textContent.replace(/\u00a0/g, " ") !== args.text.replace(/\u00a0/g, " ")) throw new Error("editable_changed_text");
      } else {
      if ((!input && !textarea) || (input && !["text", "search", "email", "url", "tel", "password", "number"].includes(element.type)))
        throw new Error("element_is_not_a_text_input");
      if (element.readOnly) throw new Error("element_read_only");
      const prototype = input ? HTMLInputElement.prototype : HTMLTextAreaElement.prototype;
      const setter = Object.getOwnPropertyDescriptor(prototype, "value").set;
      const previousValue = element.value;
    effectStarted = true;
      setter.call(element, args.text);
      if (element.value !== args.text) {
        setter.call(element, previousValue);
        throw new Error("input_rejected_value");
      }
      element.dispatchEvent(new Event("input", {bubbles: true}));
      element.dispatchEvent(new Event("change", {bubbles: true}));
      if (element.value !== args.text) throw new Error("input_changed_during_events");
      }
    }
  } else throw new Error("unknown_interaction_action");
  return {action: args.action, urlBefore: before, url: location.href,
    title: document.title, scrollX: window.scrollX, scrollY: window.scrollY,
    ...(selectedValues === undefined ? {} : {selectedValues})};
  } catch (error) {
    return {interactionFailure:{message:String(error?.message ?? error),effectStarted}};
  }
}

return interactInPage(arguments[0]);
|js}

let pointer_guard_script = {js|
const args = arguments[0];
if (args.expectedUrl !== location.href) throw new Error('page_url_changed');
const current = browserScene({mode:'viewport'}), expected = args.viewport;
if (!expected || Object.keys(current).some(key => current[key] !== expected[key]))
  throw new Error('observed_viewport_changed');
return {url:location.href,title:document.title,scrollX,scrollY};
|js}

let keyboard_guard_script = {js|
const args = arguments[0];
if (args.expectedUrl !== location.href) throw new Error('page_url_changed');
if (browserScene({mode:'viewport'}).documentId !== args.documentId)
  throw new Error('scene_document_changed');
let focused = document.activeElement;
while (focused?.shadowRoot?.activeElement) focused = focused.shadowRoot.activeElement;
if (!focused || !focused.isConnected) throw new Error('keyboard_focus_unavailable');
for (let node = focused; node; node = node.parentElement ?? node.getRootNode?.().host ?? null) {
  if (node.inert || node.getAttribute('aria-disabled') === 'true') throw new Error('keyboard_focus_disabled');
}
if (focused.disabled || focused.matches(':disabled')) throw new Error('keyboard_focus_disabled');
if (args.action === 'type_text') {
  const input = focused.localName === 'input' &&
    ['text','search','email','url','tel','password','number'].includes(focused.type);
  if ((!input && focused.localName !== 'textarea' && !focused.isContentEditable) || focused.readOnly ||
      focused.getAttribute('aria-readonly') === 'true') throw new Error('keyboard_focus_not_editable');
}
return {url:location.href,title:document.title,scrollX,scrollY};
|js}

(* The guard of an action that acts on the tab and no pointer or focus. *)
let url_guard_script = {js|
const args = arguments[0];
if (args.expectedUrl !== location.href) throw new Error('page_url_changed');
return {url:location.href,title:document.title,scrollX,scrollY};
|js}

(* What a viewport resize reports once the browser has taken it. *)
let viewport_receipt_script = "return {url:location.href,title:document.title,innerWidth,innerHeight,devicePixelRatio};"

(* What a pointer action reports once the browser has taken it. *)
let pointer_receipt_script = "return {url:location.href,title:document.title,scrollX,scrollY};"

let pointer_target_script = {js|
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
|js}

let needs_pointer_resolution = function
  | Browser_lane.Click _ | Click_node _ | Double_click _ | Hover _ -> true
  | Browser_lane.Activate_tab | Fill _ | Select_option _ | Set_viewport _ | Drag_to _
  | Double_click_at _ | Type_text _ | Press_key _ | Scroll _ | Hover_at _ | Tap_at _
  | Swipe _ | Click_at _ | Scroll_at _ | Follow_link _ | Fill_node _
  | Click_target _ | Fill_target _ | Hover_target _ | Double_click_target _ -> false

let resolve_pointer_input action = function
  | `Assoc fields ->
    let required key = match List.assoc_opt key fields with
      | Some value -> Ok value | None -> Error ("pointer resolution missing " ^ key) in
    let* () = match List.assoc_opt "interactionFailure" fields with
      | Some (`Assoc failure) -> (match List.assoc_opt "message" failure with
          | Some (`String message) -> Error message | _ -> Error "invalid pointer target refusal")
      | None -> Ok () | Some _ -> Error "invalid pointer target refusal" in
    let* raw_viewport = required "viewport" in
    let* viewport = Browser_lane.Pointer.viewport_of_json raw_viewport in
    let point key = let* raw = required key in Browser_lane.Pointer.point_of_json raw in
    let* native = match action with
     | Browser_lane.Double_click _ -> let* point = point "point" in Ok (Browser_lane.Double_click_at {point;viewport})
     | Browser_lane.Hover _ -> let* point = point "point" in Ok (Browser_lane.Hover_at {point;viewport})
     | Browser_lane.Click _ | Browser_lane.Click_node _ ->
       let* point = point "point" in
       Ok (Browser_lane.Click_at {point;viewport;button=Browser_lane.Pointer.Primary})
     | Browser_lane.Activate_tab | Browser_lane.Fill _ | Browser_lane.Select_option _ | Browser_lane.Drag_to _
     | Browser_lane.Set_viewport _ | Browser_lane.Double_click_at _ | Browser_lane.Type_text _ | Browser_lane.Press_key _
     | Browser_lane.Scroll _ | Browser_lane.Hover_at _ | Browser_lane.Click_at _
     | Browser_lane.Tap_at _ | Browser_lane.Swipe _
     | Browser_lane.Scroll_at _ | Browser_lane.Follow_link _
     | Browser_lane.Fill_node _ | Browser_lane.Click_target _ | Browser_lane.Fill_target _
     | Browser_lane.Hover_target _ | Browser_lane.Double_click_target _ ->
       Error "semantic pointer action required" in
    let* url = required "url" in
    (match url with
     | `String url -> Ok (Some url, native)
     | _ -> Error "pointer resolution missing url")
  | _ -> Error "invalid pointer target resolution"
