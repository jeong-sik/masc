module Laws = Studio_arrangement_laws
module Pages = Music_studio_pages
module S = Mcp_protocol.Mcp_types

type code =
  | Conflict
  | Forbidden
  | Invalid
  | Missing
  | Unavailable
  | Named of string

let code_text = function
  | Conflict -> "conflict"
  | Forbidden -> "forbidden"
  | Invalid -> "invalid"
  | Missing -> "missing"
  | Unavailable -> "unavailable"
  | Named text -> text

let code_of_text = function
  | "conflict" -> Conflict
  | "forbidden" -> Forbidden
  | "invalid" -> Invalid
  | "missing" -> Missing
  | "unavailable" -> Unavailable
  | text -> Named text

type why = { code : code; message : string }

type heard =
  | Did of Pages.t
  | Did_not of why
  | Unsure of why
  | No_word of why

let did_not code message = Did_not { code; message }

let only_asked = function
  | Did _ | Did_not _ as heard -> heard
  | Unsure why | No_word why -> Did_not why

type port = To_the_operator | To_a_keeper
type t = S.tool_result

let text_content text = [ S.TextContent { type_ = "text"; text; annotations = None } ]

let envelope status result : Yojson.Safe.t = `Assoc [ "status", `String status; "result", result ]

let reply port ?failure (answer : Yojson.Safe.t) : t =
  match port with
  | To_the_operator ->
    { content = []; is_error = Some false; structured_content = Some answer; _meta = None }
  | To_a_keeper ->
    { content = text_content (Yojson.Safe.to_string answer); is_error = Some (Option.is_some failure);
      structured_content = Some answer; _meta = failure }

let failed port status effect_ why =
  let class_ = match why.code with
    | Unavailable -> Tool_result.Runtime_failure
    | Conflict | Forbidden | Invalid | Missing | Named _ -> Tool_result.Workflow_rejection in
  reply port ~failure:(Lane_addon_tool_result.of_failure class_ effect_)
    (envelope status (`Assoc [ "code", `String (code_text why.code); "message", `String why.message ]))

let done_ port shown = reply port (envelope "confirmed" (Pages.to_json shown))

(* The bytes that a row adds to a reply. A Keeper's reply holds it a second time,
   inside a JSON text. *)
let row_bytes port row =
  let once = Yojson.Safe.to_string row in
  match port with
  | To_the_operator -> String.length once
  | To_a_keeper ->
    let quotes = 2 in
    String.length once + String.length (Yojson.Safe.to_string (`String once)) - quotes

let comma_bytes = function To_the_operator -> 1 | To_a_keeper -> 2

let row_sizes port (window : Pages.window) =
  List.mapi (fun index row -> row_bytes port row + if index = 0 then 0 else comma_bytes port) window.rows

let room ?id ~max_reply_bytes port whole =
  max_reply_bytes - Lane_worker_reply.bytes ?id (done_ port (Pages.without_rows whole))

let as_much_as_fits ?id ~max_reply_bytes port whole =
  match Pages.windows whole with
  | [] -> whole
  | windows ->
    (match Laws.share (Int.max 0 (room ?id ~max_reply_bytes port whole)) (List.map (row_sizes port) windows) with
     | Some counts -> Pages.shorter counts whole
     | None -> whole)

let too_long =
  { code = Unavailable; message = "The answer does not fit one reply. Read the song before you ask for a change again." }

let too_long_to_read = { code = Invalid; message = "What was asked for does not fit one reply" }

(* [Done] is never said of these: {!Laws.told} says it only of what was done. *)
let not_done port (outcome : Laws.outcome) why = match outcome with
  | Nothing_happened -> failed port "failed_before_effect" Tool_result.Proven_pre_effect why
  | Nobody_knows | Done -> failed port "outcome_unknown" Tool_result.Effect_outcome_unknown why

let tell ?id ~max_reply_bytes port doing heard =
  let told said = Laws.told doing said true in
  match heard with
  | Did whole ->
    let answer = done_ port (as_much_as_fits ?id ~max_reply_bytes port whole) in
    (match Laws.told doing Laws.Said_done (Lane_worker_reply.bytes ?id answer <= max_reply_bytes) with
     | Laws.Done -> answer
     | Laws.Nothing_happened -> not_done port Laws.Nothing_happened too_long_to_read
     | Laws.Nobody_knows -> not_done port Laws.Nobody_knows too_long)
  | Did_not why -> not_done port (told Laws.Said_not_done) why
  | Unsure why -> not_done port (told Laws.Said_unsure) why
  | No_word why -> not_done port (told Laws.Said_nothing) why

let observed output : t =
  { content = []; is_error = Some false; structured_content = Some output; _meta = None }

let refused why : t =
  { content = text_content why; is_error = Some true; structured_content = None; _meta = None }

let a_keeper_can_read ~max_reply_bytes whole =
  let windows = Pages.windows whole in
  let room = room ~max_reply_bytes To_a_keeper whole in
  room >= 0
  && List.for_all (fun (window : Pages.window) -> window.offset = 0 && List.length window.rows = window.total) windows
  && Laws.carries room (List.map (fun (window : Pages.window) -> List.map (row_bytes To_a_keeper) window.rows) windows)
