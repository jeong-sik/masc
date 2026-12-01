type family =
  | Text_message
  | Reasoning_span
  | Reasoning_message
  | Tool_call

type item = { family : family; id : string }

type rule =
  | Not_a_frame
  | Unknown_type of string
  | Missing_id
  | Starts_with_another_event
  | Run_started_while_active
  | Opened_while_open of item
  | Opened_again of item
  | Not_open of item
  | Open_at_run_finished of item list
  | After_run_finished
  | After_run_error
  | Ends_with_run_open

type violation = { index : int; rule : rule }

(* What one frame does to the order, read from its type and id. *)
type step =
  | Start_run
  | Finish_run
  | Fail_run
  | Open of item
  | Extend of item
  | Close of item
  | Other  (** CUSTOM: belongs to the active run, opens nothing *)

type run =
  | Before_first
  | Active
  | Finished
  | Errored

type state = { run : run; open_items : item list; opened : item list }

let ( let* ) = Result.bind

let string_field name fields =
  match List.assoc_opt name fields with
  | Some (`String value) -> Some value
  | Some _ | None -> None

let step_of_frame frame =
  match frame with
  | `Assoc fields ->
    let item family id_field make =
      match string_field id_field fields with
      | Some id -> Ok (make { family; id })
      | None -> Error Missing_id
    in
    (match string_field "type" fields with
     | None -> Error Not_a_frame
     | Some "RUN_STARTED" -> Ok Start_run
     | Some "RUN_FINISHED" -> Ok Finish_run
     | Some "RUN_ERROR" -> Ok Fail_run
     | Some "CUSTOM" | Some "MESSAGES_SNAPSHOT" -> Ok Other
     | Some "TEXT_MESSAGE_START" -> item Text_message "messageId" (fun i -> Open i)
     | Some "TEXT_MESSAGE_CONTENT" -> item Text_message "messageId" (fun i -> Extend i)
     | Some "TEXT_MESSAGE_END" -> item Text_message "messageId" (fun i -> Close i)
     | Some "REASONING_START" -> item Reasoning_span "messageId" (fun i -> Open i)
     | Some "REASONING_END" -> item Reasoning_span "messageId" (fun i -> Close i)
     | Some "REASONING_MESSAGE_START" -> item Reasoning_message "messageId" (fun i -> Open i)
     | Some "REASONING_MESSAGE_CONTENT" ->
       item Reasoning_message "messageId" (fun i -> Extend i)
     | Some "REASONING_MESSAGE_END" -> item Reasoning_message "messageId" (fun i -> Close i)
     | Some "TOOL_CALL_START" -> item Tool_call "toolCallId" (fun i -> Open i)
     | Some "TOOL_CALL_ARGS" -> item Tool_call "toolCallId" (fun i -> Extend i)
     | Some "TOOL_CALL_END" -> item Tool_call "toolCallId" (fun i -> Close i)
     | Some other -> Error (Unknown_type other))
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> Error Not_a_frame

let equal_family a b =
  match a, b with
  | Text_message, Text_message
  | Reasoning_span, Reasoning_span
  | Reasoning_message, Reasoning_message
  | Tool_call, Tool_call -> true
  | (Text_message | Reasoning_span | Reasoning_message | Tool_call), _ -> false

let equal_item a b = equal_family a.family b.family && String.equal a.id b.id
let mem item items = List.exists (equal_item item) items

(* The state after one frame, or the rule it breaks. *)
let apply state step =
  match state.run, step with
  | (Before_first | Finished | Errored), Start_run -> Ok { state with run = Active; open_items = [] }
  | Before_first, Fail_run ->
    (* lifecycle.md admits RUN_ERROR first: a run that failed before it
       began. *)
    Ok { state with run = Errored }
  | Before_first, (Finish_run | Open _ | Extend _ | Close _ | Other) ->
    Error Starts_with_another_event
  | Active, Start_run -> Error Run_started_while_active
  | Active, Finish_run ->
    (match state.open_items with
     | [] -> Ok { state with run = Finished }
     | open_items -> Error (Open_at_run_finished (List.rev open_items)))
  | Active, Fail_run | Finished, Fail_run ->
    (* A failed run may leave items open (lifecycle.md asks closure only of
       RUN_FINISHED); they end with it. *)
    Ok { state with run = Errored; open_items = [] }
  | Active, Open item ->
    if mem item state.open_items then Error (Opened_while_open item)
    else if mem item state.opened then Error (Opened_again item)
    else Ok { state with open_items = item :: state.open_items; opened = item :: state.opened }
  | Active, Extend item ->
    if mem item state.open_items then Ok state else Error (Not_open item)
  | Active, Close item ->
    if mem item state.open_items then
      Ok { state with open_items = List.filter (fun i -> not (equal_item item i)) state.open_items }
    else Error (Not_open item)
  | Active, Other -> Ok state
  | Finished, (Finish_run | Open _ | Extend _ | Close _ | Other) -> Error After_run_finished
  | Errored, (Finish_run | Fail_run | Open _ | Extend _ | Close _ | Other) -> Error After_run_error

let check frames =
  let rec go index state = function
    | [] ->
      (match state.run with
       | Active | Before_first -> Error { index; rule = Ends_with_run_open }
       | Finished | Errored -> Ok ())
    | frame :: rest ->
      let applied =
        let* step = step_of_frame frame in
        apply state step
      in
      (match applied with
       | Ok state -> go (index + 1) state rest
       | Error rule -> Error { index; rule })
  in
  go 0 { run = Before_first; open_items = []; opened = [] } frames

let family_name = function
  | Text_message -> "message"
  | Reasoning_span -> "reasoning span"
  | Reasoning_message -> "reasoning message"
  | Tool_call -> "tool call"

let item_name { family; id } = Printf.sprintf "%s %s" (family_name family) id

let rule_to_string = function
  | Not_a_frame -> "not a frame: no string type"
  | Unknown_type kind -> "a type the order rules do not cover: " ^ kind
  | Missing_id -> "an item frame without its id"
  | Starts_with_another_event -> "the stream does not begin with RUN_STARTED or RUN_ERROR"
  | Run_started_while_active -> "RUN_STARTED while a run is active"
  | Opened_while_open item -> "opens " ^ item_name item ^ ", which is open"
  | Opened_again item -> "opens " ^ item_name item ^ " a second time in this stream"
  | Not_open item -> "content or end for " ^ item_name item ^ ", which is not open"
  | Open_at_run_finished items ->
    "RUN_FINISHED with items open: " ^ String.concat ", " (List.map item_name items)
  | After_run_finished -> "an event after RUN_FINISHED other than RUN_STARTED or RUN_ERROR"
  | After_run_error -> "an event after RUN_ERROR other than RUN_STARTED"
  | Ends_with_run_open -> "the response ends with its run open"

(* SSE (WHATWG "server-sent events"): events end at a blank line, a field is
   "name: value" with one optional space, and a line starting with ':' is a
   comment. *)
let frames_of_sse text =
  let lines = String.split_on_char '\n' text in
  let strip_cr line =
    let n = String.length line in
    if n > 0 && Char.equal line.[n - 1] '\r' then String.sub line 0 (n - 1) else line
  in
  let field line =
    match String.index_opt line ':' with
    | None -> line, ""
    | Some i ->
      let value = String.sub line (i + 1) (String.length line - i - 1) in
      let value =
        if String.length value > 0 && Char.equal value.[0] ' ' then
          String.sub value 1 (String.length value - 1)
        else value
      in
      String.sub line 0 i, value
  in
  let flush (id, data) acc =
    match List.rev data with
    | [] -> Ok acc
    | data ->
      let text = String.concat "\n" data in
      (match Yojson.Safe.from_string text with
       | json -> Ok ((id, json) :: acc)
       | exception Yojson.Json_error detail ->
         Error
           (Printf.sprintf "event %s: data is not JSON: %s"
              (Option.value id ~default:"(no id)") detail))
  in
  let rec go event acc = function
    (* The final split segment represents EOF, not a newline-terminated
       line. Pending data must be discarded even if that segment is empty. *)
    | [] | [_] -> Ok (List.rev acc)
    | line :: rest ->
      let line = strip_cr line in
      if String.equal line "" then
        let* acc = flush event acc in
        go (None, []) acc rest
      else if Char.equal line.[0] ':' then go event acc rest
      else
        let id, data = event in
        (match field line with
         | "id", value -> go (Some value, data) acc rest
         | "data", value -> go (id, value :: data) acc rest
         | _, _ -> go event acc rest)
  in
  go (None, []) [] lines
