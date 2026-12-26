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

let script = Browser_script_source.interact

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

let pointer_target_script = Browser_script_source.pointer_target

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
