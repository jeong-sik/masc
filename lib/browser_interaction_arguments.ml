(* See [browser_interaction_arguments.mli]. *)

module B = Browser_lane
open Result.Syntax

(* ------------------------------------------------------------------ *)
(* Arguments, read one at a time. Each is named where it is read, so what an
   action takes and what it reads are one list. *)

type 'a arguments =
  { names : string list
  ; take : (string * Yojson.Safe.t) list -> ('a, string) result
  }

let may name reader =
  { names = [ name ]
  ; take =
      (fun given ->
         match List.assoc_opt name given with
         | Some value -> Result.map Option.some (reader name value)
         | None -> Ok None)
  }
;;

(* Reads further than one argument at a time can. *)
let that further { names; take } = { names; take = (fun given -> Result.bind (take given) further) }

let need name reader =
  that (Option.to_result ~none:(name ^ " is required")) (may name reader)
;;

let nothing = { names = []; take = (fun _ -> Ok ()) }

(* Below these two, a [let+] reads arguments, and [let*] is still of a result. *)
let ( let+ ) arguments value = that (fun read -> Ok (value read)) arguments

let ( and+ ) one other =
  { names = one.names @ other.names
  ; take =
      (fun given ->
         let* first = one.take given in
         let* second = other.take given in
         Ok (first, second))
  }
;;

(* ------------------------------------------------------------------ *)
(* Values *)

(* A reader of [Browser_lane] says itself what it refuses. *)
let by reader (_ : string) json = reader json

let text name : Yojson.Safe.t -> _ = function
  | `String text -> Ok text
  | _ -> Error (name ^ " must be text")
;;

let nonblank name json =
  let* text = text name json in
  if String.equal (String.trim text) "" then Error (name ^ " must not be blank") else Ok text
;;

let typed_text name json =
  let* text = text name json in
  Result.map (fun () -> text) (B.Keyboard.validate_text text)
;;

(* The largest whole number that JavaScript keeps exactly. *)
let largest = 9007199254740991

let whole ~least ~most name : Yojson.Safe.t -> _ = function
  | `Int value when least <= value && value <= most -> Ok value
  | _ -> Error (Printf.sprintf "%s must be a whole number from %d to %d" name least most)
;;

let listed reader name : Yojson.Safe.t -> _ = function
  | `List values -> Json_decode_fields.decode_list name (reader name) values
  | _ -> Error (name ^ " must be a list")
;;

let dragged name : Yojson.Safe.t -> _ = function
  | `Assoc [ "selector", selector ] -> nonblank (name ^ " selector") selector
  | _ -> Error (name ^ " must be {selector}")
;;

let button name json =
  let* raw = text name json in
  Option.to_result
    (B.Pointer.button_of_string raw)
    ~none:
      (name
       ^ " must be one of "
       ^ String.concat ", " (List.map B.Pointer.button_to_string B.Pointer.all_of_button))
;;

(* ------------------------------------------------------------------ *)
(* Arguments that several actions take, or that go together *)

type element =
  | By_selector of string
  | By_node of B.node_ref
  | By_snapshot of B.snapshot_target

let element =
  that
    (function
      | Some selector, None, None, None -> Ok (By_selector selector)
      | None, Some document_id, Some node_id, None -> Ok (By_node { document_id; node_id })
      | None, None, None, Some target -> Ok (By_snapshot target)
      | _ -> Error "name one element, by selector, by documentId and nodeId, or by target")
    (let+ selector = may "selector" nonblank
     and+ document_id = may "documentId" nonblank
     and+ node_id = may "nodeId" nonblank
     and+ target = may "target" (by B.snapshot_target_of_json) in
     selector, document_id, node_id, target)
;;

let point name = need name (by B.Pointer.point_of_json)
let viewport = need "viewport" (by B.Pointer.viewport_of_json)

(* A scroll distance is a CSS-pixel delta, so a delta left out moves nothing on
   that axis. The tool schema never required x or y, yet scroll with y alone was
   refused: 19 times between 2026-11-02 and 11-09, and 18 of them were followed
   within 25 seconds by the same call with x set to 0. At least one axis has to
   be named. *)
let deltas =
  let delta = whole ~least:(-largest) ~most:largest in
  that
    (function
      | None, None ->
        Error "give x, y or both as CSS-pixel deltas; an axis left out does not move"
      | x, y -> Ok (Option.value x ~default:0, Option.value y ~default:0))
    (let+ x = may "x" delta
     and+ y = may "y" delta in
     x, y)
;;

let viewport_size =
  let side = whole ~least:B.viewport_side_min_px ~most:B.viewport_side_max_px in
  that
    (function
      | Some width, Some height -> Ok (B.Fit { width; height })
      | None, None -> Ok B.Browser_default
      | Some _, None | None, Some _ ->
        Error "give width and height together, or neither to restore the browser's size")
    (let+ width = may "width" side
     and+ height = may "height" side in
     width, height)
;;

let selection =
  let distinct values =
    List.compare_lengths (List.sort_uniq String.compare values) values = 0
  in
  that
    (function
      | Some value, None -> Ok (B.Single_option value)
      | None, Some values when distinct values -> Ok (B.Multiple_options values)
      | None, Some _ -> Error "values must be distinct"
      | None, None | Some _, Some _ ->
        Error "give one option as value, or a list as values ([] clears a multiple select)")
    (let+ value = may "value" text
     and+ values = may "values" (listed text) in
     value, values)
;;

let key =
  that
    (fun (key, modifiers) ->
       B.Keyboard.of_wire ~key ~modifiers:(Option.value modifiers ~default:[]))
    (let+ key = need "key" text
     and+ modifiers = may "modifiers" (listed text) in
     key, modifiers)
;;

(* ------------------------------------------------------------------ *)

let by_action =
  [ ( "click"
    , let+ element = element in
      match element with
      | By_selector selector -> B.Click selector
      | By_node node -> B.Click_node node
      | By_snapshot target -> B.Click_target target )
  ; ( "double_click"
    , let+ element = element in
      match element with
      | By_selector selector -> B.Double_click (Selector selector)
      | By_node node -> B.Double_click (Scene_node node)
      | By_snapshot target -> B.Double_click_target target )
  ; ( "hover"
    , let+ element = element in
      match element with
      | By_selector selector -> B.Hover (Selector selector)
      | By_node node -> B.Hover (Scene_node node)
      | By_snapshot target -> B.Hover_target target )
  ; ( "fill"
    , let+ element = element
      and+ text = need "text" text in
      match element with
      | By_selector selector -> B.Fill { selector; text }
      | By_node target -> B.Fill_node { target; text }
      | By_snapshot target -> B.Fill_target { target; text } )
  ; ( "select_option"
    , let+ selector = need "selector" nonblank
      and+ selection = selection in
      B.Select_option { selector; selection } )
  ; ( "drag_to"
    , let+ source = need "source" dragged
      and+ destination = need "destination" dragged in
      B.Drag_to { source; destination } )
  ; ( "follow_link"
    , let+ document_id = need "documentId" nonblank
      and+ node_id = need "nodeId" nonblank in
      B.Follow_link { document_id; node_id } )
  ; ( "type_text"
    , let+ document_id = need "documentId" nonblank
      and+ text = need "text" typed_text in
      B.Type_text { document_id; text } )
  ; ( "press_key"
    , let+ document_id = need "documentId" nonblank
      and+ key = key in
      B.Press_key { document_id; key } )
  ; ( "scroll"
    , let+ x, y = deltas in
      B.Scroll { x; y } )
  ; ( "scroll_at"
    , let+ point = point "point"
      and+ viewport = viewport
      and+ x, y = deltas in
      B.Scroll_at { point; viewport; x; y } )
  ; ( "click_at"
    , let+ point = point "point"
      and+ viewport = viewport
      and+ button = may "button" button in
      B.Click_at { point; viewport; button = Option.value button ~default:B.Pointer.Primary } )
  ; ( "double_click_at"
    , let+ point = point "point"
      and+ viewport = viewport in
      B.Double_click_at { point; viewport } )
  ; ( "hover_at"
    , let+ point = point "point"
      and+ viewport = viewport in
      B.Hover_at { point; viewport } )
  ; ( "tap_at"
    , let+ point = point "point"
      and+ viewport = viewport in
      B.Tap_at { point; viewport } )
  ; ( "swipe"
    , let+ from = point "from"
      and+ to_ = point "to"
      and+ viewport = viewport
      and+ via = may "via" (listed (by B.Pointer.point_of_json))
      and+ duration_ms = may "durationMs" (whole ~least:0 ~most:largest) in
      B.Swipe
        { from
        ; to_
        ; viewport
        ; via = Option.value via ~default:[]
        ; duration_ms = Option.value duration_ms ~default:0
        } )
  ; ( "set_viewport"
    , let+ size = viewport_size in
      B.Set_viewport size )
  ; ( "activate_tab"
    , let+ () = nothing in
      B.Activate_tab )
  ]
;;

let actions = List.map fst by_action

let names =
  List.concat_map (fun (_, arguments) -> arguments.names) by_action
  |> List.sort_uniq String.compare
;;

let read ~action given =
  let* arguments =
    Option.to_result
      (List.assoc_opt action by_action)
      ~none:("action must be one of " ^ String.concat ", " actions)
  in
  let* () =
    Json_decode_fields.object_members
      ~context:action
      ~required:[]
      ~optional:arguments.names
      given
  in
  arguments.take given
;;
