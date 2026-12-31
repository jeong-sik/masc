let native_error_script = Browser_script_source.ego_native_error

let script =
  String.concat "\n"
    [ Browser_script_source.ego_page_watch
    ; Browser_script_source.ego_snapshot
    ; Browser_script_source.ego_workflow
    ]
let page_watch_script = Browser_script_source.page_watch
let look_ms = 100

type evaluation_timeout = {
  timeout_ms : float;
  execution_stopped : bool;
  may_have_late_effects : bool;
  page_responsive : bool;
}
type navigation_wait = Commit | Dom_content_loaded | Load | Network_idle
type navigation_timeout = {
  timeout_ms : float;
  committed : bool;
  url : string option;
  ready_state : string option;
  wait_until : navigation_wait;
}
type popup_event_error = { name : string option; code : string option; timeout_ms : float option }
type native_dialog = {
  kind : Browser_surface.dialog_kind;
  message : string;
  default_prompt : string option;
  url : string option;
  frame_id : string option;
  has_browser_handler : bool option;
}
type dialog_error = { method_ : string; session_id : string; dialog : native_dialog }
type native_error = Evaluation_timed_out of evaluation_timeout
  | Navigation_timed_out of navigation_timeout | Popup_event_failed of popup_event_error
  | Page_dialog_opened of dialog_error
module Release = Browser_ego_release
module Raw = Browser_ego_raw_type
module Window = Browser_ego_native_window
module W = Browser_lane.Native_workflow
type page_identity = { space_id : int; label : string; target_id : string;
  opened_by : Browser_surface.ego_page_origin }
type click = { index : int; x : float; y : float; viewport : Browser_lane.Pointer.viewport }
type shot = { index : int; path : string; before : Yojson.Safe.t; after : Yojson.Safe.t;
  region : W.region option }
type transition = { index : int; source : page_identity; popup : page_identity; selected : bool }
type pages = { source : page_identity; current : page_identity; transitions : transition list }
type outcome =
  | Completed of { reply : Yojson.Safe.t; input : Release.settled; pages : pages option;
      shots : shot list; clicks : click list }
  | Stopped of { receipt : Yojson.Safe.t; message : string; completed : int;
      effect_started : bool; completed_effect : bool; input : Release.t;
      native_error : native_error option; pages : pages option;
      shots : shot list; clicks : click list;
      refused_before_press : Release.resolution option }
open Result.Syntax
let require holds refusal = if holds then Ok () else Error refusal
let get key fields = Option.to_result ~none:("workflow receipt lacks " ^ key) (List.assoc_opt key fields)
let text key fields = let* value=get key fields in match value with `String text -> Ok text
  | _ -> Error ("workflow receipt has invalid " ^ key)
let bool key fields = let* value=get key fields in match value with `Bool value -> Ok value
  | _ -> Error ("workflow receipt has invalid " ^ key)
let integer key fields = let* value=get key fields in match value with `Int value when value>=0 -> Ok value
  | _ -> Error ("workflow receipt has invalid " ^ key)
let timeout_ms fields =
  let* timeout=get "timeoutMs" fields in
  match timeout with
  | `Int value when value>=0 -> Ok (float_of_int value)
  | `Float value when Float.is_finite value && value>=0. -> Ok value
  | _ -> Error "invalid native timeout"
let optional_text key fields = match List.assoc_opt key fields with
  | None -> Ok None
  | Some (`String value) -> Ok (Some value)
  | Some _ -> Error ("invalid native " ^ key ^ " observation")
let optional_bool key fields = match List.assoc_opt key fields with
  | None -> Ok None
  | Some (`Bool value) -> Ok (Some value)
  | Some _ -> Error ("invalid native " ^ key ^ " observation")
let native_dialog value =
  let* fields=Json_decode_fields.object_fields ~context:"native dialog" ~required:["type";"message"]
    ~optional:["defaultPrompt";"url";"frameId";"hasBrowserHandler"] value in
  let* kind=text "type" fields in
  let* kind=Option.to_result ~none:"invalid native dialog type" (Browser_surface.dialog_kind_of_wire kind) in
  let* message=text "message" fields in
  let* default_prompt=optional_text "defaultPrompt" fields in
  let* url=optional_text "url" fields in let* frame_id=optional_text "frameId" fields in
  let* has_browser_handler=optional_bool "hasBrowserHandler" fields in
  Ok {kind;message;default_prompt;url;frame_id;has_browser_handler}
let native_error fields = match List.assoc_opt "eventError" fields,List.assoc_opt "nativeError" fields with
  | Some value,None ->
    let* fields=Json_decode_fields.object_fields ~context:"popup event error" ~required:[] ~optional:["name";"code";"timeoutMs"] value in
    let* name=optional_text "name" fields in let* code=optional_text "code" fields in
    let* timeout_ms=match List.assoc_opt "timeoutMs" fields with
      | None -> Ok None | Some _ -> timeout_ms fields |> Result.map Option.some in
    Ok (Some (Popup_event_failed {name;code;timeout_ms}))
  | Some _,Some _ -> Error "popup event failure cannot claim another native error"
  | None,value -> match value with
  | None -> Ok None
  | Some value ->
    let* code=match value with `Assoc fields -> text "code" fields
      | _ -> Error "native error is not an object" in
    match code with
    | "EGO_PAGE_DIALOG_OPENED" ->
    let* fields=Json_decode_fields.object_fields ~context:"native error" ~required:["code";"method";"sessionId";"dialog"] value in
    let* method_=text "method" fields in let* session_id=text "sessionId" fields in
    let* value=get "dialog" fields in let* dialog=native_dialog value in
    Ok (Some (Page_dialog_opened {method_;session_id;dialog}))
    | "EGO_PAGE_EVALUATION_TIMED_OUT" ->
    let* fields=Json_decode_fields.object_fields ~context:"native error"
      ~required:["code";"timeoutMs";"executionStopped";"mayHaveLateEffects";"pageResponsive"] value in
    let* timeout_ms=timeout_ms fields in
    let* execution_stopped=bool "executionStopped" fields in
    let* may_have_late_effects=bool "mayHaveLateEffects" fields in
    let* page_responsive=bool "pageResponsive" fields in
    Ok (Some (Evaluation_timed_out {timeout_ms;execution_stopped;may_have_late_effects;page_responsive}))
    | "EGO_NAVIGATION_TIMEOUT" ->
    let* fields=Json_decode_fields.object_fields ~context:"native error" ~required:["code";"timeoutMs";"committed";"waitUntil"]
      ~optional:["url";"readyState"] value in
    let* timeout_ms=timeout_ms fields in let* committed=bool "committed" fields in
    let* url=optional_text "url" fields in let* ready_state=optional_text "readyState" fields in
    let* requested=text "waitUntil" fields in
    let* wait_until=match requested with
      | "commit" -> Ok Commit | "domcontentloaded" -> Ok Dom_content_loaded
      | "load" -> Ok Load | "networkidle" -> Ok Network_idle
      | _ -> Error "invalid native navigation lifecycle" in
    Ok (Some (Navigation_timed_out {timeout_ms;committed;url;ready_state;wait_until}))
    | _ -> Error "unsupported native workflow error code"
let validate_native_error value =
  let* observed=native_error ["nativeError",value] in
  match observed with
  | Some _ -> Ok value
  | None -> Error "missing native SDK diagnostic"
let saved_fetch_receipt filename value =
  let* fields=Json_decode_fields.object_fields ~context:"saved fetch receipt"
    ~required:["ok";"status";"statusText";"url";"headers";"downloadId";"suggestedFilename";"source"] value in
  let* _=bool "ok" fields in let* _=integer "status" fields in
  let* _=text "statusText" fields in let* _=text "url" fields in
  let* headers=get "headers" fields in
  let* ()=match headers with
    | `Assoc headers when List.length headers=List.length (List.sort_uniq String.compare (List.map fst headers))
        && List.for_all (function _,`String _ -> true | _,_ -> false) headers -> Ok ()
    | _ -> Error "invalid saved fetch headers" in
  let* id=text "downloadId" fields in
  let* ()=match Uuidm.of_string id with Some uuid when Uuidm.to_string uuid=id -> Ok ()
    | None|Some _ -> Error "invalid saved fetch download ID" in
  let* name=text "suggestedFilename" fields in let* source=text "source" fields in
  if name=filename && source="fetch" then Ok () else Error "saved fetch provenance does not match its request"
(* A wait that ran out says what was still moving. *)
let quiet_receipt value =
  match Json_decode_fields.object_fields ~context:"quiet wait receipt" ~required:["quiet";"waitedMs"]
    ~optional:["still"] value with
  | Error _ -> false
  | Ok fields ->
    (match List.assoc_opt "quiet" fields,List.assoc_opt "waitedMs" fields,List.assoc_opt "still" fields with
     | Some (`Bool true),Some (`Int waited),None -> waited>=0
     | Some (`Bool false),Some (`Int waited),Some (`List (_::_ as still)) ->
       waited>=0 && List.for_all (function `String text -> text<>"" | _ -> false) still
     | _ -> false)
let observation_receipt (step:W.step) value =
  let* ()=match W.fetch_save_name step with None -> Ok () | Some filename -> saved_fetch_receipt filename value in
  let valid=match step.action with
    | W.Url|Title|Snapshot -> (match value with `String _ -> true | _ -> false)
    | Info -> (match value with `Assoc _ -> true | _ -> false)
    | Events -> (match value with `List _ -> true | _ -> false)
    | Wait_for_quiet _ -> quiet_receipt value
    | Cancel_download id ->
      (match Json_decode_fields.object_fields ~context:"download cancel receipt" ~required:["downloadId";"source";"cancelReturned"] value with
       | Error _ -> false
       | Ok fields -> List.assoc_opt "downloadId" fields=Some (`String id)
           && List.assoc_opt "source" fields=Some (`String "native_download")
           && List.assoc_opt "cancelReturned" fields=Some (`Bool true))
    (* A screenshot's receipt is read by [shot_of_receipt]. *)
    | Screenshot _
    | Click _|Click_and_wait_for_popup _|Double_click _|Hover _|Drag_and_drop _|Mouse_click _|Mouse_move _|Mouse_wheel _
    | Fill _|Press _|Focus _|Reload|Keyboard_type _|Keyboard_insert_text _|Keyboard_paste _|Keyboard_press _
    | Select_option _|Goto _|Wait_for_url _|Wait_for_selector _|Wait_for_load_state _
    | Evaluate _|Wait_for_function _|Fetch _ -> true in
  if valid then Ok () else Error ("invalid native " ^ W.method_name step.action ^ " observation receipt")
(* The script answers the region it photographed, which the viewport's edges
   can have cut. *)
let shot_of_receipt (step:W.step) ~index receipt = match step.action with
  | Screenshot {region=asked;zoom=_} ->
    let* fields=Json_decode_fields.object_fields ~context:"screenshot receipt" ~required:["before";"after";"path"]
      ~optional:["region"] receipt in
    let* path=text "path" fields in
    let* before=get "before" fields in let* after=get "after" fields in
    let* region=match asked,List.assoc_opt "region" fields with
      | None,None -> Ok None
      | Some _,Some taken -> Result.map Option.some (W.region_of_json taken)
      | Some _,None|None,Some _ -> Error "screenshot region does not answer the one the step asked for" in
    Ok (Some {index;path;before;after;region})
  | Click _|Click_and_wait_for_popup _|Double_click _|Hover _|Drag_and_drop _|Mouse_click _|Mouse_move _|Mouse_wheel _
  | Fill _|Press _|Focus _|Reload|Keyboard_type _|Keyboard_insert_text _|Keyboard_paste _|Keyboard_press _
  | Select_option _|Goto _|Wait_for_url _|Wait_for_selector _|Wait_for_load_state _
  | Evaluate _|Wait_for_function _|Fetch _|Cancel_download _|Url|Title|Info|Snapshot|Events
  | Wait_for_quiet _ -> Ok None
let pixel key fields = let* value=get key fields in match value with
  | `Int value -> Ok (float_of_int value)
  | `Float value when Float.is_finite value -> Ok value
  | _ -> Error ("workflow receipt has invalid " ^ key)
(* What the page showed of a click. The SDK confirms the press without a word of
   what took it. A click at a point has its place even when the page did not see
   it. The viewport that it was in is for marking a picture and not for the
   caller. *)
let landing ~at_point ~index value =
  let* outcome=match value with `Assoc fields -> text "outcome" fields
    | _ -> Error "click landing is not an object" in
  let place=["x";"y";"viewport"] in
  let* required,optional=match outcome with
    | "clicked"|"pressed" -> Ok ("element"::place,[])
    | "unseen"|"left" -> Ok (if at_point then (place,["element"]) else ([],[]))
    | "unknown" -> Ok (["reason"],[])
    | _ -> Error ("unsupported click landing " ^ outcome) in
  let* fields=Json_decode_fields.object_fields ~context:"click landing" ~required:("outcome"::required) ~optional value in
  let* _=optional_text "element" fields in let* _=optional_text "reason" fields in
  let+ click=match List.assoc_opt "viewport" fields with
    | None -> Ok None
    | Some viewport ->
      let* viewport=Browser_lane.Pointer.viewport_of_json viewport in
      let* x=pixel "x" fields in let* y=pixel "y" fields in
      Ok (Some {index;x;y;viewport}) in
  ["landed",`Assoc (List.remove_assoc "viewport" fields)],click
(* The SDK has already confirmed the click, so what the page says of it cannot
   undo it or the steps after it: evidence that does not read is no evidence. *)
let evidence = function
  | Ok landed -> Ok landed
  | Error reason -> Ok (["landed",`Assoc ["outcome",`String "unknown";"reason",`String reason]],None)
let landed_row (step:W.step) ~index row = match step.action,List.assoc_opt "landed" row with
  | _,None -> Ok ([],None)
  | (Click _|Double_click _),Some value -> evidence (landing ~at_point:false ~index value)
  | Mouse_click _,Some value -> evidence (landing ~at_point:true ~index value)
  | (Click_and_wait_for_popup _|Hover _|Drag_and_drop _|Mouse_move _|Mouse_wheel _
    |Fill _|Press _|Focus _|Reload|Keyboard_type _|Keyboard_insert_text _|Keyboard_paste _|Keyboard_press _
    |Select_option _|Goto _|Wait_for_url _|Wait_for_selector _|Wait_for_load_state _
    |Evaluate _|Wait_for_function _|Fetch _|Cancel_download _|Url|Title|Info|Snapshot|Screenshot _|Events
    |Wait_for_quiet _),Some _ -> Error "a step that does not click claimed a landing"
(* Whether the document of a snapshot was still arriving. The script says so of
   that snapshot alone, and says nothing of a whole one. *)
let document_loading fields = match List.assoc_opt "documentLoading" fields with
  | None -> Ok []
  | Some (`Bool true) -> Ok ["documentLoading",`Bool true]
  | Some _ -> Error "a snapshot of a whole document says nothing of its loading"
let loading_row (step:W.step) row =
  let* loading=document_loading row in
  match step.action,loading with
  | _,[] | Snapshot,_::_ -> Ok loading
  | (Click _|Double_click _|Mouse_click _
    |Click_and_wait_for_popup _|Hover _|Drag_and_drop _|Mouse_move _|Mouse_wheel _
    |Fill _|Press _|Focus _|Reload|Keyboard_type _|Keyboard_insert_text _|Keyboard_paste _|Keyboard_press _
    |Select_option _|Goto _|Wait_for_url _|Wait_for_selector _|Wait_for_load_state _
    |Evaluate _|Wait_for_function _|Fetch _|Cancel_download _|Url|Title|Info|Screenshot _|Events
    |Wait_for_quiet _),_::_ -> Error "a step that takes no snapshot said its document was loading"
let page_identity_of_json value =
  let* fields=Json_decode_fields.object_fields ~context:"workflow Page" ~required:["spaceId";"label";"targetId";"openedBy"] value in
  let* space_id=integer "spaceId" fields in
  let* page=Browser_surface.ego_page_of_json (`Assoc (List.remove_assoc "spaceId" fields)) in
  match page.label with
  | Some label -> Ok {space_id;label;target_id=page.target_id;opened_by=page.opened_by}
  | None -> Error "workflow Page must remain managed"
(* The steps whose receipt or failure is read in a way of its own. *)
type role = Popup_trigger | Raw_typing | Selector_press | Viewport_click | Download_cancel | Other
let role (step:W.step) = match step.action with
  | Click_and_wait_for_popup _ -> Popup_trigger
  | Keyboard_type _ -> Raw_typing
  | Press _ -> Selector_press
  | Mouse_click {viewport=Some _;_} -> Viewport_click
  | Cancel_download _ -> Download_cancel
  | Click _|Double_click _|Hover _|Drag_and_drop _|Mouse_click {viewport=None;_}|Mouse_move _|Mouse_wheel _
  | Fill _|Focus _|Reload|Keyboard_insert_text _|Keyboard_paste _|Keyboard_press _
  | Select_option _|Goto _|Wait_for_url _|Wait_for_selector _|Wait_for_load_state _
  | Evaluate _|Wait_for_function _|Fetch _|Url|Title|Info|Snapshot|Screenshot _|Events
  | Wait_for_quiet _ -> Other
let popup_step step = role step = Popup_trigger
let raw_step step = role step = Raw_typing
let popup_at (request:W.t) index =
  match List.nth_opt request.steps index with Some step -> popup_step step | None -> false
(* The steps that call the SDK's page.click, page.dblclick or page.dragAndDrop. *)
let refusable_gesture (step:W.step) = match step.action with
  | Click _ | Click_and_wait_for_popup _ -> Some Release.Click
  | Double_click _ -> Some Release.Double_click
  | Drag_and_drop _ -> Some Release.Drag_and_drop
  | Hover _|Mouse_click _|Mouse_move _|Mouse_wheel _
  | Fill _|Press _|Focus _|Reload|Keyboard_type _|Keyboard_insert_text _|Keyboard_paste _|Keyboard_press _
  | Select_option _|Goto _|Wait_for_url _|Wait_for_selector _|Wait_for_load_state _
  | Evaluate _|Wait_for_function _|Fetch _|Cancel_download _|Url|Title|Info|Snapshot|Screenshot _|Events
  | Wait_for_quiet _ -> None
let window_page (identity:page_identity) =
  {Window.space_id=identity.space_id;native={Browser_surface.label=Some identity.label;
    target_id=identity.target_id;opened_by=identity.opened_by}}
let page_at (pages:pages) index =
  List.fold_left (fun current (transition:transition) ->
    if transition.selected && transition.index<index then transition.popup else current) pages.source pages.transitions
let pages_of_json (request:W.t) ~windows ~count fields =
  match List.assoc_opt "pages" fields with
  | None -> Ok None
  | Some value ->
    let* ()=if List.exists popup_step request.steps || List.exists raw_step request.steps then Ok ()
      else Error "workflow declared unrequested Page identities" in
    let* fields=Json_decode_fields.object_fields ~context:"workflow pages" ~required:["source";"current";"transitions"] value in
    let page key=let* value=get key fields in page_identity_of_json value in
    let* source=page "source" in let* current=page "current" in
    let* ()=match windows with
      | Some context when window_page source<>Raw.source context -> Error "workflow source Page disagrees with native typing context"
      | None|Some _ -> Ok () in
    let* rows=get "transitions" fields in
    let* rows=match rows with `List rows -> Ok rows | _ -> Error "workflow Page transitions must be an array" in
    let rec decode previous active acc = function
      | [] -> if active=current then Ok (List.rev acc) else Error "workflow current Page disagrees with its transitions"
      | value::rest ->
        let* fields=Json_decode_fields.object_fields ~context:"workflow transition" ~required:["index";"source";"popup";"selected"] value in
        let* index=integer "index" fields in let* selected=bool "selected" fields in
        let* raw=get "source" fields in let* observed=page_identity_of_json raw in
        let* raw=get "popup" fields in let* popup=page_identity_of_json raw in
        let* ()=if index>previous && popup_at request index && observed=active
            && popup.space_id=source.space_id && popup.label<>active.label
            && popup.target_id<>active.target_id
            && (if selected then index<count else index=count && rest=[])
          then Ok () else Error "workflow popup identity or progress does not match the request" in
        let transition={index;source=observed;popup;selected} in
        decode index (if selected then popup else active) (transition::acc) rest in
    let* transitions=decode (-1) source [] rows in
    let* ()=if List.mapi (fun index step -> index,step) request.steps |> List.for_all (fun (index,step) ->
        index>=count || not (popup_step step) || List.exists (fun transition -> transition.index=index && transition.selected) transitions)
      then Ok () else Error "completed popup step has no canonical Page transition" in
    Ok (Some {source;current;transitions})
let pending_action (request:W.t) ~count fields =
  match List.assoc_opt "pendingAction" fields with
  | None -> Ok None
  | Some value ->
    let* fields=Json_decode_fields.object_fields ~context:"pending popup trigger" ~required:["index";"method";"receipt"] value in
    let* index=integer "index" fields in let* method_=text "method" fields in
    let* receipt=get "receipt" fields in
    if index=count && method_="clickAndWaitForPopup" && popup_at request index
    then Ok (Some (index,Release.answer_of_json receipt))
    else Error "pending popup trigger does not match the request"
let receipts_do_not_show reason =
  "workflow reports a released input that its receipts do not show: " ^ Release.describe reason

(* ------------------------------------------------------------------ *)
(* The steps that the script completed *)

(* Each row is the next step of the request. *)
type progress =
  { count : int
  ; remaining : W.step list
  ; has_effect : bool
  ; answers : (int * Release.answer) list
      (* the SDK's answer for each input-holding step that returned *)
  ; rows : Yojson.Safe.t list  (* to publish: no private capture or path is in them *)
  ; shots : shot list
  ; clicks : click list  (* whose place is known *)
  ; cleanup_pending : bool
      (* the last step typed, and its native observation may still be there *)
  }

(* Raw typing returns nothing. What it did is read from its native window. *)
let typing_row ~window index row receipt =
  let* () = require (receipt = `Null) "raw typing cannot claim a native action receipt" in
  let* capture = get "nativeInputWindow" row in
  let* outcome = window index capture in
  match outcome with
  | Raw.Completed { expected; completion; cleanup } ->
    let+ answer = Release.answer_of_window ~expected completion in
    ( Some answer
    , [ "nativeCompletion", Window.public_summary completion ]
    , cleanup <> Raw.Returned )
  | Raw.Not_entered _ | Raw.Entered_unconfirmed _ ->
    Error "completed raw typing has no verified native tail"
;;

let receipt_row (step : W.step) row receipt =
  let+ () =
    require
      (not (List.mem_assoc "nativeInputWindow" row))
      "non-raw step claimed a native typing window"
  in
  let answer =
    if W.holds_input step.action then Some (Release.answer_of_json receipt) else None
  in
  answer, [], false
;;

let next_step ~window progress value =
  let index = progress.count in
  let* () =
    require
      (not progress.cleanup_pending)
      "workflow continued after unconfirmed native cleanup"
  in
  let* row =
    Json_decode_fields.object_fields
      ~context:"workflow step receipt"
      ~required:[ "index"; "method"; "receipt" ]
      ~optional:[ "nativeInputWindow"; "landed"; "documentLoading" ]
      value
  in
  let* observed = integer "index" row in
  let* method_ = text "method" row in
  let* receipt = get "receipt" row in
  match progress.remaining with
  | [] -> Error "workflow completed more steps than requested"
  | step :: remaining ->
    let* () =
      require
        (observed = index && String.equal method_ (W.method_name step.action))
        "workflow completed steps do not match the request"
    in
    let* () = observation_receipt step receipt in
    let* shot = shot_of_receipt step ~index receipt in
    let* landed, click = landed_row step ~index row in
    let* loading = loading_row step row in
    let+ answer, completion, cleanup_pending =
      if raw_step step
      then typing_row ~window index row receipt
      else receipt_row step row receipt
    in
    { count = index + 1
    ; remaining
    ; has_effect = progress.has_effect || W.is_effect step.action
    ; answers =
        (match answer with
         | Some answer -> (index, answer) :: progress.answers
         | None -> progress.answers)
    ; rows =
        `Assoc
          ([ "index", `Int index
           ; "method", `String method_
           ; "receipt", (if Option.is_none shot then receipt else `Null)
           ]
           @ landed
           @ loading
           @ completion)
        :: progress.rows
    ; shots = Option.to_list shot @ progress.shots
    ; clicks = Option.to_list click @ progress.clicks
    ; cleanup_pending
    }
;;

let completed_steps ~window (request : W.t) values =
  let start =
    { count = 0
    ; remaining = request.steps
    ; has_effect = false
    ; answers = []
    ; rows = []
    ; shots = []
    ; clicks = []
    ; cleanup_pending = false
    }
  in
  let+ newest_first =
    List.fold_left
      (fun progress value -> Result.bind progress (fun progress -> next_step ~window progress value))
      (Ok start)
      values
  in
  { newest_first with
    answers = List.rev newest_first.answers
  ; rows = List.rev newest_first.rows
  ; shots = List.rev newest_first.shots
  ; clicks = List.rev newest_first.clicks
  }
;;

(* ------------------------------------------------------------------ *)
(* What the script says of the whole run *)

type report =
  { fields : (string * Yojson.Safe.t) list
  ; started : bool
  ; completed_effect : bool
  ; input_released : bool
  ; pages : pages option
  ; progress : progress
  ; pending : (int * Release.answer) option
      (* a popup trigger that returned, whose popup is not selected *)
  }

let published report failure =
  `Assoc
    (List.map
       (fun (key, value) ->
          ( key
          , match key with
            | "completed" -> `List report.progress.rows
            | "failure" -> failure
            | _ -> value ))
       report.fields)
;;

let finished (request : W.t) report =
  let { fields; progress; input_released; pages; _ } = report in
  let* () =
    require
      (progress.remaining = []
       && report.pending = None
       && report.started = progress.has_effect
       && input_released
       && not progress.cleanup_pending)
      "workflow success omitted requested steps, cleanup or input release"
  in
  let* input =
    match Release.heard ~says_released:input_released progress.answers None with
    | Release.Agreed (Settled settled) -> Ok settled
    | Agreed (Unconfirmed reason) | Contradicted reason ->
      Error (receipts_do_not_show reason)
  in
  let* url_before = text "urlBefore" fields in
  let* () =
    require
      (String.equal url_before request.expected_url)
      "workflow starting URL does not match request"
  in
  let* _ = text "url" fields in
  let* _ = text "title" fields in
  let* _ = text "snapshot" fields in
  let* _ = document_loading fields in
  let* truncated = bool "truncated" fields in
  let* chars = integer "chars" fields in
  let+ () =
    require (truncated = (chars > request.max_chars)) "workflow snapshot cut flags disagree"
  in
  Completed
    { reply = published report `Null
    ; input
    ; pages
    ; shots = progress.shots
    ; clicks = progress.clicks
    }
;;

(* ------------------------------------------------------------------ *)
(* A run that stopped *)

(* A raw typing that failed: whether the step was entered, and why its end is
   not known. *)
let typing_failure ~window { progress; pending; _ } ~index ~method_ failed =
  match method_, List.assoc_opt "nativeInputWindow" failed with
  | "nativeTyping", Some capture when index = progress.count && pending = None ->
    (match progress.remaining with
     | step :: _ when raw_step step ->
       let* outcome = window index capture in
       (match outcome with
        | Raw.Completed _ -> Error "failed native typing already has a verified completion"
        | Raw.Not_entered reason -> Ok (Some (false, reason))
        | Raw.Entered_unconfirmed reason -> Ok (Some (true, reason)))
     | [] | _ :: _ -> Error "native typing failure does not match its requested step")
  | "nativeTyping", (Some _ | None) ->
    Error "native typing failure has no private native capture"
  | _, Some _ -> Error "non-raw failure claimed a native typing window"
  | _, None -> Ok None
;;

let failure_diagnostic ~method_ failed =
  let claims key = List.mem_assoc key failed in
  let* () =
    match method_ with
    | "nativeTyping" | "nativeCleanup" ->
      require
        (not (claims "dialog" || claims "eventError"))
        "native typing claimed unrelated SDK diagnostics"
    | _ -> Ok ()
  in
  let* () =
    require
      (String.equal method_ "popupWait" || not (claims "eventError"))
      "popup event diagnostics do not match the failed operation"
  in
  match native_error failed with
  | Ok observed -> Ok observed
  (* A malformed diagnostic from the separately failed nonholding cleanup
     cannot erase an already authenticated raw tail or become public JSON. *)
  | Error _ when String.equal method_ "nativeCleanup" -> Ok None
  | Error detail -> Error detail
;;

(* What the place where a run stopped says: whether an effect had begun by
   then, and, when the failed step holds input, what the SDK gave for it in
   place of a clean answer. The place is one of the script's own, or the method
   of the step that it was running. *)
let stopped_at (request : W.t) { progress; pending; _ } ~index ~method_ ~typing failed =
  let { count; remaining; has_effect; cleanup_pending; _ } = progress in
  let asked = List.nth_opt request.steps index in
  let at_next = index = count in
  let before wanted =
    at_next
    &&
    match asked with
    | Some step -> role step = wanted
    | None -> false
  in
  let when_ holds stopped =
    let+ () = require holds "workflow failure does not match its progress" in
    stopped
  in
  let no_step_entered = has_effect, None in
  match method_ with
  | "nativeTyping" ->
    (match typing with
     | Some (true, reason) ->
       let why = Release.Native_window_unconfirmed (Raw.failure_reason reason) in
       Ok (true, Some (index, Release.of_unreleased why))
     | Some (false, _) -> Ok (true, None)
     | None -> Error "native typing failure has no typed outcome")
  | "nativeCleanup" -> when_ (at_next && count > 0 && cleanup_pending) no_step_entered
  | "initialUrl" | "pageIdentity" -> when_ (at_next && count = 0 && pending = None) no_step_entered
  | "popupPreflight" -> when_ (before Popup_trigger && pending = None) no_step_entered
  | "popupWait" | "popupIdentity" ->
    when_ (before Popup_trigger && Option.is_some pending) (true, None)
  | "downloadPreflight" -> when_ (before Download_cancel) no_step_entered
  | "inputPreflight" -> when_ (before Selector_press) no_step_entered
  | "viewportPreflight" -> when_ (before Viewport_click) no_step_entered
  | "observation" -> when_ (at_next && count > 0) no_step_entered
  | "snapshot" when at_next && remaining = [] -> Ok no_step_entered
  | _ ->
    (match asked with
     | Some step when String.equal method_ (W.method_name step.action) ->
       let holds = W.holds_input step.action in
       if at_next
       then (
         (* A thrown click, double click or drag is a refusal before its press only when
            the SDK error's declared name and kind say so; anything else gave no answer. *)
         let thrown = Option.value (List.assoc_opt "thrown" failed) ~default:`Null in
         let answer = Release.answer_of_error (refusable_gesture step) thrown in
         Ok
           ( has_effect || W.is_effect step.action
           , if holds && pending = None then Some (index, answer) else None ))
       else
         (* A step that returned, and left a dialog open. *)
         when_
           (index + 1 = count && List.mem_assoc "dialog" failed)
           ( has_effect
           , if holds
             then Some (index, Release.of_unreleased Release.Receipt_with_dialog)
             else None )
     | Some _ | None -> Error "workflow failed method does not match its step")
;;

(* The failure as a caller may read it. The raw SDK error is only for the judge,
   and a run that typed gives no words of its own: they could hold the text. *)
let public_failure ~windowed ~typing ~native_error ~refused ~index ~method_ ~message failed =
  let message =
    match typing with
    | Some _ -> "native typing completion is unconfirmed; never replay this step"
    | None when windowed ->
      "native workflow stopped; inspect progress before continuing; never replay uncertain input"
    | None -> message
  in
  let kept =
    List.filter_map
      (fun ((key, _) as field) ->
         match key with
         | "message" -> Some (key, `String message)
         | "thrown" -> None
         | "nativeError" when Option.is_none native_error -> None
         | _ -> Some field)
      failed
  in
  let shown =
    match typing with
    | Some (_, reason) ->
      [ "message", `String message
      ; "index", `Int index
      ; "method", `String method_
      ; "nativeInput", Raw.public_failure reason
      ]
      @ List.filter (fun (key, _) -> String.equal key "nativeError") kept
    | None ->
      kept
      @ Option.fold refused ~none:[] ~some:(fun resolution ->
        [ ( "refusedBeforePress"
          , `Assoc [ "kind", `String (Release.resolution_to_wire resolution) ] )
        ])
  in
  `Assoc shown, message
;;

let stopped ~windowed ~window (request : W.t) report failure =
  let { started; completed_effect; input_released; pages; progress; pending; _ } = report in
  let { count; answers; cleanup_pending; _ } = progress in
  let* failed =
    Json_decode_fields.object_fields
      ~context:"workflow failure"
      ~required:[ "index"; "method"; "message" ]
      ~optional:[ "dialog"; "nativeError"; "eventError"; "nativeInputWindow"; "thrown" ]
      failure
  in
  let* index = integer "index" failed in
  let* method_ = text "method" failed in
  let* message = text "message" failed in
  let* () =
    require
      (cleanup_pending = String.equal method_ "nativeCleanup")
      "workflow native cleanup failure disagrees with progress"
  in
  let every_popup_came_before =
    match pages with
    | None -> true
    | Some pages ->
      List.for_all (fun (transition : transition) -> transition.index < count) pages.transitions
  in
  let* () =
    require
      ((not cleanup_pending) || (pending = None && every_popup_came_before))
      "workflow progressed after unconfirmed native cleanup"
  in
  let* typing = typing_failure ~window report ~index ~method_ failed in
  let* native_error = failure_diagnostic ~method_ failed in
  let* expected_started, entered = stopped_at request report ~index ~method_ ~typing failed in
  let* () =
    require (started = expected_started) "workflow failed-step effect flag disagrees"
  in
  (* The failed step is one more answer for the same rule as the completed ones. *)
  let+ input =
    match
      Release.heard
        ~says_released:input_released
        (answers @ Option.to_list pending)
        entered
    with
    | Release.Agreed judged -> Ok judged
    | Contradicted reason -> Error (receipts_do_not_show reason)
  in
  let refused_before_press =
    match entered with
    | Some (_, Release.Refused_before_press resolution) -> Some resolution
    | Some
        ( _
        , ( Release.Receipt_without_dialog
          | Release.Native_window_tail _
          | Release.Unreleased _ ) )
    | None -> None
  in
  let shown, message =
    public_failure
      ~windowed
      ~typing
      ~native_error
      ~refused:refused_before_press
      ~index
      ~method_
      ~message
      failed
  in
  Stopped
    { receipt = published report shown
    ; message
    ; completed = count
    ; effect_started = started
    ; completed_effect
    ; input
    ; native_error
    ; pages
    ; shots = progress.shots
    ; clicks = progress.clicks
    ; refused_before_press
    }
;;

let decode ~windows (request : W.t) receipt =
  let* fields =
    Json_decode_fields.object_fields
      ~context:"workflow receipt"
      ~required:[ "completed"; "effectStarted"; "completedEffect"; "inputReleased"; "failure" ]
      ~optional:
        [ "urlBefore"
        ; "url"
        ; "title"
        ; "snapshot"
        ; "truncated"
        ; "chars"
        ; "documentLoading"
        ; "pages"
        ; "pendingAction"
        ]
      receipt
  in
  let asks_for step_is = List.exists step_is request.steps in
  let* started = bool "effectStarted" fields in
  let* completed_effect = bool "completedEffect" fields in
  let* input_released = bool "inputReleased" fields in
  let* () =
    require
      (input_released
       || (started && asks_for (fun (step : W.step) -> W.holds_input step.action)))
      "workflow claims a held input without an input-holding effect"
  in
  let* raw = get "completed" fields in
  let* completed =
    match raw with
    | `List values -> Ok values
    | _ -> Error "workflow completed is not an array"
  in
  let* pages = pages_of_json request ~windows ~count:(List.length completed) fields in
  let* () =
    require
      ((not started) || Option.is_some pages || not (asks_for popup_step || asks_for raw_step))
      "started workflow omitted its source Page identity"
  in
  let window index capture =
    match windows, pages with
    | Some context, Some pages ->
      Raw.decode context ~index ~current:(window_page (page_at pages index)) capture
    | None, _ | _, None -> Error "native typing has no Host-owned Page and pending context"
  in
  let* progress = completed_steps ~window request completed in
  let* pending = pending_action request ~count:progress.count fields in
  let* () =
    require
      (completed_effect = (progress.has_effect || Option.is_some pending)
       && ((not completed_effect) || started))
      "workflow effect flags do not match completed steps"
  in
  let report =
    { fields; started; completed_effect; input_released; pages; progress; pending }
  in
  let* failure = get "failure" fields in
  match failure with
  | `Null -> finished request report
  | `Assoc _ -> stopped ~windowed:(Option.is_some windows) ~window request report failure
  | _ -> Error "workflow failure must be null or an object"
;;
