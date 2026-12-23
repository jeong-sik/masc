open Keeper_chat_types
open Keeper_chat_store_paths
open Keeper_chat_store_redaction
open Keeper_chat_store_row_codec
open Keeper_chat_store_provenance_index
open Keeper_chat_store_transcript_index
open Keeper_chat_store_append_primitives
open Keeper_chat_store_turn_append
open Keeper_chat_store_append_once

type terminal_row =
  | Reply of string
  | Failed_request of
      { content : string
      ; failure_kind : Keeper_request_failure.Failure_kind.t option
      }

let scrub_request_failure_content redaction raw =
  raw
  |> Keeper_secret_redaction.redact_text redaction
  |> Keeper_request_failure.sanitize_person_text
;;

let append_terminal_message_once
      ~base_dir
      ~keeper_name
      ~delivery_key
      ~terminal
      ~route
      ?(tool_calls = [])
      ?blocks
      ?turn_ref
      ?reply_capture
      ?stream_lifecycle
      ()
  =
  let role, raw_content, failure_kind =
    match terminal with
    | Reply content -> Role.Assistant, content, None
    | Failed_request { content; failure_kind } ->
      Role.Request_failure, content, failure_kind
  in
  try
    ensure_dir_once ~base_dir;
    let redaction = redaction_for ~base_dir ~keeper_name in
    let content =
      match role with
      | Role.Request_failure -> scrub_request_failure_content redaction raw_content
      | Role.User | Role.Assistant | Role.System | Role.Tool ->
        Keeper_secret_redaction.redact_text redaction raw_content
    in
    let tool_calls = List.map (redact_tool_call redaction) tool_calls in
    let blocks = redact_blocks redaction blocks in
    let path = chat_path ~base_dir ~keeper_name in
    let ts = Time_compat.now () in
    let row_id = mint_message_id ~ts in
    let transcript_slot = Keeper_chat_delivery_identity.Terminal_result in
    let line =
      lazy
        (let { Row_route.surface; conversation_id } = Lazy.force route in
         encode_line
           ~role
           ~content
           ~ts
           ~message_id:row_id
           ?surface
           ?conversation_id
           ?blocks
           ?turn_ref
           ?reply_capture
           ?failure_kind
           ?stream_lifecycle
           ~provenance:
             { Keeper_chat_delivery_identity.delivery_key; transcript_slot }
           ())
    in
    let tool_lines =
      tool_call_append_lines ~ts ~route ~turn_ref ~delivery_key
        (tool_transcript_bindings tool_calls)
    in
    let assistant_line = { transcript_slot; row_id; line } in
    append_lines_once
      ~reject_partial_after_result:(tool_lines <> [])
      path
      ~delivery_key
      ~result_slot:transcript_slot
      (tool_lines @ [ assistant_line ])
    |> announce_if_appended ~base_dir ~keeper_name ~route
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
    Error
      (report_store_failure
         ~operation:Keeper_chat_store_operation.Append
         ~keeper_name
         ~what:"terminal append-once"
         exn)
;;

let append_assistant_message_once ~base_dir ~keeper_name ~delivery_key ~content
    ?surface ?conversation_id ?tool_calls ?blocks ?turn_ref ?reply_capture ?stream_lifecycle () =
  let open Result.Syntax in
  let* reply_capture =
    match reply_capture, turn_ref with
    | None, _ -> Ok None
    | Some (receipt : Keeper_reply_capture.t), Some row_turn
      when Ids.Turn_ref.equal receipt.turn_ref row_turn -> Ok (Some receipt.availability)
    | Some _, (Some _ | None) -> Error "reply capture does not match the assistant row's turn"
  in
  append_terminal_message_once ~base_dir ~keeper_name ~delivery_key
    ~terminal:(Reply content)
    ~route:(Lazy.from_val { Row_route.surface; conversation_id })
    ?tool_calls ?blocks ?turn_ref ?reply_capture ?stream_lifecycle ()
;;

(* The Keeper's account posted the reply, so it is an assistant row; the
   operator wrote it, so the row names the operator as its speaker the way the
   dashboard's own lines do. It has no turn: it answers nothing and opens
   nothing. *)
let append_operator_reply_once ~base_dir ~keeper_name ~operation_id ?operator ~content
    ~surface ?conversation_id ?blocks () =
  let delivery_key = Keeper_chat_delivery_identity.Operator_reply operation_id in
  let transcript_slot = Keeper_chat_delivery_identity.Terminal_result in
  let route = Lazy.from_val { Row_route.surface = Some surface; conversation_id } in
  try
    ensure_dir_once ~base_dir;
    let redaction = redaction_for ~base_dir ~keeper_name in
    let content = Keeper_secret_redaction.redact_text redaction content in
    let blocks = redact_blocks redaction blocks in
    let path = chat_path ~base_dir ~keeper_name in
    let ts = Time_compat.now () in
    let row_id = mint_message_id ~ts in
    let line =
      lazy
        (encode_line
           ~role:Role.Assistant
           ~content
           ~ts
           ~message_id:row_id
           ~surface
           ?conversation_id
           ?blocks
           ?dashboard_sender:operator
           ~speaker:{ speaker_id = None; speaker_name = None; speaker_authority = Owner }
           ~provenance:{ Keeper_chat_delivery_identity.delivery_key; transcript_slot }
           ())
    in
    append_lines_once path ~delivery_key ~result_slot:transcript_slot
      [ { transcript_slot; row_id; line } ]
    |> announce_if_appended ~base_dir ~keeper_name ~route
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
    Error
      (report_store_failure
         ~operation:Keeper_chat_store_operation.Append
         ~keeper_name
         ~what:"operator reply append-once"
         exn)
;;

let append_request_failure_once ~base_dir ~keeper_name ~delivery_key ~content
    ?failure_kind ?(route = Lazy.from_val Row_route.none) ?tool_calls ?blocks
    ?turn_ref ?stream_lifecycle () =
  append_terminal_message_once ~base_dir ~keeper_name ~delivery_key
    ~terminal:(Failed_request { content; failure_kind }) ~route ?tool_calls
    ?blocks ?turn_ref ?stream_lifecycle ()
;;

module Settled_failure = struct
  type t =
    { delivery_key : Keeper_chat_delivery_identity.delivery_key
    ; content : string
    ; failure_kind : Keeper_request_failure.Failure_kind.t option
    ; turn_ref : Ids.Turn_ref.t option
    ; route : Row_route.t Lazy.t
    ; tool_calls : tool_call list Lazy.t
    }
end

(* What one durable write adds. Each failure is settled against the transcript
   and against what the write already adds for the failures before it. *)
type settling =
  { failures : (Keeper_chat_delivery_identity.delivery_key * string) list
      (* The failure rows, each with the delivery it settles. *)
  ; executions : Ids.Execution_id.t list (* The executions of the tool rows. *)
  ; lines : string list (* Newest first. *)
  ; routes : Row_route.t Lazy.t list (* One for each failure row, newest first. *)
  }

let nothing_settled = { failures = []; executions = []; lines = []; routes = [] }

(* The calls that have no row yet, each with its execution. A second row of one
   execution would quarantine both of its deliveries. *)
let owed_tool_calls index settling (tool_calls : tool_call list) =
  let open Result.Syntax in
  let+ held =
    List.fold_left
      (fun held (call : tool_call) ->
         let* held = held in
         match call.execution_id with
         | None -> Ok held
         | Some execution_id ->
           let+ has_row = has_indexed_execution index execution_id in
           if has_row then execution_id :: held else held)
      (Ok settling.executions)
      tool_calls
  in
  Tool_dispatch_laws.rows_owed Ids.Execution_id.equal held
    (List.map (fun (call : tool_call) -> call, call.execution_id) tool_calls)
;;

let tool_calls_without_row_elsewhere ~base_dir ~keeper_name ~delivery_key
    (tool_calls : tool_call list) =
  let open Result.Syntax in
  if List.for_all (fun (call : tool_call) -> Option.is_none call.execution_id) tool_calls
  then Ok tool_calls
  else
    read_index ~base_dir ~keeper_name (fun index ->
      List.fold_right
        (fun (call : tool_call) kept ->
           let* kept = kept in
           match call.execution_id with
           | None -> Ok (call :: kept)
           | Some execution_id ->
             let+ elsewhere =
               has_indexed_execution_elsewhere index ~delivery_key execution_id
             in
             if elsewhere then kept else call :: kept)
        tool_calls (Ok []))
;;

let settle_failure ~redaction index settling
    { Settled_failure.delivery_key; content; failure_kind; turn_ref; route; tool_calls } =
  let open Result.Syntax in
  let earlier (key, _) = Keeper_chat_delivery_identity.delivery_key_equal key delivery_key in
  let* existing =
    match List.find_opt earlier settling.failures with
    | Some (_, row_id) -> Ok (Some row_id)
    | None -> find_indexed_settled_failure index ~delivery_key
  in
  match existing with
  | Some row_id -> Ok (settling, Already_present { row_id })
  | None ->
    let* owed = owed_tool_calls index settling (Lazy.force tool_calls) in
    let* numbered = free_tool_ordinals index ~delivery_key (List.map fst owed) in
    (* Each failure takes its own time, as the single append does: the history
       pages by [ts], so failures sharing one could fall on both sides of a
       page boundary. *)
    let ts = Time_compat.now () in
    let row_id = mint_message_id ~ts in
    let tool_lines =
      List.map
        (fun (call, ordinal) -> redact_tool_call redaction call, tool_transcript_slot ~ordinal call)
        numbered
      |> tool_call_append_lines ~ts ~route ~turn_ref ~delivery_key
      |> List.map (fun ({ line; _ } : append_once_line) -> Lazy.force line)
    in
    let { Row_route.surface; conversation_id } = Lazy.force route in
    let failure_line =
      encode_line
        ~role:Role.Request_failure
        ~content:(scrub_request_failure_content redaction content)
        ~ts
        ~message_id:row_id
        ?surface
        ?conversation_id
        ?turn_ref
        ?failure_kind
        ~provenance:
          { Keeper_chat_delivery_identity.delivery_key
          ; transcript_slot = Keeper_chat_delivery_identity.Settled_failure
          }
        ()
    in
    Ok
      ( { failures = (delivery_key, row_id) :: settling.failures
        ; executions = List.rev_append (List.map snd owed) settling.executions
        ; lines = failure_line :: List.rev_append tool_lines settling.lines
        ; routes = route :: settling.routes
        }
      , Appended { row_id } )
;;

(* The transcript is read and indexed once, under one lock, and every row that
   [settle_all] adds goes out in one durable write. *)
let append_settlements ~base_dir ~keeper_name settle_all =
  try
    ensure_dir_once ~base_dir;
    let redaction = redaction_for ~base_dir ~keeper_name in
    let path = chat_path ~base_dir ~keeper_name in
    let announce_settled = function
      | Error _ as error -> error
      | Ok (answer, appended_routes) ->
        List.iter
          (fun (route : Row_route.t Lazy.t) ->
             announce_appended ~base_dir ~keeper_name ?surface:(Lazy.force route).surface ())
          appended_routes;
        Ok answer
    in
    match
      update_indexed_transcript path (fun index ->
        match index with
        | Error detail -> None, Error detail
        | Ok index ->
          let settle settling failure =
            match settle_failure ~redaction index settling failure with
            | Ok (settling, answer) -> settling, Ok answer
            | Error detail -> settling, Error detail
          in
          let { lines; routes; _ }, answer = settle_all settle in
          let payload =
            match lines with
            | [] -> None
            | _ :: _ -> Some (String.concat "" (List.rev_map (fun line -> line ^ "\n") lines))
          in
          payload, Ok (answer, List.rev routes))
    with
    | Private_file_succeeded result -> announce_settled result
    | Private_file_succeeded_with_cleanup_failure { value = result; cleanup_failure } ->
      Log.Keeper.error
        "keeper_chat_store: failure settlement succeeded with descriptor settlement failure path=%s: %s"
        path
        (Fs_compat.private_jsonl_operation_failure_to_string cleanup_failure);
      announce_settled result
    | Private_file_failed error -> Error (Fs_compat.durable_append_error_to_string error)
    | Private_file_failed_with_cleanup_failure { error; cleanup_failure } ->
      Error
        (Printf.sprintf
           "%s; descriptor settlement failed: %s"
           (Fs_compat.durable_append_error_to_string error)
           (Fs_compat.private_jsonl_operation_failure_to_string cleanup_failure))
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
    Error
      (report_store_failure
         ~operation:Keeper_chat_store_operation.Append
         ~keeper_name
         ~what:"failure settlement"
         exn)
;;

let append_settled_failure_once ~base_dir ~keeper_name ~delivery_key ~content
    ?failure_kind ?turn_ref ~route ~tool_calls () =
  append_settlements ~base_dir ~keeper_name (fun settle ->
    settle nothing_settled
      { Settled_failure.delivery_key; content; failure_kind; turn_ref; route; tool_calls })
  |> Result.join
;;

let append_settled_failures_once ~base_dir ~keeper_name failures =
  match failures with
  | [] -> Ok []
  | _ :: _ ->
    append_settlements ~base_dir ~keeper_name (fun settle ->
      List.fold_left_map
        (fun settling (tag, failure) ->
           let settling, answer = settle settling failure in
           settling, (tag, answer))
        nothing_settled failures)
;;

(* Unit wrapper: existing callers keep the prior swallow-and-count behavior (the
   failure is already counted + logged inside the [_result] variant). New callers
   that must surface the failure call [append_assistant_message_result] directly. *)
let append_assistant_message ~base_dir ~keeper_name ~(content : string)
    ?tool_calls ?surface ?conversation_id ?audio ?blocks ?turn_ref
    ?stream_lifecycle () =
  ignore
    (append_assistant_message_result ~base_dir ~keeper_name ~content ?tool_calls
       ?surface ?conversation_id ?audio ?blocks ?turn_ref ?stream_lifecycle ()
      : (string, string) result)

let redact_user_input redaction ~content ~attachments =
  Keeper_secret_redaction.redact_text redaction content,
  List.map (redact_attachment redaction) attachments
;;

let project_user_input ~base_dir ~keeper_name ~content ~attachments =
  redact_user_input (redaction_for ~base_dir ~keeper_name) ~content ~attachments
;;

(* Inbound user line recorded at delivery time, before (and
   independent of) any turn. A single user line — the assistant reply,
   if one ever comes, is appended separately by the reply path. *)
let append_user_message ~base_dir ~keeper_name ~(content : string)
    ?(attachments = []) ?surface ?conversation_id ?external_message_id ?speaker
    ?(extra_mentions = []) () =
  try
    ensure_dir_once ~base_dir;
    let redaction = redaction_for ~base_dir ~keeper_name in
    let content, attachments = redact_user_input redaction ~content ~attachments in
    let persisted_attachments = List.map (persisted_attachment ~redaction ~base_dir) attachments in
    let path = chat_path ~base_dir ~keeper_name in
    let ts = Time_compat.now () in
    let line =
      encode_line ~role:Role.User ~content ~ts ?surface ?conversation_id
        ~attachments:persisted_attachments
        ?external_message_id ?speaker
        ~mentions:(user_line_mentions ~extra_mentions content) ()
    in
    append_chat_payload_durable path (line ^ "\n");
    announce_appended ~base_dir ~keeper_name ?surface ()
  with
  | Eio.Cancel.Cancelled _ as e -> raise e
  | exn ->
    ignore
      (report_store_failure
         ~operation:Keeper_chat_store_operation.Append
         ~keeper_name
         ~what:"user append"
         exn
        : string)

type mention_policy = Parse_mentions | Supplied_mentions | Passive_context

let accepted_user_row_id ~base_dir ~keeper_name ~delivery_key =
  delivered_row_id ~base_dir ~keeper_name
    { Keeper_chat_delivery_identity.delivery_key; transcript_slot = Accepted_user }
;;

let user_row ~base_dir ~keeper_name ~row_id =
  read_index ~base_dir ~keeper_name (fun index -> find_indexed_user_row index ~row_id)
;;

let delivery_name delivery_key =
  Yojson.Safe.to_string (Keeper_chat_delivery_identity.delivery_key_to_yojson delivery_key)
;;

let indexed_accepted_user_row index ~delivery_key =
  let open Result.Syntax in
  let provenance =
    { Keeper_chat_delivery_identity.delivery_key; transcript_slot = Accepted_user }
  in
  let* row_id = find_indexed_provenance index ~provenance in
  match row_id with
  | None -> Ok None
  | Some row_id ->
    let* row = find_indexed_user_row index ~row_id in
    (match row with
     | Some ({ delivery = Accepted_for key; _ } as row)
       when Keeper_chat_delivery_identity.delivery_key_equal key delivery_key ->
       Ok (Some (row_id, row))
     | Some { delivery = Accepted_for _ | No_accepted_delivery; _ } ->
       Error
         (Printf.sprintf "user row %s is not the accepted user row of %s" row_id
            (delivery_name delivery_key))
     | None ->
       Error
         (Printf.sprintf "the index names user row %s for %s and holds no such row" row_id
            (delivery_name delivery_key)))
;;

let accepted_user_row ~base_dir ~keeper_name ~delivery_key =
  read_index ~base_dir ~keeper_name (fun index ->
    indexed_accepted_user_row index ~delivery_key |> Result.map (Option.map snd))
;;

let user_text_sha256 ~base_dir ~keeper_name text =
  Agent_core_sha256.hex (Keeper_secret_redaction.redact_text (redaction_for ~base_dir ~keeper_name) text)
;;

let confirm_user_row ~base_dir ~keeper_name ~delivery_key ~expected_row_id =
  let decide contents =
    let open Result.Syntax in
    let result =
      let* rows = scan_transcript_rows ~first_line:1 contents in
      let index = empty_provenance_index () in
      let* () = add_scanned_provenances index rows.scanned in
      let* accepted = indexed_accepted_user_row index ~delivery_key in
      match accepted with
      | Some (id, _) when String.equal id expected_row_id -> Ok ()
      | Some _ -> Error "accepted connector row changed before confirmation"
      | None -> Error "accepted connector row disappeared before confirmation"
    in
    match result with
    | Ok () -> Fs_compat.Confirm_existing result
    | Error _ -> Fs_compat.Refuse_update result
  in
  try
    ensure_dir_once ~base_dir;
    let path = chat_path ~base_dir ~keeper_name in
    match Fs_compat.reconcile_private_file_durable_locked_result path decide with
    | Private_file_succeeded result
    | Private_file_succeeded_with_cleanup_failure { value = result; _ } -> result
    | Private_file_failed error
    | Private_file_failed_with_cleanup_failure { error; _ } ->
      Error (Fs_compat.durable_append_error_to_string error)
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | Sys_error detail -> Error detail
  | Unix.Unix_error (error, _, _) -> Error (Unix.error_message error)
;;

let confirm_user_append ~base_dir ~keeper_name ~delivery_key = function
  | Appended _ -> Ok ()
  | Already_present { row_id } ->
    confirm_user_row ~base_dir ~keeper_name ~delivery_key ~expected_row_id:row_id
;;

let append_user_message_once
      ~base_dir
      ~keeper_name
      ~delivery_key
      ~(content : string)
      ?(attachments = [])
      ?surface
      ?conversation_id
      ?external_message_id
      ?workspace_id
      ?sender_workspace_id
      ?dashboard_sender
      ?speaker
      ?(mention_policy = Parse_mentions)
      ?(disposition = Conversation)
      ?passive_quote
      ?(extra_mentions = [])
      ()
  =
  let quote_check =
    match disposition, passive_quote with
    | Fork_exchange, _ -> Error "a channel exchange requires a confirmed settlement"
    | Passive_row, Some _ -> Error "a passive row cannot carry a passive quote"
    | Reaction_row _, Some _ -> Error "a reaction row cannot carry a passive quote"
    | (Passive_row | Conversation), None -> Ok ()
    | Reaction_row reaction, None ->
      (match external_message_id with
       | None -> check_reaction reaction
       | Some _ -> Error "a reaction row has no message id of its own")
    | Conversation, Some quote -> check_passive_quote quote
  in
  match quote_check with
  | Error detail -> Error detail
  | Ok () ->
  try
    ensure_dir_once ~base_dir;
    let redaction = redaction_for ~base_dir ~keeper_name in
    let content, attachments = redact_user_input redaction ~content ~attachments in
    let persisted_attachments = List.map (persisted_attachment ~redaction ~base_dir) attachments in
    let path = chat_path ~base_dir ~keeper_name in
    let ts = Time_compat.now () in
    let row_id = mint_message_id ~ts in
    let provenance =
      { Keeper_chat_delivery_identity.delivery_key
      ; transcript_slot = Keeper_chat_delivery_identity.Accepted_user
      }
    in
    let line =
      encode_line
        ~role:Role.User
        ~content
        ~ts
        ~message_id:row_id
        ~attachments:persisted_attachments
        ?surface
        ?conversation_id
        ?external_message_id
        ?workspace_id
        ?sender_workspace_id
        ?dashboard_sender
        ?speaker
        ~mentions:(match disposition, mention_policy with
          | (Passive_row | Fork_exchange | Reaction_row _),
            (Parse_mentions | Supplied_mentions | Passive_context) -> []
          | Conversation, Passive_context -> []
          | Conversation, Supplied_mentions -> extra_mentions
          | Conversation, Parse_mentions -> user_line_mentions ~extra_mentions content)
        ~provenance
        ~disposition
        ?passive_quote
        ()
    in
    append_line_once path ~provenance ~row_id line
    |> announce_if_appended ~base_dir ~keeper_name ~route:(Lazy.from_val { Row_route.surface; conversation_id })
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
    Error
      (report_store_failure
         ~operation:Keeper_chat_store_operation.Append
         ~keeper_name
         ~what:"user append-once"
         exn)
;;
