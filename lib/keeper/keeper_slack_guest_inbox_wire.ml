let ( let* ) = Result.bind

module Line = Keeper_slack_guest_inbox_line
open Line
module Conversation = Keeper_slack_guest_conversation

let cause_to_string : Before_answer_cause.t -> string = function
  | Before_answer_cause.Account_busy -> "account_busy"
  | Before_answer_cause.Zone_uncertain -> "zone_uncertain"
  | Before_answer_cause.Exit_without_state -> "exit_without_state"
;;

let cause_of_string : string -> Before_answer_cause.t option = function
  | "account_busy" -> Some Before_answer_cause.Account_busy
  | "zone_uncertain" -> Some Before_answer_cause.Zone_uncertain
  | "exit_without_state" -> Some Before_answer_cause.Exit_without_state
  | (_ : string) -> None
;;

let failed_reason_to_string = function
  | Executor Executor_failure.Refused_on_recheck -> "refused_on_recheck"
  | Executor Executor_failure.Runtime_refused -> "runtime_refused"
  | Executor Executor_failure.Walk_failed -> "walk_failed"
  | Executor Executor_failure.Size_refused -> "size_refused"
  | Executor Executor_failure.Send_not_applied -> "send_not_applied"
  | Executor Executor_failure.Send_failed -> "send_failed"
  | Executor Executor_failure.Exit_after_answering -> "exit_after_answering"
  | Executor Executor_failure.Executor_raised -> "executor_raised"
  | After_acting Before_answer_cause.Account_busy -> "account_busy_after_acting"
  | After_acting Before_answer_cause.Zone_uncertain -> "zone_uncertain_after_acting"
  | After_acting Before_answer_cause.Exit_without_state -> "exit_without_state_after_acting"
  | Restart_after_acting -> "restart_after_acting"
  | Restart_while_answering -> "restart_while_answering"
;;

let failed_reason_of_string = function
  | "refused_on_recheck" -> Some (Executor Executor_failure.Refused_on_recheck)
  | "runtime_refused" -> Some (Executor Executor_failure.Runtime_refused)
  | "walk_failed" -> Some (Executor Executor_failure.Walk_failed)
  | "size_refused" -> Some (Executor Executor_failure.Size_refused)
  | "send_not_applied" -> Some (Executor Executor_failure.Send_not_applied)
  | "send_failed" -> Some (Executor Executor_failure.Send_failed)
  | "exit_after_answering" -> Some (Executor Executor_failure.Exit_after_answering)
  | "executor_raised" -> Some (Executor Executor_failure.Executor_raised)
  | "account_busy_after_acting" -> Some (After_acting Before_answer_cause.Account_busy)
  | "zone_uncertain_after_acting" -> Some (After_acting Before_answer_cause.Zone_uncertain)
  | "exit_without_state_after_acting" -> Some (After_acting Before_answer_cause.Exit_without_state)
  | "restart_after_acting" -> Some Restart_after_acting
  | "restart_while_answering" -> Some Restart_while_answering
  | (_ : string) -> None
;;

let kind_of_string = function
  | "received" -> Some Received_kind
  | "claimed" -> Some Claimed_kind
  | "released" -> Some Released_kind
  | "acting" -> Some Acting_kind
  | "answering" -> Some Answering_kind
  | "answered" -> Some Answered_kind
  | "failed" -> Some Failed_kind
  | (_ : string) -> None
;;

(* The app that received the message: always the Keeper's own, named by the
   conversation's engine. *)
let app_to_yojson ~engine_name : Yojson.Safe.t =
  `Assoc [ "kind", `String "keeper_app"; "keeper_name", `String engine_name ]
;;

let thread_to_yojson : Conversation.thread -> Yojson.Safe.t = function
  | Conversation.Thread root_ts -> `Assoc [ "kind", `String "thread"; "root_ts", `String root_ts ]
  | Conversation.Direct_message -> `Assoc [ "kind", `String "direct_message" ]
;;

let conversation_to_yojson (key : Conversation.key) : Yojson.Safe.t =
  `Assoc
    [ "engine_name", `String key.engine_name
    ; "team_id", `String key.team_id
    ; "channel_id", `String key.channel_id
    ; "thread", thread_to_yojson key.thread
    ]
;;

let received_to_yojson (r : received) =
  [ "event_id", `String (Event_id.to_string r.event_id)
  ; "app", app_to_yojson ~engine_name:r.conversation.engine_name
  ; "conversation", conversation_to_yojson r.conversation
  ; ( "sender"
    , `Assoc
        [ "team_id", `String (Authz_types.Slack_team_id.to_string r.conversation.sender.team)
        ; "user_id", `String (Authz_types.Slack_user_id.to_string r.conversation.sender.user)
        ] )
  ; "grant_id", `String (Authz_types.Slack_guest_grant_id.to_string r.grant_id)
  ; "text", `String r.text
  ; "ts", `String (Ts.to_string r.ts)
  ]
  @ (match r.dm_thread with
     | None -> []
     | Some (Direct_reply root) -> [ "dm_thread_ts", `String (Ts.to_string root) ]
     | Some (Messages_tab root) -> [ "messages_thread_ts", `String (Ts.to_string root) ])
;;

let members line =
  let id = "event_id", `String (Event_id.to_string (event_id line)) in
  match line with
  | Received received -> received_to_yojson received
  | Claimed { run_id; event_id = _ } -> [ id; "run_id", `String (Run_id.to_string run_id) ]
  | Released { reason; event_id = _ } ->
    [ id; "reason", `String (cause_to_string reason) ]
  | Acting { event_id = _ } -> [ id ]
  | Answering { text; event_id = _ } -> [ id; "text", `String text ]
  | Answered { reply_ts; event_id = _ } -> [ id; "reply_ts", `String (Ts.to_string reply_ts) ]
  | Failed { reason; event_id = _ } -> [ id; "reason", `String (failed_reason_to_string reason) ]
;;

let to_yojson line : Yojson.Safe.t =
  `Assoc (("kind", `String (kind_to_string (kind line))) :: members line)
;;

let to_row line = Yojson.Safe.to_string (to_yojson line) ^ "\n"

type decode_error =
  | Not_json of string
  | Not_a_line
  | Unknown_kind of string
  | Bad_shape of kind
  | Invalid_value of
      { kind : kind
      ; field : string
      ; detail : string
      }

let decode_error_to_string = function
  | Not_json detail -> "not JSON: " ^ detail
  | Not_a_line -> "not an object whose first member is a string kind"
  | Unknown_kind word -> Printf.sprintf "unknown kind %S" word
  | Bad_shape kind ->
    Printf.sprintf "the members of a %s row are not exactly its own, in order" (kind_to_string kind)
  | Invalid_value { kind; field; detail } ->
    Printf.sprintf "%s row: %s: %s" (kind_to_string kind) field detail
;;

(* The app must be the conversation's Keeper's own. *)
let decode_app ~kind ~(conversation : Conversation.key) (json : Yojson.Safe.t) =
  let invalid detail = Error (Invalid_value { kind; field = "app"; detail }) in
  match json with
  | `Assoc [ ("kind", `String "keeper_app"); ("keeper_name", `String name) ] ->
    if String.equal name conversation.engine_name then Ok ()
    else invalid ("the app of " ^ name ^ " is not the conversation Keeper's own")
  | `Assoc (_ : (string * Yojson.Safe.t) list)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    invalid "not {kind: keeper_app, keeper_name}"
;;

(* The row's [conversation] member names the place, and its [sender]
   member the guest; the key is both. *)
let decode_conversation ~kind ~sender (json : Yojson.Safe.t) =
  let invalid detail = Error (Invalid_value { kind; field = "conversation"; detail }) in
  let build ~engine_name ~team_id ~channel_id thread =
    Conversation.key ~engine_name ~team_id ~channel_id ~thread ~sender
    |> Result.map_error (fun error -> Invalid_value
         { kind; field = "conversation"; detail = Conversation.key_error_to_string error })
  in
  match json with
  | `Assoc
      [ ("engine_name", `String engine_name)
      ; ("team_id", `String team_id)
      ; ("channel_id", `String channel_id)
      ; ("thread", thread)
      ] ->
    (match thread with
     | `Assoc [ ("kind", `String "thread"); ("root_ts", `String root_ts) ] ->
       build ~engine_name ~team_id ~channel_id (Conversation.Thread root_ts)
     | `Assoc [ ("kind", `String "direct_message") ] ->
       build ~engine_name ~team_id ~channel_id Conversation.Direct_message
     | `Assoc (_ : (string * Yojson.Safe.t) list)
     | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
       invalid "thread is not {kind: thread, root_ts} or {kind: direct_message}")
  | `Assoc (_ : (string * Yojson.Safe.t) list)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    invalid "not an object of engine_name, team_id, channel_id, thread"
;;

(* [parse] is an id or [ts] parser; its error names the field. *)
let decode_field ~kind ~field parse value =
  parse value |> Result.map_error (fun detail -> Invalid_value { kind; field; detail })
;;

let decode_authz_id ~kind ~field of_string value =
  of_string value
  |> Result.map_error (fun error ->
    Invalid_value { kind; field; detail = Authz_id.error_to_string error })
;;

let decode_received members =
  let kind = Received_kind in
  match members with
  | ("event_id", `String event_id)
    :: ("app", app)
    :: ("conversation", conversation)
    :: ("sender", `Assoc [ ("team_id", `String team_id); ("user_id", `String user_id) ])
    :: ("grant_id", `String grant_id)
    :: ("text", `String text)
    :: ("ts", `String ts)
    :: rest ->
    let* event_id = decode_field ~kind ~field:"event_id" Event_id.of_string event_id in
    let* team_id =
      decode_authz_id ~kind ~field:"sender.team_id" Authz_types.Slack_team_id.of_string team_id
    in
    let* user_id =
      decode_authz_id ~kind ~field:"sender.user_id" Authz_types.Slack_user_id.of_string user_id
    in
    let* conversation =
      decode_conversation ~kind ~sender:{ Conversation.team = team_id; user = user_id } conversation
    in
    let* () = decode_app ~kind ~conversation app in
    let* grant_id =
      decode_authz_id
        ~kind
        ~field:"grant_id"
        Authz_types.Slack_guest_grant_id.of_string
        grant_id
    in
    let* ts = decode_field ~kind ~field:"ts" Ts.of_string ts in
    let* dm_thread =
      match conversation.thread, rest with
      | _, [] -> Ok None
      | Conversation.Direct_message, [ ("dm_thread_ts", `String root) ] ->
        let* root = decode_field ~kind ~field:"dm_thread_ts" Ts.of_string root in
        Ok (Some (Direct_reply root))
      | Conversation.Direct_message, [ ("messages_thread_ts", `String root) ] ->
        let* root = decode_field ~kind ~field:"messages_thread_ts" Ts.of_string root in
        Ok (Some (Messages_tab root))
      | (Conversation.Thread _ | Conversation.Direct_message), _ -> Error (Bad_shape kind)
    in
    Ok (Received { event_id; conversation; grant_id; text; ts; dm_thread })
  | (_ : (string * Yojson.Safe.t) list) -> Error (Bad_shape kind)
;;

let decode_reason ~kind of_string word =
  match of_string word with
  | Some reason -> Ok reason
  | None -> Error (Invalid_value { kind; field = "reason"; detail = Printf.sprintf "unknown reason %S" word })
;;

(* Every kind but [received]: an event id and at most one more member. *)
let decode_mark kind members =
  let event_id raw = decode_field ~kind ~field:"event_id" Event_id.of_string raw in
  match kind, members with
  | Received_kind, (_ : (string * Yojson.Safe.t) list) -> decode_received members
  | Claimed_kind, [ ("event_id", `String id); ("run_id", `String run_id) ] ->
    let* event_id = event_id id in
    let* run_id = decode_field ~kind ~field:"run_id" Run_id.of_string run_id in
    Ok (Claimed { event_id; run_id })
  | Released_kind, [ ("event_id", `String id); ("reason", `String reason) ] ->
    let* event_id = event_id id in
    let* reason = decode_reason ~kind cause_of_string reason in
    Ok (Released { event_id; reason })
  | Acting_kind, [ ("event_id", `String id) ] ->
    let* event_id = event_id id in
    Ok (Acting { event_id })
  | Answering_kind, [ ("event_id", `String id); ("text", `String text) ] ->
    let* event_id = event_id id in
    Ok (Answering { event_id; text })
  | Answered_kind, [ ("event_id", `String id); ("reply_ts", `String reply_ts) ] ->
    let* event_id = event_id id in
    let* reply_ts = decode_field ~kind ~field:"reply_ts" Ts.of_string reply_ts in
    Ok (Answered { event_id; reply_ts })
  | Failed_kind, [ ("event_id", `String id); ("reason", `String reason) ] ->
    let* event_id = event_id id in
    let* reason = decode_reason ~kind failed_reason_of_string reason in
    Ok (Failed { event_id; reason })
  | ( ( Claimed_kind | Released_kind | Acting_kind | Answering_kind | Answered_kind
      | Failed_kind )
    , (_ : (string * Yojson.Safe.t) list) ) ->
    Error (Bad_shape kind)
;;

let of_row row =
  match Yojson.Safe.from_string row with
  | exception Yojson.Json_error detail -> Error (Not_json detail)
  | `Assoc (("kind", `String word) :: members) ->
    (match kind_of_string word with
     | Some kind -> decode_mark kind members
     | None -> Error (Unknown_kind word))
  | `Assoc (_ : (string * Yojson.Safe.t) list)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    Error Not_a_line
;;
