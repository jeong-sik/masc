open Mac_apps.Mac_port
module S = Mcp_protocol.Mcp_types

type t = Run.answer

let only parts = { Run.parts; completed = []; stop = None }

type refusal = Wrong of string | Unable of string

(* -- For the Keeper. -- *)

type block = Text of string list | Image of string

let rec blocks = function
  | [] -> []
  | Part.Picture { png; _ } :: more -> Image png :: blocks more
  | Left_out _ :: more -> with_lines [ "(There was no room for this picture in the answer.)" ] (blocks more)
  | (Same _ | Untaken _) :: more -> blocks more
  | Lines lines :: more -> with_lines lines (blocks more)

and with_lines lines blocks = match lines, blocks with
  | [], blocks -> blocks
  | lines, Text others :: more -> Text (lines @ others) :: more
  | lines, ([] | Image _ :: _) -> Text lines :: blocks

(* It looked at these, and hands none of them over with its reply. *)
let for_the_keeper = { S.audience = Some [ S.Assistant ]; priority = None }

let content = function
  | Text lines -> S.TextContent { type_ = "text"; text = String.concat "\n" lines; annotations = None }
  | Image png ->
    S.ImageContent { type_ = "image"; data = Base64.encode_string png; mime_type = "image/png";
                     annotations = Some for_the_keeper }

(* -- For whoever looks at the call afterwards. -- *)

let milliseconds seconds : Yojson.Safe.t = `Int (Float.to_int (Float.round (seconds *. 1000.)))

let region { View.x; y; width; height } : Yojson.Safe.t =
  `Assoc [ "x", `Int x; "y", `Int y; "width", `Int width; "height", `Int height ]

let shown_in (window : window) : (string * Yojson.Safe.t) list =
  [ "title", `String window.title; "app", `String window.app ]

let outcome : Aim.outcome -> string * Yojson.Safe.t = function
  | Landed { at; on; window = _ } ->
    "landed", `Assoc ([ "x", `Float at.x; "y", `Float at.y ]
                      @ Option.fold on ~none:[] ~some:(fun told -> [ "element", `String (Words.called told) ]))
  | Goes_on_in window -> "goes_on_in", `Assoc (shown_in window)
  | Part_opened -> "part_opened", `Bool true
  | Rests_after seconds -> "rests_after_ms", milliseconds seconds

let doubt (doubt : Doubt.t) : Yojson.Safe.t =
  let kind, more = match doubt with
    | Unheard_in_the_back -> "unheard_in_the_back", []
    | Unanswered -> "unanswered", []
    | Unheard_by_its_page -> "unheard_by_its_page", []
    | Caret_unsaid -> "caret_unsaid", []
    | Insertion_unsaid -> "insertion_unsaid", []
    | Value_unsaid -> "value_unsaid", []
    | Value_hidden -> "value_hidden", []
    | Hidden_empty -> "hidden_empty", []
    | Holds now -> "holds", [ "text", `String (Words.cut_at Words.longest_name now) ]
    | Open_before -> "open_before", []
    | File_unsaid -> "file_unsaid", []
    | At_rest -> "at_rest", []
    | Moves { after; where } -> "moves", [ "after_ms", milliseconds after; "region", region where ]
    | Old_picture -> "old_picture", [] in
  `Assoc (("kind", `String kind) :: more)

let record (record : Run.record) : Yojson.Safe.t =
  `Assoc ([ "index", `Int record.index; "kind", `String record.kind ]
          @ Option.fold record.doubt ~none:[] ~some:(fun it -> [ "doubt", doubt it ])
          @ Option.fold record.outcome ~none:[] ~some:(fun it -> [ outcome it ]))

(* A picture bears the marks of the presses that led to it: those since the picture before. After a press that changes
   nothing the same picture is not sent again, so the one that is there bears its mark, too. *)
let pictures parts completed =
  let of_window window ?step more : Yojson.Safe.t =
    `Assoc (Option.fold step ~none:[] ~some:(fun step -> [ "index", `Int step ]) @ shown_in window @ more) in
  let missing why = "missing", `String why in
  let rec shows_until step = function
    | Part.Lines _ :: more -> shows_until step more
    | Same { step; _ } :: more -> shows_until step more
    | (Picture _ | Left_out _ | Untaken _) :: _ | [] -> Option.value step ~default:max_int in
  let rec from before = function
    | [] -> []
    | Part.Lines _ :: more -> from before more
    | Same { window; step; _ } :: more -> of_window window ?step [ missing "same" ] :: from before more
    | Untaken { window; screen; why } :: more ->
      let screen = match screen with
        | Awake -> []
        | Asleep -> [ "screen", `String "asleep" ]
        | Locked -> [ "screen", `String "locked" ] in
      of_window window ([ missing "untaken"; "why", `String why ] @ screen) :: from before more
    | (Picture { region = shown; step; window; _ } | Left_out { region = shown; step; window; _ }) as part :: more ->
      let until = shows_until step more in
      let led_here (record : Run.record) =
        record.index > before && record.index < until
        && match record.outcome with
        | Some (Landed landing) -> landing.window = window.number && View.contains shown landing.at
        | Some (Goes_on_in _ | Part_opened | Rests_after _) | None -> false in
      let presses = List.filter_map (fun (record : Run.record) ->
          if led_here record then Some (`Int record.index) else None) completed in
      let no_room = match part with
        | Left_out _ -> [ missing "no_room" ]
        | Lines _ | Picture _ | Same _ | Untaken _ -> [] in
      of_window window ?step ([ "region", region shown; "clicks", `List presses ] @ no_room) :: from until more in
  from (-1) parts

let structured { Run.parts; completed; stop } : Yojson.Safe.t option =
  let failure { Run.at; kind; why } = `Assoc [ "index", `Int at; "kind", `String kind; "message", `String why ] in
  match completed, pictures parts completed, stop with
  | [], [], None -> None
  | completed, pictures, stop ->
    Some (`Assoc ([ "completed", `List (List.map record completed); "pictures", `List pictures ]
                  @ Option.fold stop ~none:[] ~some:(fun stop -> [ "failure", failure stop ])))

(* -- The result of the call. -- *)

let told (answer : t) : S.tool_result =
  { content = List.map content (blocks answer.parts); is_error = Some false; _meta = None;
    structured_content = structured answer }

(* The last picture shows how it ended, so the first ones go when there are too many. *)
let rec without_the_first = function
  | [] -> None
  | Part.Picture picture :: more -> Some (Part.Left_out picture :: more)
  | ((Lines _ | Left_out _ | Same _ | Untaken _) as part) :: more ->
    Option.map (fun more -> part :: more) (without_the_first more)

let refused class_ why =
  Lane_worker_reply.text ~is_error:true why
    ~meta:(Lane_addon_tool_result.of_failure class_ Tool_result.Proven_pre_effect)

let result ?id ~max_reply_bytes = function
  | Error (Wrong why) -> refused Tool_result.Workflow_rejection (why ^ ".")
  | Error (Unable why) -> refused Tool_result.Dependency_unavailable why
  | Ok answer ->
    let rec that_fits (answer : t) =
      let result = told answer in
      if Lane_worker_reply.bytes ?id result <= max_reply_bytes then result
      else match without_the_first answer.parts with
        | Some parts -> that_fits { answer with parts }
        | None -> result in
    that_fits answer
