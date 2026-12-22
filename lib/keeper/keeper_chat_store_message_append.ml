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
  | Settled_failure of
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
    | Failed_request { content; failure_kind }
    | Settled_failure { content; failure_kind } ->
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
    let transcript_slot = match terminal with
      | Reply _ | Failed_request _ -> Keeper_chat_delivery_identity.Terminal_result
      | Settled_failure _ -> Keeper_chat_delivery_identity.Settled_failure
    in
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
      tool_call_append_lines ~ts ~route ~turn_ref ~delivery_key tool_calls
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

let append_settled_failure_once ~base_dir ~keeper_name ~delivery_key ~content
    ?failure_kind ?turn_ref ~route () =
  append_terminal_message_once ~base_dir ~keeper_name ~delivery_key
    ~terminal:(Settled_failure { content; failure_kind }) ~route ?turn_ref ()
;;

module Settled_failure = struct
  type t =
    { delivery_key : Keeper_chat_delivery_identity.delivery_key
    ; content : string
    ; failure_kind : Keeper_request_failure.Failure_kind.t option
    ; turn_ref : Ids.Turn_ref.t option
    ; route : Row_route.t Lazy.t
    }
end

(* The transcript is read and indexed once for every failure, under one lock;
   each failure is then checked against that index as
   [append_settled_failure_once] checks it, and the missing rows are appended
   in one durable write. A key this batch has already added answers with that
   row. *)
let append_settled_failures_once ~base_dir ~keeper_name failures =
  match failures with
  | [] -> Ok []
  | _ :: _ ->
    (try
       ensure_dir_once ~base_dir;
       let redaction = redaction_for ~base_dir ~keeper_name in
       let path = chat_path ~base_dir ~keeper_name in
       let transcript_slot = Keeper_chat_delivery_identity.Settled_failure in
       let candidates =
         List.map
           (fun (tag, { Settled_failure.delivery_key; content; failure_kind; turn_ref; route }) ->
              (* Each row takes its own time, as the single append does: the
                 history pages by [ts], so rows sharing one could fall on
                 both sides of a page boundary. *)
              let ts = Time_compat.now () in
              let content = scrub_request_failure_content redaction content in
              let row_id = mint_message_id ~ts in
              let line =
                lazy
                  (let { Row_route.surface; conversation_id } = Lazy.force route in
                   encode_line
                     ~role:Role.Request_failure
                     ~content
                     ~ts
                     ~message_id:row_id
                     ?surface
                     ?conversation_id
                     ?turn_ref
                     ?failure_kind
                     ~provenance:
                       { Keeper_chat_delivery_identity.delivery_key; transcript_slot }
                     ())
              in
              tag, delivery_key, route, ({ transcript_slot; row_id; line } : append_once_line))
           failures
       in
       let inspect index =
         let rec loop added results additions = function
           | [] -> List.rev results, List.rev additions
           | (tag, delivery_key, route, ({ row_id; _ } as candidate : append_once_line)) :: rest ->
             let earlier (key, _) = Keeper_chat_delivery_identity.delivery_key_equal key delivery_key in
             (match List.find_opt earlier added with
              | Some (_, row_id) ->
                loop added ((tag, Ok (Already_present { row_id })) :: results) additions rest
              | None ->
                (match find_indexed_settled_failure index ~delivery_key with
                 | Error detail -> loop added ((tag, Error detail) :: results) additions rest
                 | Ok (Some row_id) ->
                   loop added ((tag, Ok (Already_present { row_id })) :: results) additions rest
                 | Ok None ->
                   loop
                     ((delivery_key, row_id) :: added)
                     ((tag, Ok (Appended { row_id })) :: results)
                     ((candidate, route) :: additions)
                     rest))
         in
         loop [] [] [] candidates
       in
       let announce_settled = function
         | Error _ as error -> error
         | Ok (results, appended_routes) ->
           List.iter
             (fun (route : Row_route.t Lazy.t) ->
                announce_appended ~base_dir ~keeper_name ?surface:(Lazy.force route).surface ())
             appended_routes;
           Ok results
       in
       match
         update_indexed_transcript path (fun index ->
           match index with
           | Error detail -> None, Error detail
           | Ok index ->
             let results, additions = inspect index in
             let payload =
               additions
               |> List.map (fun ((candidate : append_once_line), _) -> Lazy.force candidate.line ^ "\n")
               |> String.concat ""
             in
             (if additions = [] then None else Some payload),
             Ok (results, List.map snd additions))
       with
       | Private_file_succeeded result -> announce_settled result
       | Private_file_succeeded_with_cleanup_failure { value = result; cleanup_failure } ->
         Log.Keeper.error
           "keeper_chat_store: settled failure batch succeeded with descriptor settlement failure path=%s: %s"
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
            ~what:"settled failure batch"
            exn))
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
  let provenance =
    { Keeper_chat_delivery_identity.delivery_key; transcript_slot = Accepted_user }
  in
  try
    ensure_dir_once ~base_dir;
    let path = chat_path ~base_dir ~keeper_name in
    match update_indexed_transcript path (fun index ->
        None, Result.bind index (fun index -> find_indexed_provenance index ~provenance)) with
    | Private_file_succeeded result -> result
    | Private_file_succeeded_with_cleanup_failure { cleanup_failure; _ } ->
      Error (Fs_compat.private_jsonl_operation_failure_to_string cleanup_failure)
    | Private_file_failed error
    | Private_file_failed_with_cleanup_failure { error; _ } ->
      Error (Fs_compat.durable_append_error_to_string error)
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | Sys_error detail -> Error detail
  | Unix.Unix_error (error, _, _) -> Error (Unix.error_message error)
;;

(* One read of the append-once index, under the transcript lock. *)
let read_index ~base_dir ~keeper_name find =
  try
    ensure_dir_once ~base_dir;
    let path = chat_path ~base_dir ~keeper_name in
    match update_indexed_transcript path (fun index -> None, Result.bind index find) with
    | Private_file_succeeded result -> result
    | Private_file_succeeded_with_cleanup_failure { cleanup_failure; _ } ->
      Error (Fs_compat.private_jsonl_operation_failure_to_string cleanup_failure)
    | Private_file_failed error
    | Private_file_failed_with_cleanup_failure { error; _ } ->
      Error (Fs_compat.durable_append_error_to_string error)
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | Sys_error detail -> Error detail
  | Unix.Unix_error (error, _, _) -> Error (Unix.error_message error)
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
  content_sha256 (Keeper_secret_redaction.redact_text (redaction_for ~base_dir ~keeper_name) text)
;;

let confirm_user_row ~base_dir ~keeper_name ~delivery_key ~expected_row_id =
  let decide contents =
    let open Result.Syntax in
    let result =
      let* rows = scan_transcript_rows ~first_line:1 contents in
      let index = empty_provenance_index () in
      let* () = add_scanned_provenances index rows.scanned in
      let* accepted = indexed_accepted_user_row index ~delivery_key in
      match accepted, expected_row_id with
      | Some (id, _), Some expected when not (String.equal id expected) ->
        Error "accepted connector row changed before confirmation"
      | Some (id, _), (Some _ | None) -> Ok (Some id)
      | None, (Some _ | None) -> Ok None
    in
    match result with
    | Ok (Some _) -> Fs_compat.Confirm_existing result
    | Ok None | Error _ -> Fs_compat.Refuse_update result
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

let confirm_accepted_user_row ~base_dir ~keeper_name ~delivery_key =
  confirm_user_row ~base_dir ~keeper_name ~delivery_key ~expected_row_id:None
;;

let confirm_user_append ~base_dir ~keeper_name ~delivery_key = function
  | Appended _ -> Ok ()
  | Already_present { row_id } ->
    let open Result.Syntax in
    let* observed =
      confirm_user_row ~base_dir ~keeper_name ~delivery_key ~expected_row_id:(Some row_id)
    in
    (match observed with
     | Some _ -> Ok ()
     | None -> Error "accepted connector row disappeared before confirmation")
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
