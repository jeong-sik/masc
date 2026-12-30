module S = Mcp_protocol.Mcp_types

type t = Run.answer

let only parts = { Run.parts; completed = []; stop = None }

type refusal = Wrong of string | Unable of string

let no_room = "there was no room for this picture in the answer"

(* -- For the Keeper. -- *)

type block = Text of string list | Image of string

let rec blocks = function
  | [] -> []
  | Part.Picture { png; _ } :: more -> Image png :: blocks more
  | Left_out _ :: more -> with_lines [ Printf.sprintf "(%s.)" (String.capitalize_ascii no_room) ] (blocks more)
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

let place { Aim.at; on; window = _ } : Yojson.Safe.t =
  `Assoc ([ "x", `Float at.x; "y", `Float at.y ]
          @ Option.fold on ~none:[] ~some:(fun told -> [ "element", `String (Words.called told) ]))

let record { Run.index; kind; said; doubt; landing } : Yojson.Safe.t =
  `Assoc ([ "index", `Int index; "kind", `String kind; "said", `String said ]
          @ Option.fold doubt ~none:[] ~some:(fun doubt -> [ "doubt", `String doubt ])
          @ Option.fold landing ~none:[] ~some:(fun landing -> [ "landed", place landing ]))

let region { View.x; y; width; height } : Yojson.Safe.t =
  `Assoc [ "x", `Int x; "y", `Int y; "width", `Int width; "height", `Int height ]

(* A picture bears the marks of the presses that led to it: those since the picture before. *)
let pictures parts completed =
  let rec from before = function
    | [] -> []
    | Part.Lines _ :: more -> from before more
    | (Picture { region = shown; step; window; _ } | Left_out { region = shown; step; window; _ }) as part :: more ->
      let until = Option.value step ~default:max_int in
      let led_here { Run.index; landing; _ } =
        index > before && index < until
        && Option.fold landing ~none:false ~some:(fun (landing : Aim.landing) ->
            landing.window = window.number && View.contains shown landing.at) in
      let presses = List.filter_map (fun record ->
          if led_here record then Some (`Int record.Run.index) else None) completed in
      `Assoc (Option.fold step ~none:[] ~some:(fun step -> [ "index", `Int step ])
              @ [ "title", `String window.title; "app", `String window.app; "region", region shown;
                  "clicks", `List presses ]
              @ match part with Left_out _ -> [ "missing", `String no_room ] | Lines _ | Picture _ -> [])
      :: from until more in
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
  | ((Lines _ | Left_out _) as part) :: more -> Option.map (fun more -> part :: more) (without_the_first more)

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
