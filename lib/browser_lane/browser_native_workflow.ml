type element_state = Attached | Detached | Visible | Hidden
type load_state = Dom_content_loaded | Load | Network_idle
type option_match = { value : string option; label : string option; index : int option }
type option_choice = Text of string | Match of option_match
type selection = Clear | One of option_choice | Many of option_choice list
type clipboard_content = { text : string; html : string option }
type page_code = Expression of string | Call of { source : string; argument : Yojson.Safe.t }
type url_matcher = Glob of string | Regexp of { source : string; flags : string option }
type native_options = Yojson.Safe.t
type popup_wait_options = Yojson.Safe.t
type region = { x : float; y : float; width : float; height : float }
type action =
  | Click of string | Double_click of string | Hover of string
  | Click_and_wait_for_popup of { selector : string; popup_options : popup_wait_options option }
  | Drag_and_drop of { selector : string; destination : string }
  | Mouse_click of { x : float; y : float; viewport : Browser_pointer.viewport option }
  | Mouse_move of { x : float; y : float }
  | Mouse_wheel of { x : float; y : float }
  | Fill of { selector : string; text : string }
  | Press of { selector : string; key : string }
  | Focus of string | Reload
  | Keyboard_type of string | Keyboard_insert_text of string
  | Keyboard_paste of clipboard_content | Keyboard_press of string
  | Select_option of { selector : string; selection : selection }
  | Goto of string | Wait_for_url of url_matcher
  | Wait_for_selector of { selector : string; state : element_state }
  | Wait_for_load_state of load_state option
  | Evaluate of page_code
  | Wait_for_function of page_code
  | Fetch of string
  | Cancel_download of string
  | Url | Title | Info | Snapshot
  | Screenshot of { region : region option; zoom : float option }
  | Events
  | Wait_for_timeout of float
  | Wait_for_quiet of float
type step = { action : action; options : native_options option }
type snapshot_scope = Viewport | Full_page
type t = { tab_id : int; expected_url : string; steps : step list;
  snapshot_scope : snapshot_scope; max_chars : int }
open Result.Syntax
type validation_context = Workflow | Step of { index : int; method_ : string option }
type validation_error = { context : validation_context; message : string }
let quoted value = Yojson.Safe.to_string (`String value)
let at_context context = Result.map_error (fun message -> {context;message})
let validation_message {context;message} =
  let location = match context with
    | Workflow -> "native workflow"
    | Step {index;method_} -> Printf.sprintf "native workflow step[%d]%s" index
        (match method_ with None -> "" | Some name -> " (method " ^ quoted name ^ ")") in
  location ^ ": " ^ message
let step_context index value =
  let method_ = match value with
    | `Assoc fields ->
      (match List.filter (fun (name,_) -> name="method") fields with
       | [_,`String name] when String.trim name<>"" -> Some name
       | []|[_]|_::_::_ -> None)
    | `Null|`Bool _|`Int _|`Intlit _|`Float _|`String _|`List _ -> None in
  Step {index;method_}
let required name fields = Option.to_result ~none:("workflow requires " ^ name) (List.assoc_opt name fields)
let text name fields = let* value = required name fields in match value with
  | `String value when String.trim value <> "" -> Ok value
  | _ -> Error (name ^ " must be a nonempty string")
let string_field name fields = let* value = required name fields in match value with
  | `String value -> Ok value
  | _ -> Error (name ^ " must be a string")
let integer name fields = let* value = required name fields in match value with
  | `Int value when value >= 0 && Int64.of_int value <= 9007199254740991L -> Ok value
  | _ -> Error (name ^ " must be a nonnegative JavaScript-safe integer")
let finite_number = function
  | `Int value -> Some (float_of_int value)
  | `Float value when Float.is_finite value -> Some value
  | `Null|`Bool _|`Intlit _|`Float _|`String _|`List _|`Assoc _ -> None
let number name fields = let* value=required name fields in
  Option.to_result ~none:(name ^ " must be a finite number") (finite_number value)
let has_forbidden_url_chars text =
  not (String.equal text (String.trim text))
  || String.exists (fun ch -> let code = Char.code ch in code < 0x20 || code = 0x7f) text
let url text =
  if has_forbidden_url_chars text then
    Error "workflow navigation requires an absolute HTTP(S) URL"
  else
    match Option.map (fun uri -> Uri.scheme uri, Uri.host uri) (Url_text.read text) with
    | Some (Some ("http" | "https"), Some host) when host <> "" -> Ok text
    | None | Some ((None | Some _), (None | Some _)) ->
      Error "workflow navigation requires an absolute HTTP(S) URL"
let element_state = function
  | "attached" -> Ok Attached | "detached" -> Ok Detached | "visible" -> Ok Visible | "hidden" -> Ok Hidden
  | _ -> Error "unknown native element state"
let element_state_name = function Attached -> "attached" | Detached -> "detached" | Visible -> "visible" | Hidden -> "hidden"
let load_state = function
  | "domcontentloaded" -> Ok Dom_content_loaded | "load" -> Ok Load | "networkidle" -> Ok Network_idle
  | _ -> Error "unknown native load state"
let load_state_name = function Dom_content_loaded -> "domcontentloaded" | Load -> "load" | Network_idle -> "networkidle"
let rec json_argument = function
  | `Null|`Bool _|`Int _|`Intlit _|`String _ -> true
  | `Float value -> Float.is_finite value
  | `List values -> List.for_all json_argument values
  | `Assoc fields -> List.length fields=List.length (List.sort_uniq String.compare (List.map fst fields))
      && List.for_all (fun (_,value) -> json_argument value) fields
let json_field name fields =
  let* source=string_field name fields in
  match Yojson.Safe.from_string source with
  | value when json_argument value -> Ok value
  | _ -> Error (name ^ " must contain finite JSON without duplicate fields")
  | exception Yojson.Json_error _ -> Error (name ^ " must encode one JSON value")
let page_code fields =
  let* source=text "source" fields in
  match List.assoc_opt "argumentJson" fields with
  | None -> Ok (Expression source)
  | Some _ -> let* argument=json_field "argumentJson" fields in Ok (Call {source;argument})
let url_matcher fields =
  match List.assoc_opt "url" fields, List.assoc_opt "urlRegex" fields with
  | Some _, None -> let* value=text "url" fields in Ok (Glob value)
  | None, Some raw ->
    let* fields=Json_decode_fields.object_fields ~context:"urlRegex"
      ~required:["source"] ~optional:["flags"] raw in
    let* source=string_field "source" fields in
    let* flags=match List.assoc_opt "flags" fields with
      | None -> Ok None
      | Some (`String flags) -> Ok (Some flags)
      | Some _ -> Error "URL regex flags must be a string" in
    Ok (Regexp {source;flags})
  | Some _, Some _ | None, None -> Error "waitForURL requires exactly one of url or urlRegex"
let option_choice = function
  | `String value -> Ok (Text value)
  | (`Assoc _ as raw) ->
    let* fields=Json_decode_fields.object_fields ~context:"selection"
      ~required:[] ~optional:["value";"label";"index"] raw in
    let optional_string key=match List.assoc_opt key fields with
      | None -> Ok None | Some (`String value) -> Ok (Some value)
      | Some _ -> Error ("selection " ^ key ^ " must be a string") in
    let* value=optional_string "value" in let* label=optional_string "label" in
    let* index=match List.assoc_opt "index" fields with None -> Ok None
      | Some _ -> Result.map Option.some (integer "index" fields) in
    if value=None && label=None && index=None then Error "selection object needs value, label or index"
    else Ok (Match {value;label;index})
  | `Null|`Bool _|`Int _|`Intlit _|`Float _|`List _ -> Error "selection item must be a string or option object"
let selection_of_json = function
  | `Null -> Ok Clear
  | `List values ->
    let rec decode acc = function [] -> Ok (Many (List.rev acc))
      | value::rest -> let* choice=option_choice value in decode (choice::acc) rest in
    decode [] values
  | (`String _|`Assoc _ as value) -> Result.map (fun value -> One value) (option_choice value)
  | `Bool _|`Int _|`Intlit _|`Float _ -> Error "invalid native selectOption selection"
let region_of_json value =
  let* fields=Json_decode_fields.object_fields ~context:"region" ~required:["x";"y";"width";"height"] value in
  let* x=number "x" fields in let* y=number "y" fields in
  let* width=number "width" fields in let* height=number "height" fields in
  if x>=0. && y>=0. && width>0. && height>0. then Ok {x;y;width;height}
  else Error "region starts inside the viewport and has a positive width and height"
let region_to_json {x;y;width;height} =
  `Assoc ["x",`Float x;"y",`Float y;"width",`Float width;"height",`Float height]
(* ego waits this long without a change before it gives up on a missing target,
   and its "networkidle" is this long too. *)
let still_ms = 500
(* Long enough for most pages to load. One that never rests costs this much
   each time, unless the step names a shorter wait. *)
let longest_quiet_wait_ms = 5_000.
let options_of_json action raw =
  let allowed=match action with
    | Click _|Click_and_wait_for_popup _ -> Some ["button";"clickCount";"delay";"position";"force";"timeout";"label"]
    | Double_click _ -> Some ["button";"delay";"position";"force";"timeout";"label"]
    | Hover _ -> Some ["position";"force";"timeout";"label"]
    | Drag_and_drop _ -> Some ["button";"sourcePosition";"targetPosition";"force";"timeout";"label"]
    | Mouse_click _ -> Some ["button";"clickCount";"delay";"label"]
    | Mouse_move _ -> Some ["steps";"label"] | Mouse_wheel _ -> Some ["label"]
    | Fill _ -> Some ["clearFirst";"timeout"]
    | Press _ -> Some ["delay";"timeout"]
    | Focus _|Select_option _|Wait_for_url _|Wait_for_selector _ -> Some ["timeout"]
    | Reload -> Some ["timeout";"waitUntil"] | Goto _ -> Some ["referer";"timeout";"waitUntil"]
    | Keyboard_type _|Keyboard_press _ -> Some ["delay"]
    | Wait_for_load_state _ -> Some ["timeout";"idleMs"]
    | Wait_for_function _ -> Some ["timeout";"polling"]
    | Fetch _ -> Some ["timeout";"saveAs";"method";"headers";"body";"cache";"credentials";"integrity";
        "keepalive";"mode";"redirect";"referrer";"referrerPolicy"]
    | Snapshot -> Some ["scope";"root";"includeActionMarks";"includeStableLocator"]
    | Keyboard_insert_text _|Keyboard_paste _|Evaluate _|Cancel_download _|Url|Title|Info|Screenshot _|Events|Wait_for_timeout _|Wait_for_quiet _ -> None in
  let* allowed=Option.to_result ~none:"this SDK method accepts no options" allowed in
  let* fields=Json_decode_fields.object_fields ~context:"options" ~required:[] ~optional:allowed raw in
  let strings values=List.for_all (function _,`String _ -> true | _,_ -> false) values in
  let position value=match Json_decode_fields.object_fields ~context:"position" ~required:["x";"y"] value with
    | Error _ -> false
    | Ok fields -> Result.is_ok (number "x" fields) && Result.is_ok (number "y" fields) in
  let valid name value=match name,value with
    | "saveAs",`String value -> String.trim value<>"" && value<>"." && value<>".."
        && not (String.exists (fun c -> c='/' || c='\\' || Char.code c<32 || Char.code c=127) value)
    | ("label"|"referer"|"method"|"body"|"integrity"|"referrer"),`String _ -> true
    | ("force"|"clearFirst"|"keepalive"|"includeActionMarks"|"includeStableLocator"),`Bool _ -> true
    | "scope",`String ("full_page"|"only_within_viewport"|"subtree") -> true
    | "root",`String value -> String.trim value<>""
    | "button",`String ("left"|"middle"|"right")
    | "waitUntil",`String ("commit"|"domcontentloaded"|"load"|"networkidle")
    | "cache",`String ("default"|"no-store"|"reload"|"no-cache"|"force-cache"|"only-if-cached")
    | "credentials",`String ("omit"|"same-origin"|"include")
    | "mode",`String ("cors"|"no-cors"|"same-origin")
    | "redirect",`String ("follow"|"error"|"manual")
    | "referrerPolicy",`String (""|"no-referrer"|"no-referrer-when-downgrade"|"origin"|
        "origin-when-cross-origin"|"same-origin"|"strict-origin"|"strict-origin-when-cross-origin"|"unsafe-url") -> true
    | ("timeout"|"delay"|"idleMs"|"polling"),value ->
      (match finite_number value with Some value -> value>=0. | None -> false)
    | ("clickCount"|"steps"),value ->
      (match finite_number value with Some value -> value>=0. && Float.floor value=value && value<=9007199254740991.
       | None -> false)
    | ("position"|"sourcePosition"|"targetPosition"),value -> position value
    | "headers",`Assoc values -> strings values
        && List.length values=List.length (List.sort_uniq String.compare (List.map fst values))
    | _,_ -> false in
  let* ()=if List.for_all (fun (name,value) -> valid name value) fields then Ok ()
    else Error "invalid native SDK option value" in
  match action,List.assoc_opt "scope" fields,List.assoc_opt "root" fields with
  | Snapshot,Some (`String "subtree"),Some (`String _) -> Ok raw
  | Snapshot,Some (`String "subtree"),None -> Error "subtree snapshot requires root from the same Page"
  | Snapshot,(None|Some _),Some _ -> Error "snapshot root requires subtree scope"
  | Snapshot,(None|Some _),None -> Ok raw
  | (Click _|Click_and_wait_for_popup _|Double_click _|Hover _|Drag_and_drop _|Mouse_click _|Mouse_move _|Mouse_wheel _
    |Fill _|Press _|Focus _|Reload|Keyboard_type _|Keyboard_insert_text _|Keyboard_paste _|Keyboard_press _
    |Select_option _|Goto _|Wait_for_url _|Wait_for_selector _|Wait_for_load_state _
    |Evaluate _|Wait_for_function _|Fetch _|Cancel_download _|Url|Title|Info|Screenshot _|Events|Wait_for_timeout _
    |Wait_for_quiet _),_,_ -> Ok raw
let fetch_save_name step = match step.action,step.options with
  | Fetch _,Some (`Assoc fields) ->
      (match List.assoc_opt "saveAs" fields with Some (`String value) -> Some value | None|Some _ -> None)
  | (Click _|Click_and_wait_for_popup _|Double_click _|Hover _|Drag_and_drop _|Mouse_click _|Mouse_move _|Mouse_wheel _
    |Fill _|Press _|Focus _|Reload|Keyboard_type _|Keyboard_insert_text _|Keyboard_paste _|Keyboard_press _
    |Select_option _|Goto _|Wait_for_url _|Wait_for_selector _|Wait_for_load_state _
    |Evaluate _|Wait_for_function _|Cancel_download _|Url|Title|Info|Snapshot|Screenshot _|Events|Wait_for_timeout _
    |Wait_for_quiet _),_
  | Fetch _,(None|Some (`Null|`Bool _|`Int _|`Intlit _|`Float _|`String _|`List _)) -> None
let step_of_json value =
  let* fields = Json_decode_fields.object_fields ~context:"step" ~required:["method"]
    ~optional:["selector";"destination";"x";"y";"text";"html";"key";"url";"selectionJson";"state";"source";
      "argumentJson";"milliseconds";"options";"urlRegex";"downloadId";"popupOptions";"region";"zoom";"viewport"] value in
  let* method_ = text "method" fields in
  let arguments ?(optional=[]) required =
    Json_decode_fields.object_members ~context:"step" ~required:("method" :: required)
      ~optional:("options" :: optional) fields in
  let selector () = text "selector" fields in
  let* action = match method_ with
    | "clickAndWaitForPopup" ->
      let* ()=arguments ~optional:["popupOptions"] ["selector"] in
      let* selector=selector () in
      let* popup_options=match List.assoc_opt "popupOptions" fields with
        | None -> Ok None
        | Some value ->
          let* options=Json_decode_fields.object_fields ~context:"popupOptions"
            ~required:[] ~optional:["timeout"] value in
          let* ()=match List.assoc_opt "timeout" options with
            | None -> Ok ()
            | Some value -> (match finite_number value with
              | Some value when value>=0. -> Ok ()
              | None|Some _ -> Error "popup timeout must be finite nonnegative milliseconds") in
          Ok (Some value) in
      Ok (Click_and_wait_for_popup {selector;popup_options})
    | "click" | "dblclick" | "hover" ->
      let* () = arguments ["selector"] in let* selector = selector () in
      (match method_ with "click" -> Ok (Click selector) | "dblclick" -> Ok (Double_click selector)
       | "hover" -> Ok (Hover selector) | _ -> Error "unknown native pointer method")
    | "dragAndDrop" ->
      let* ()=arguments ["selector";"destination"] in
      let* selector=selector () in let* destination=text "destination" fields in
      Ok (Drag_and_drop {selector;destination})
    | "mouse.click" ->
      let* ()=arguments ~optional:["viewport"] ["x";"y"] in
      let* x=number "x" fields in let* y=number "y" fields in
      let* viewport=match List.assoc_opt "viewport" fields with None -> Ok None
        | Some value -> Result.map Option.some (Browser_pointer.viewport_of_json value) in
      Ok (Mouse_click {x;y;viewport})
    | "mouse.move"|"mouse.wheel" ->
      let* ()=arguments ["x";"y"] in let* x=number "x" fields in let* y=number "y" fields in
      (match method_ with
       | "mouse.move" -> Ok (Mouse_move {x;y})
       | "mouse.wheel" -> Ok (Mouse_wheel {x;y}) | _ -> Error "unknown native mouse method")
    | "fill" ->
      let* () = arguments ["selector";"text"] in let* selector = selector () in
      let* raw = required "text" fields in
      (match raw with `String text -> Ok (Fill {selector;text}) | _ -> Error "fill requires string text")
    | "press" -> let* () = arguments ["selector";"key"] in
      let* selector = selector () in let* key = text "key" fields in Ok (Press {selector;key})
    | "focus" -> let* () = arguments ["selector"] in
      let* selector = selector () in Ok (Focus selector)
    | "reload" -> let* () = arguments [] in Ok Reload
    | "keyboard.type" | "keyboard.insertText" ->
      let* () = arguments ["text"] in
      let* text = string_field "text" fields in
      (match method_ with
       | "keyboard.type" -> Ok (Keyboard_type text)
       | "keyboard.insertText" -> Ok (Keyboard_insert_text text)
       | _ -> Error "unknown native keyboard text method")
    | "keyboard.paste" ->
      let* () = arguments ~optional:["html"] ["text"] in
      let* text = string_field "text" fields in
      let* html = match List.assoc_opt "html" fields with
        | None -> Ok None
        | Some (`String html) -> Ok (Some html)
        | Some _ -> Error "html must be a string" in
      Ok (Keyboard_paste {text;html})
    | "keyboard.press" ->
      let* () = arguments ["key"] in
      let* key = text "key" fields in Ok (Keyboard_press key)
    | "selectOption" ->
      let* () = arguments ["selector";"selectionJson"] in let* selector = selector () in
      let* raw=json_field "selectionJson" fields in let* selection=selection_of_json raw in
      Ok (Select_option {selector;selection})
    | "goto" -> let* () = arguments ["url"] in let* raw = text "url" fields in
      let* url = url raw in Ok (Goto url)
    | "waitForURL" -> let* () = arguments ~optional:["url";"urlRegex"] [] in
      let* matcher = url_matcher fields in Ok (Wait_for_url matcher)
    | "waitForSelector" -> let* () = arguments ["selector";"state"] in
      let* selector = selector () in let* raw = text "state" fields in let* state = element_state raw in
      Ok (Wait_for_selector {selector;state})
    | "waitForLoadState" -> let* () = arguments ~optional:["state"] [] in
      let* state=match List.assoc_opt "state" fields with None -> Ok None
        | Some _ -> let* raw=text "state" fields in Result.map Option.some (load_state raw) in
      Ok (Wait_for_load_state state)
    | "evaluate" ->
      let* ()=arguments ~optional:["argumentJson"] ["source"] in
      let* code=page_code fields in Ok (Evaluate code)
    | "waitForFunction" ->
      let* ()=arguments ~optional:["argumentJson"] ["source"] in
      let* code=page_code fields in
      Ok (Wait_for_function code)
    | "fetch" ->
      let* ()=arguments ["url"] in
      let* raw=string_field "url" fields in
      let* url =
        match Option.map Uri.scheme (Url_text.read raw) with
        | Some None ->
          if has_forbidden_url_chars raw then
            Error "workflow fetch URL must not contain control characters or surrounding whitespace"
          else Ok raw
        | None | Some (Some _) -> url raw
      in
      Ok (Fetch url)
    | "download.cancel" ->
      let* ()=arguments ["downloadId"] in let* id=text "downloadId" fields in
      let* ()=match Uuidm.of_string id with
        | Some uuid when Uuidm.to_string uuid=id -> Ok ()
        | None|Some _ -> Error "downloadId must be a canonical UUID" in
      Ok (Cancel_download id)
    | "url"|"title"|"info"|"snapshot"|"events" ->
      let* ()=arguments [] in
      (match method_ with
       | "url" -> Ok Url | "title" -> Ok Title | "info" -> Ok Info
       | "snapshot" -> Ok Snapshot | "events" -> Ok Events
       | _ -> Error "unknown native Page observation method")
    | "screenshot" ->
      let* ()=arguments ~optional:["region";"zoom"] [] in
      let* region=match List.assoc_opt "region" fields with None -> Ok None
        | Some value -> Result.map Option.some (region_of_json value) in
      let* zoom=match List.assoc_opt "zoom" fields with None -> Ok None
        | Some _ -> let* zoom=number "zoom" fields in
          if zoom>0. then Ok (Some zoom) else Error "zoom must be above 0" in
      Ok (Screenshot {region;zoom})
    | "waitForTimeout" ->
      let* ()=arguments ["milliseconds"] in let* milliseconds=number "milliseconds" fields in
      if milliseconds>=0. then Ok (Wait_for_timeout milliseconds)
      else Error "waitForTimeout milliseconds must be nonnegative"
    | "waitForQuiet" ->
      let* ()=arguments ~optional:["milliseconds"] [] in
      let* milliseconds=match List.assoc_opt "milliseconds" fields with
        | None -> Ok longest_quiet_wait_ms
        | Some _ -> number "milliseconds" fields in
      if milliseconds>=0. then Ok (Wait_for_quiet milliseconds)
      else Error "waitForQuiet milliseconds must be nonnegative"
    | _ -> Error "unsupported native Page method" in
  let* options=match List.assoc_opt "options" fields with None -> Ok None
    | Some value -> Result.map Option.some (options_of_json action value) in
  Ok {action;options}
let of_json value =
  let decoded =
    let* fields = at_context Workflow (Json_decode_fields.object_fields ~context:"request"
      ~required:["tabId";"expectedUrl";"steps";"maxChars"] ~optional:["snapshotScope"] value) in
    let* tab_id = at_context Workflow (integer "tabId" fields) in
    let* expected_url = at_context Workflow (text "expectedUrl" fields) in
    let* max_chars = at_context Workflow (integer "maxChars" fields) in
    let* () = at_context Workflow (if max_chars > 0 then Ok () else Error "maxChars must be positive") in
    let* snapshot_scope = at_context Workflow (match List.assoc_opt "snapshotScope" fields with
      | None | Some (`String "viewport") -> Ok Viewport
      | Some (`String "full_page") -> Ok Full_page
      | Some _ -> Error "workflow snapshotScope must be viewport or full_page") in
    let* raw = at_context Workflow (required "steps" fields) in
    let* steps = match raw with
      | `List values ->
        let rec decode index acc = function
          | [] -> Ok (List.rev acc)
          | value :: rest ->
            let* step = at_context (step_context index value) (step_of_json value) in
            decode (index+1) (step :: acc) rest in
        decode 0 [] values
      | _ -> at_context Workflow (Error "steps must be a native Page call array") in
    Ok {tab_id;expected_url;steps;snapshot_scope;max_chars} in
  Result.map_error validation_message decoded
(* "//host/path" names another site and leaves only the scheme to the page. A
   browser reads a backslash in it as a slash, and skips slashes past the
   second. The scheme is https whatever the page is: a workflow that starts on
   about:blank has none to lend. *)
let with_scheme url =
  let slashed = String.map (function '\\' -> '/' | c -> c) url in
  if not (String.starts_with ~prefix:"//" slashed) then url
  else
    let rec host_at i =
      if i < String.length slashed && slashed.[i] = '/' then host_at (i + 1) else i in
    let start = host_at 0 in
    "https://" ^ String.sub slashed start (String.length slashed - start)
let step_address = function
  | Goto url -> Some url
  | Fetch url -> Some (with_scheme url)
  | Click _ | Click_and_wait_for_popup _ | Double_click _ | Hover _ | Drag_and_drop _ | Mouse_click _ | Mouse_move _ | Mouse_wheel _
  | Fill _ | Press _ | Focus _ | Reload
  | Keyboard_type _ | Keyboard_insert_text _ | Keyboard_paste _ | Keyboard_press _
  | Select_option _ | Wait_for_url _ | Wait_for_selector _ | Wait_for_load_state _
  | Evaluate _ | Wait_for_function _ | Cancel_download _
  | Url | Title | Info | Snapshot | Screenshot _ | Events | Wait_for_timeout _ | Wait_for_quiet _ -> None
let addresses workflow =
  workflow.expected_url :: List.filter_map (fun step -> step_address step.action) workflow.steps
let is_effect = function
  | Click _ | Click_and_wait_for_popup _ | Double_click _ | Hover _ | Drag_and_drop _ | Mouse_click _ | Mouse_move _ | Mouse_wheel _
  | Fill _ | Press _ | Focus _ | Reload
  | Keyboard_type _ | Keyboard_insert_text _ | Keyboard_paste _ | Keyboard_press _
  | Select_option _ | Goto _ | Evaluate _ | Wait_for_function _ | Fetch _ | Cancel_download _ | Events -> true
  | Wait_for_url _ | Wait_for_selector _ | Wait_for_load_state _|Url|Title|Info|Snapshot|Screenshot _|Wait_for_timeout _
  | Wait_for_quiet _ -> false
let takes_picture = function
  | Screenshot _ -> true
  | Click _ | Click_and_wait_for_popup _ | Double_click _ | Hover _ | Drag_and_drop _ | Mouse_click _ | Mouse_move _ | Mouse_wheel _
  | Fill _ | Press _ | Focus _ | Reload
  | Keyboard_type _ | Keyboard_insert_text _ | Keyboard_paste _ | Keyboard_press _
  | Select_option _ | Goto _ | Wait_for_url _ | Wait_for_selector _ | Wait_for_load_state _
  | Evaluate _ | Wait_for_function _ | Fetch _ | Cancel_download _
  | Url | Title | Info | Snapshot | Events | Wait_for_timeout _ | Wait_for_quiet _ -> false
let watches_page = function
  | Click _ | Double_click _ | Mouse_click _ | Wait_for_quiet _ -> true
  | Click_and_wait_for_popup _ | Hover _ | Drag_and_drop _ | Mouse_move _ | Mouse_wheel _
  | Fill _ | Press _ | Focus _ | Reload
  | Keyboard_type _ | Keyboard_insert_text _ | Keyboard_paste _ | Keyboard_press _
  | Select_option _ | Goto _ | Wait_for_url _ | Wait_for_selector _ | Wait_for_load_state _
  | Evaluate _ | Wait_for_function _ | Fetch _ | Cancel_download _
  | Url | Title | Info | Snapshot | Screenshot _ | Events | Wait_for_timeout _ -> false
module Input_contract = Browser_native_input_contract
let input_contract = function
  | Click _ | Click_and_wait_for_popup _ -> Input_contract.contract Input_contract.Click
  | Double_click _ -> Input_contract.contract Input_contract.Double_click
  | Mouse_click _ -> Input_contract.contract Input_contract.Mouse_click
  | Drag_and_drop _ -> Input_contract.contract Input_contract.Drag_and_drop
  | Press _ -> Input_contract.contract Input_contract.Press
  | Keyboard_press _ -> Input_contract.contract Input_contract.Keyboard_press
  | Keyboard_type _ -> Input_contract.contract Input_contract.Keyboard_type
  | Keyboard_paste _ -> Input_contract.contract Input_contract.Keyboard_paste
  | Keyboard_insert_text _ -> Input_contract.contract Input_contract.Keyboard_insert_text
  | Hover _|Mouse_move _|Mouse_wheel _|Fill _|Focus _|Reload
  | Select_option _|Goto _
  | Wait_for_url _|Wait_for_selector _|Wait_for_load_state _|Evaluate _|Wait_for_function _|Fetch _|Cancel_download _
  | Url|Title|Info|Snapshot|Screenshot _|Events|Wait_for_timeout _|Wait_for_quiet _ -> Input_contract.No_hold
let holds_input action = Input_contract.holds (input_contract action)
let method_name = function
  | Click_and_wait_for_popup _ -> "clickAndWaitForPopup"
  | Click _ -> "click" | Double_click _ -> "dblclick" | Hover _ -> "hover" | Fill _ -> "fill"
  | Press _ -> "press" | Select_option _ -> "selectOption" | Goto _ -> "goto" | Wait_for_url _ -> "waitForURL"
  | Focus _ -> "focus" | Reload -> "reload"
  | Keyboard_type _ -> "keyboard.type" | Keyboard_insert_text _ -> "keyboard.insertText"
  | Keyboard_paste _ -> "keyboard.paste" | Keyboard_press _ -> "keyboard.press"
  | Wait_for_selector _ -> "waitForSelector" | Wait_for_load_state _ -> "waitForLoadState"
  | Evaluate _ -> "evaluate" | Wait_for_function _ -> "waitForFunction" | Fetch _ -> "fetch"
  | Drag_and_drop _ -> "dragAndDrop"
  | Mouse_click _ -> "mouse.click" | Mouse_move _ -> "mouse.move" | Mouse_wheel _ -> "mouse.wheel"
  | Url -> "url" | Title -> "title" | Info -> "info" | Snapshot -> "snapshot" | Events -> "events"
  | Screenshot _ -> "screenshot"
  | Wait_for_timeout _ -> "waitForTimeout"
  | Wait_for_quiet _ -> "waitForQuiet"
  | Cancel_download _ -> "download.cancel"
let string value = `String value
let code_fields = function
  | Expression source -> ["source",string source]
  | Call {source;argument} -> ["source",string source;"argumentJson",string (Yojson.Safe.to_string argument)]
let choice_to_json = function
  | Text value -> string value
  | Match {value;label;index} -> `Assoc (
      Option.to_list (Option.map (fun value -> "value",string value) value)
      @ Option.to_list (Option.map (fun value -> "label",string value) label)
      @ Option.to_list (Option.map (fun value -> "index",`Int value) index))
let selection_to_json = function
  | Clear -> `Null | One value -> choice_to_json value | Many values -> `List (List.map choice_to_json values)
let step_to_json {action;options} =
  let selector value = ["selector",string value] in
  let fields = match action with
    | Click s | Double_click s | Hover s | Focus s -> selector s
    | Click_and_wait_for_popup {selector=s;popup_options} -> selector s
      @ Option.to_list (Option.map (fun options -> "popupOptions",options) popup_options)
    | Drag_and_drop {selector=s;destination} -> selector s @ ["destination",string destination]
    | Mouse_click {x;y;viewport} -> ["x",`Float x;"y",`Float y]
      @ Option.to_list (Option.map (fun viewport -> "viewport",Browser_pointer.viewport_to_json viewport) viewport)
    | Mouse_move {x;y}|Mouse_wheel {x;y} -> ["x",`Float x;"y",`Float y]
    | Fill {selector=s;text} -> selector s @ ["text",string text]
    | Press {selector=s;key} -> selector s @ ["key",string key]
    | Cancel_download id -> ["downloadId",string id]
    | Reload|Url|Title|Info|Snapshot|Events -> []
    | Screenshot {region;zoom} ->
      Option.to_list (Option.map (fun region -> "region",region_to_json region) region)
      @ Option.to_list (Option.map (fun zoom -> "zoom",`Float zoom) zoom)
    | Wait_for_timeout milliseconds|Wait_for_quiet milliseconds -> ["milliseconds",`Float milliseconds]
    | Keyboard_type text | Keyboard_insert_text text -> ["text",string text]
    | Keyboard_paste {text;html} -> ["text",string text]
        @ Option.to_list (Option.map (fun html -> "html",string html) html)
    | Keyboard_press key -> ["key",string key]
    | Select_option {selector=s;selection} -> selector s @ ["selectionJson",string (Yojson.Safe.to_string (selection_to_json selection))]
    | Goto url | Wait_for_url (Glob url) -> ["url",string url]
    | Wait_for_url (Regexp {source;flags}) -> ["urlRegex",`Assoc (["source",string source]
        @ Option.to_list (Option.map (fun flags -> "flags",string flags) flags))]
    | Wait_for_selector {selector=s;state} -> selector s @ ["state",string (element_state_name state)]
    | Wait_for_load_state state -> Option.to_list (Option.map (fun state -> "state",string (load_state_name state)) state)
    | Evaluate code -> code_fields code
    | Wait_for_function code -> code_fields code
    | Fetch url -> ["url",string url] in
  `Assoc (["method",string (method_name action)] @ fields @ Option.to_list (Option.map (fun value -> "options",value) options))

let to_json {tab_id;expected_url;steps;snapshot_scope;max_chars} = `Assoc [
  "tabId",`Int tab_id;"expectedUrl",string expected_url;"steps",`List (List.map step_to_json steps);
  "snapshotScope",string (match snapshot_scope with Viewport -> "viewport" | Full_page -> "full_page");"maxChars",`Int max_chars]
