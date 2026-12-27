(* See runtime_codex_tool_messages.mli for module rationale. *)

open Runtime_codex_error.Shared_json
open Result.Syntax

(* {1 Reading a call} *)

type request =
  { id : Yojson.Safe.t
  ; call_id : string
  ; tool : Runtime_codex_turn.dynamic_tool
  ; arguments : Yojson.Safe.t
  }

let read_request (turn : Runtime_codex_notification.turn) ~tools ~id params =
  let stage = "item/tool/call" in
  let refuse detail = Runtime_codex_error.protocol_error stage detail in
  let* fields = assoc_at stage params in
  let* thread_id = required_string stage "threadId" fields in
  let* turn_id = required_string stage "turnId" fields in
  let* call_id = required_string stage "callId" fields in
  let* tool_name = required_string stage "tool" fields in
  let* arguments = required_member stage "arguments" fields in
  (* The call's [namespace] field is read by nothing here. What decides
     whether this host answers is the tool table: a name it does not hold is
     refused, and a name it holds is one it declared itself. The namespace could
     only ever repeat that answer, because this host declares one namespace and
     every call names it back. *)
  let named (tool : Runtime_codex_turn.dynamic_tool) = String.equal tool.name tool_name in
  match List.find_opt named tools with
  | None -> refuse (Printf.sprintf "unknown dynamic tool %S" tool_name)
  | Some _ when not (String.equal thread_id turn.thread_id && String.equal turn_id turn.turn_id)
    -> refuse "tool call identity does not match the active turn"
  | Some tool -> Ok { id; call_id; tool; arguments }
;;

(* {1 Answering it} *)

type answer =
  { success : bool
  ; content_items : Yojson.Safe.t list
  ; on_response_sent : (unit -> unit) option
  }

let answer_of_result (result : Runtime_codex_turn.dynamic_tool_result) =
  let success, content_items =
    match
      Runtime_official_client_tool.codex_content_items
        ~content:result.content
        ~content_blocks:result.content_blocks
    with
    | Ok items -> result.success, items
    | Error detail ->
      let input_text text = `Assoc [ "type", `String "inputText"; "text", `String text ] in
      ( false
      , [ input_text detail
        ; input_text (Llm_provider.Utf8_sanitize.sanitize result.content)
        ] )
  in
  let on_response_sent = Runtime_official_client_tool.response_observer Codex result in
  { success; content_items; on_response_sent }
;;

let response_json request answer : Yojson.Safe.t =
  `Assoc
    [ "id", request.id
    ; ( "result"
      , `Assoc
          [ "success", `Bool answer.success; "contentItems", `List answer.content_items ] )
    ]
;;

(* {1 What the server says of the turn} *)

type ending =
  | Goes_on
  | Ends of { http_status : int option }

let says fields key value =
  match List.assoc_opt key fields with
  | Some (`String said) -> String.equal said value
  | Some _ | None -> false
;;

(* Only the exact active terminal closes the dispatch of this turn. A foreign or
   malformed one stays the turn reader's to judge, and cannot cancel this
   Keeper's tools. *)
let ending_of_completed (turn : Runtime_codex_notification.turn) params =
  let stage = "turn/completed" in
  let turn_stage = "turn/completed.turn" in
  let* fields = assoc_at stage params in
  let* thread_id = required_string stage "threadId" fields in
  let* completed = required_member stage "turn" fields in
  let* completed = assoc_at turn_stage completed in
  let+ turn_id = required_string turn_stage "id" completed in
  if not (String.equal thread_id turn.thread_id && String.equal turn_id turn.turn_id)
  then Goes_on
  else (
    let http_status =
      match List.assoc_opt "error" completed with
      | Some (`Assoc error) when says completed "status" "failed" ->
        Runtime_codex_turn_failure.http_status error
      | Some _ | None -> None
    in
    Ends { http_status })
;;

let ending_of_error (turn : Runtime_codex_notification.turn) params =
  let stage = "error notification" in
  let* fields = assoc_at stage params in
  let+ will_retry = required_bool stage "willRetry" fields in
  if will_retry
  then Goes_on
  else (
    let http_status =
      match List.assoc_opt "error" fields with
      | Some (`Assoc error)
        when says fields "threadId" turn.thread_id && says fields "turnId" turn.turn_id ->
        (match List.assoc_opt "message" error with
         | Some (`String _) -> Runtime_codex_turn_failure.http_status error
         | Some _ | None -> None)
      | Some _ | None -> None
    in
    Ends { http_status })
;;

(* {1 The server's receipt of an answer} *)

type receipt =
  { tool_name : string
  ; arguments : Yojson.Safe.t
  ; content : Yojson.Safe.t
  }

let same_receipt left right =
  let same left right = Yojson.Safe.equal (Yojson.Safe.sort left) (Yojson.Safe.sort right) in
  String.equal left.tool_name right.tool_name
  && same left.arguments right.arguments
  && same left.content right.content
;;

(* The call an [item/completed] closes, and what the server says it took for the
   answer. There is no receipt in an item that did not succeed. Nothing here
   fails the turn, since its reader judges the same item: an item that is not
   such a call, or that gives a field twice, closes no call. *)
let closed_call (turn : Runtime_codex_notification.turn) params =
  let open Option.Syntax in
  let only key fields =
    match List.filter (fun (name, _) -> String.equal name key) fields with
    | [ (_, value) ] -> Some value
    | [] | _ :: _ -> None
  in
  let text key fields =
    match only key fields with
    | Some (`String value) -> Some value
    | Some _ | None -> None
  in
  let is key value fields = Option.equal String.equal (text key fields) (Some value) in
  let item fields =
    match only "item" fields with
    | Some (`Assoc item) when is "type" "dynamicToolCall" item -> Some item
    | Some _ | None -> None
  in
  let receipt item =
    let* tool_name = text "tool" item in
    let* arguments = only "arguments" item in
    let* content = only "contentItems" item in
    match only "success" item with
    | Some (`Bool true) when is "status" "completed" item ->
      Some { tool_name; arguments; content }
    | Some _ | None -> None
  in
  match params with
  | `Assoc fields when is "threadId" turn.thread_id fields && is "turnId" turn.turn_id fields
    ->
    let* item = item fields in
    let+ call_id = text "id" item in
    call_id, receipt item
  | _ -> None
;;
