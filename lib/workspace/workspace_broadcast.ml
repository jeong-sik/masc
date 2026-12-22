(** Workspace Broadcast - Message broadcasting and activity emission.

    Extracted from workspace_state.ml. Depends on Workspace_state for
    next_seq and normalized_string_list. *)

module Registry_keeper_name = Keeper_id.Keeper_name

open Masc_domain
open Workspace_utils

type broadcast_error =
  | Broadcast_not_persisted of string
  | Broadcast_policy_rejected of string
  | Broadcast_dependency_unavailable of string

let broadcast_error_to_string = function
  | Broadcast_not_persisted detail
  | Broadcast_policy_rejected detail
  | Broadcast_dependency_unavailable detail -> detail
;;

type mention_delivery_deferred =
  | Handler_unavailable
  | Target_state_unavailable
  | Ambiguous_alias
  | Intake_store_unavailable
  | Workspace_status_unavailable
  | Handler_failed
  | Predecessor_pending
  | Recovery_unavailable

type mention_delivery_rejected =
  | Target_not_configured
  | Invalid_target
  | Invalid_request

type mention_delivery =
  | Passive
  | Pending
  | Accepted
  | Already_accepted
  | Deferred of mention_delivery_deferred
  | Rejected of mention_delivery_rejected

(* Only the producer decides whether the message is conversation. The
   addresses on a conversation narrow its Keeper context at delivery. *)
type audience =
  | Fleet_conversation
  | System_record

type task_cache_signal = Workspace_task_cache_invariant.signal =
  { subject_agent : string
  ; task_id : string
  }

let task_cache_signal_partial_error =
  "task_cache_subject_agent and task_cache_task_id must be supplied together"
;;

let task_cache_signal_of_args args =
  let field name = Safe_ops.json_string_opt name args |> String_util.option_trim in
  match field "task_cache_subject_agent", field "task_cache_task_id" with
  | None, None -> Ok None
  | Some subject_agent, Some task_id -> Ok (Some { subject_agent; task_id })
  | Some _, None | None, Some _ -> Error task_cache_signal_partial_error
;;

(** State of this immediate fanout invocation. [Fanout_not_started] reports an
    early return before projection; [Fanout_finished] reports that the delivery
    invocation ended, not that every Keeper accepted or read the message.
    [Fanout_durable_admitted] is set by a host only after it commits both the
    authoritative row and the durable recipient obligations. *)
type fanout_state =
  | Fanout_not_started
  | Fanout_active
  | Fanout_finished
  | Fanout_durable_admitted

type broadcast_delivery =
  { request_id : string
  ; seq : int
  ; rendered : string
  ; from_agent : string
  ; sender_origin : Masc_domain.broadcast_sender_origin option
  ; content : string
  ; mention : string option
  ; routing : Masc_domain.broadcast_routing
  ; workspace_only : bool
  ; msg_type : string
  ; mention_delivery : mention_delivery
  ; fanout_state : fanout_state
  ; audience : audience
  }

module Store = Workspace_message_store

type mention_outbox_quarantine_reason = Store.rejection =
  | Malformed_filename
  | Malformed_json
  | Invalid_current_schema
  | Request_identity_mismatch

type mention_outbox_quarantine_receipt =
  { source_name : string
  ; quarantine_name : string
  ; reason : mention_outbox_quarantine_reason
  ; detail : string
  ; raw_sha256 : string
  }

type message_schema_rejection_kind =
  | Message_row_unreadable
  | Message_row_malformed_json
  | Message_row_incompatible

type message_schema_rejection =
  { source_name : string
  ; kind : message_schema_rejection_kind
  ; detail : string
  }

exception Current_message_schema_rejected of message_schema_rejection list

type reconciliation_report =
  { outbox_rows : int
  ; pending_rows : int
  ; accepted : int
  ; already_accepted : int
  ; deferred : int
  ; rejected : int
  ; corrupt_rows : int
  ; quarantine_receipts : mention_outbox_quarantine_receipt list
  ; blocked_targets : string list
  ; global_barrier : bool
  }

let mention_outbox_quarantine_reason_to_string = function
  | Malformed_filename -> "malformed_filename"
  | Malformed_json -> "malformed_json"
  | Invalid_current_schema -> "invalid_current_schema"
  | Request_identity_mismatch -> "request_identity_mismatch"
;;

let message_schema_rejection_kind_to_string = function
  | Message_row_unreadable -> "unreadable"
  | Message_row_malformed_json -> "malformed_json"
  | Message_row_incompatible -> "incompatible_current_schema"
;;

let message_schema_rejection_to_string rejection =
  Printf.sprintf
    "%s:%s:%s"
    rejection.source_name
    (message_schema_rejection_kind_to_string rejection.kind)
    rejection.detail
;;

let () =
  Printexc.register_printer (function
    | Current_message_schema_rejected rejections ->
      Some
        ("workspace message current-schema preflight rejected: "
         ^ String.concat "; " (List.map message_schema_rejection_to_string rejections))
    | _ -> None)
;;

let mention_delivery_kind = function
  | Passive -> "passive"
  | Pending -> "pending"
  | Accepted -> "accepted"
  | Already_accepted -> "already_accepted"
  | Deferred _ -> "deferred"
  | Rejected _ -> "rejected"

let mention_delivery_reason = function
  | Passive | Pending | Accepted | Already_accepted -> None
  | Deferred reason ->
    Some
      (match reason with
       | Handler_unavailable -> "handler_unavailable"
       | Target_state_unavailable | Ambiguous_alias -> "target_state_unavailable"
       | Intake_store_unavailable -> "intake_store_unavailable"
       | Workspace_status_unavailable -> "workspace_status_unavailable"
       | Handler_failed -> "handler_failed"
       | Predecessor_pending -> "predecessor_pending"
       | Recovery_unavailable -> "recovery_unavailable")
  | Rejected reason ->
    Some
      (match reason with
       | Target_not_configured -> "target_not_configured"
       | Invalid_target -> "invalid_target"
       | Invalid_request -> "invalid_request")

let mention_delivery_to_yojson delivery =
  `Assoc
    ([ "kind", `String (mention_delivery_kind delivery) ]
     @ match mention_delivery_reason delivery with
       | None -> []
       | Some reason -> [ "reason", `String reason ])

let broadcast_delivery_to_yojson delivery =
  let ok =
    match delivery.mention_delivery with
    | Passive | Accepted | Already_accepted -> true
    | Pending | Deferred _ | Rejected _ -> false
  in
  `Assoc
    [ "ok", `Bool ok
    ; "request_id", `String delivery.request_id
    ; "seq", `Int delivery.seq
    ; "rendered", `String delivery.rendered
    ; "from_agent", `String delivery.from_agent
    ; "content", `String delivery.content
    ; "mention", Json_util.string_opt_to_json delivery.mention
    ; "workspace_only", `Bool delivery.workspace_only
    ; "msg_type", `String delivery.msg_type
    ; "mention_delivery", mention_delivery_to_yojson delivery.mention_delivery
    ; "fanout_state", `String (match delivery.fanout_state with
        | Fanout_not_started -> "not_started"
        | Fanout_active -> "active" | Fanout_finished -> "finished"
        | Fanout_durable_admitted -> "durable_admitted")
    ]

let emit_message_activity config ~from_agent ~content ~mention
    ?session_id ?operation_id ?worker_run_id ?(evidence_refs = []) () =
  let evidence_refs = Workspace_state.normalized_string_list evidence_refs in
  let payload =
    `Assoc
      [
        ("content", `String content);
        ( "mention", Json_util.string_opt_to_json mention );
        ( "session_id", Json_util.string_opt_to_json_trimmed session_id );
        ( "operation_id", Json_util.string_opt_to_json_trimmed operation_id );
        ( "worker_run_id", Json_util.string_opt_to_json_trimmed worker_run_id );
        ( "evidence_refs",
          `List (List.map (fun value -> `String value) evidence_refs) );
      ]
  in
  let actor = Workspace_hooks.{ kind = "agent"; id = from_agent } in
  let emit ?subject ~kind ~tags () =
    try
      (Atomic.get Workspace_hooks.activity_emit_fn) config
        ~actor ?subject ~kind ~payload ~tags ()
    with
    | Eio.Cancel.Cancelled _ as e -> raise e
    | exn ->
        Log.Misc.warn "message activity emit failed (%s): %s" kind
          (Printexc.to_string exn)
  in
  emit
    ~kind:(Event_kind.Message.to_string Event_kind.Message.Broadcast)
    ~tags:[ "message"; "broadcast" ] ();
  match mention with
  | Some target when String.trim target <> "" ->
      emit
        ~subject:Workspace_hooks.{ kind = "agent"; id = target }
        ~kind:(Event_kind.Message.to_string Event_kind.Message.Mentioned)
        ~tags:[ "message"; "mention" ] ()
  | None | Some _ -> ()

let broadcast_channel config =
  Printf.sprintf "broadcast:%s:default" (project_prefix config)

type mention_handler = broadcast_delivery -> mention_delivery

let on_broadcast_mention : mention_handler Atomic.t =
  Atomic.make (fun delivery ->
    match delivery.mention with
    | None -> Passive
    | Some _ -> Deferred Handler_unavailable)

let set_on_broadcast_mention handler =
  Atomic.set on_broadcast_mention handler

let write_json_commit = Atomic.make write_json_commit_result

(* The producer-selected Keeper API has no sender-origin argument. A recorded
   origin therefore identifies a text address even without a stored route.
   Delivery and predecessor ordering must agree about this distinction. *)
let routing_for_delivery = Store.routing_for_delivery

let delivery_of_message ~audience (message : Masc_domain.message) =
  { request_id = message.request_id
  ; seq = message.seq
  ; rendered =
      Printf.sprintf "\xF0\x9F\x93\xA2 [%s] %s" message.from_agent message.content
  ; from_agent = message.from_agent
  ; sender_origin = message.sender_origin
  ; content = message.content
  ; mention = message.mention
  ; routing = routing_for_delivery message
  ; workspace_only = message.workspace_only
  ; msg_type = message.msg_type
  ; mention_delivery =
      (match message.mention with None -> Passive | Some _ -> Pending)
    (* A replay can restore the named listeners without opening a fleet
       projection. An unaddressed announcement has no mention outbox. *)
  ; fanout_state = Fanout_active
  ; audience
  }

(* The handler also sees announcements with no individual wake. A public
   log entry has no recipients, even on a replay of its request ID. *)
let deliver_delivery delivery =
  if delivery.workspace_only then Passive
  else try (Atomic.get on_broadcast_mention) delivery with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
    Log.Misc.warn
      "on_broadcast_mention callback failed request_id=%s: %s"
      delivery.request_id
      (Printexc.to_string exn);
    Deferred Handler_failed

let message_file = Store.message_file

let mention_outbox_dirname = Store.outbox_dirname

let mention_outbox_quarantine_dirname = "message-mention-outbox-quarantine"

let mention_outbox_quarantine_dir config =
  Filename.concat (masc_dir config) mention_outbox_quarantine_dirname

let mention_outbox_file = Store.file

let write_outbox_marker config message =
  let path = mention_outbox_file config message.Masc_domain.request_id in
  write_json_commit_result config path (message_to_yojson message)
  |> Result.map (fun { mirror_error } ->
    Option.iter
      (fun detail ->
         Log.Misc.warn
           "workspace mention outbox mirror write failed request_id=%s: %s"
           message.request_id detail)
      mirror_error)

let durable_delivery_status = function
  | Passive -> Mention_passive
  | Pending | Deferred _ -> Mention_pending
  | Accepted | Already_accepted -> Mention_accepted
  | Rejected _ -> Mention_rejected

let notify_workspace_message_mutation config message =
  try
    (Atomic.get Workspace_hooks.on_workspace_message_mutation_fn)
      config
      ~request_id:message.Masc_domain.request_id
      ~mention_delivery:message.mention_delivery
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
      Log.Misc.warn
        "workspace message mutation observer failed after commit request_id=%s seq=%d: %s"
        message.Masc_domain.request_id message.seq (Printexc.to_string exn)

let persist_delivery_status config message mention_delivery =
  let status = durable_delivery_status mention_delivery in
  if status = message.Masc_domain.mention_delivery
  then mention_delivery
  else (
    let settled = { message with Masc_domain.mention_delivery = status } in
    match Store.settle config message status with
    | Ok { mirror_error } ->
      Option.iter
        (fun detail ->
           Log.Misc.warn
             "workspace mention status mirror write failed request_id=%s: %s"
             message.request_id detail)
        mirror_error;
      notify_workspace_message_mutation config settled;
      (match status with
       | Mention_accepted | Mention_rejected ->
         Store.remove_settled config settled
         |> Result.iter_error (fun detail ->
           Log.Misc.warn
             "workspace mention terminal outbox cleanup failed request_id=%s: %s"
             message.request_id detail)
       | Mention_passive | Mention_pending -> ());
      mention_delivery
    | Error detail ->
      Log.Misc.error
        "workspace mention status write failed request_id=%s: %s"
        message.request_id detail;
      Deferred Workspace_status_unavailable)

let deliver_committed_mention ~audience config message =
  let result = delivery_of_message ~audience message |> deliver_delivery in
  match message.mention_delivery with
  | Mention_pending -> persist_delivery_status config message result
  | Mention_passive | Mention_accepted | Mention_rejected ->
      (* Projection replay can fail independently of an earlier receipt.
         It does not turn a terminal delivery back into a pending one. *)
      result

let reconcile_persisted_mention config message =
  match message.Masc_domain.mention_delivery with
  | Mention_pending ->
    (* Only a conversation can carry additional context recipients. *)
    let audience = match message.routing with
      | Routing_unrecorded | Exact_keeper | Resolve_mentions [] -> System_record
      | Resolve_mentions (_ :: _) -> Fleet_conversation
    in
    Some (deliver_committed_mention ~audience config message)
  | Mention_passive | Mention_accepted | Mention_rejected ->
    Store.remove_settled config message
    |> Result.iter_error (fun detail ->
      Log.Misc.warn
        "workspace mention settled outbox cleanup failed request_id=%s: %s"
        message.request_id detail);
    None

let quarantine_outbox_source config ~name ~reason ~detail ~raw =
  let raw_sha256 = Agent_core_sha256.(digest_string raw |> to_hex) in
  let evidence_sha256 =
    Agent_core_sha256.(digest_string (name ^ "\000" ^ raw) |> to_hex)
  in
  let quarantine_name = "q-" ^ evidence_sha256 ^ ".json" in
  let quarantine_path =
    Filename.concat (mention_outbox_quarantine_dir config) quarantine_name
  in
  let evidence =
    `Assoc
      [ "schema", `String "masc.workspace_mention_outbox_quarantine.v1"
      ; "source_name", `String name
      ; "reason", `String (mention_outbox_quarantine_reason_to_string reason)
      ; "detail", `String detail
      ; "raw_sha256", `String raw_sha256
      ; "raw_base64", `String (Base64.encode_string raw)
      ; "quarantined_at", `Float (Time_compat.now ())
      ]
  in
  match write_json_commit_result config quarantine_path evidence with
  | Error error -> Error ("quarantine evidence write failed: " ^ error)
  | Ok { mirror_error } ->
    Option.iter
      (fun error ->
         Log.Misc.warn
           "workspace mention quarantine mirror failed source=%s quarantine=%s: %s"
           name quarantine_name error)
      mirror_error;
    Store.remove_quarantined config ~name ~raw
    |> Result.map_error (fun error -> "quarantine source delete failed: " ^ error)
    |> Result.map (fun () ->
      { source_name = name; quarantine_name; reason; detail; raw_sha256 })

let validate_current_message_schema config =
  match list_dir_result config (messages_dir config) with
  | Error detail ->
    Error
      [ { source_name = "<message-store>"
        ; kind = Message_row_unreadable
        ; detail
        }
      ]
  | Ok names ->
    let rejections =
      names
      |> List.filter (fun name -> Filename.check_suffix name ".json")
      |> List.filter_map (fun name ->
        let path = Filename.concat (messages_dir config) name in
        match Store.read config path with
        | Error detail -> Some {source_name = name; kind = Message_row_unreadable; detail}
        | Ok None ->
            Some {source_name = name; kind = Message_row_unreadable; detail = "message disappeared"}
        | Ok (Some raw) ->
            match Store.decode ~context:path raw with
            | Ok _ -> None
            | Error (Malformed detail) ->
                Some {source_name = name; kind = Message_row_malformed_json; detail}
            | Error (Incompatible detail) ->
                Some {source_name = name; kind = Message_row_incompatible; detail})
    in
    if rejections = [] then Ok () else Error rejections

let empty_reconciliation_report =
  { outbox_rows = 0
  ; pending_rows = 0
  ; accepted = 0
  ; already_accepted = 0
  ; deferred = 0
  ; rejected = 0
  ; corrupt_rows = 0
  ; quarantine_receipts = []
  ; blocked_targets = []
  ; global_barrier = false
  }

let with_broadcast_lock config f =
  Store.with_delivery_lock config
    ~unavailable:(fun detail -> Error (Broadcast_dependency_unavailable detail)) f

let expire_if_settled config ~root ~name (message : Masc_domain.message) ~remove =
  let expire () =
    if String.equal root (Fs_compat.realpath (masc_dir config)) && remove ()
    then `Removed else `Unconfirmed
  in
  let decide () =
    (* A terminal receipt can be newer than its outbox marker. Deleting
       that receipt can turn an already rejected mention back into a send.
       Observe the same physical workspace as the captured document, even
       for the optional local mirror of a memory store. *)
    let local () =
      let directory = Filename.concat root mention_outbox_dirname in
      match Workspace_document_presence.local_presence
              (Filename.concat directory (Store.filename message.request_id)) with
      | Present -> `Delivery_pending
      | Unavailable _ -> `Unconfirmed
      | Absent -> expire ()
    in
    match config.backend with
    | FileSystem _ -> local ()
    | Memory store ->
        match key_of_path config (mention_outbox_file config message.request_id) with
        | None -> `Unconfirmed
        | Some key -> if Backend.Memory.exists store key then `Delivery_pending else local ()
  in
  match message.mention_delivery with
  | Mention_pending -> `Delivery_pending
  | Mention_passive | Mention_accepted | Mention_rejected ->
      match Workspace_request_id.of_string message.request_id with
      | Ok _ ->
          if not (String.equal name (Filename.basename (message_file config message)))
          then `Unconfirmed
          else Store.with_delivery_mutex config decide
      | Error _ ->
          (* A legacy passive row has no current identity in either place.
             A current filename with somebody else's body is disputed. *)
          let current = Store.committed_request name
            |> Option.exists (fun id -> Result.is_ok (Workspace_request_id.of_string id)) in
          if message.mention_delivery = Mention_passive && not current
          then expire () else `Unconfirmed

type committed_message_failure =
  | Committed_message_unavailable of string
  | Committed_message_corrupt of string

(* [Ok None]: no committed row exists at [path]. *)
let read_committed_message config path
  : (Masc_domain.message option, committed_message_failure) result =
  match Store.read config path with
  | Error detail -> Error (Committed_message_unavailable detail)
  | Ok None -> Ok None
  | Ok (Some raw) ->
      match Store.decode ~context:path raw with
      | Ok message -> Ok (Some message)
      | Error (Malformed detail | Incompatible detail) -> Error (Committed_message_corrupt detail)

(* The sender and sequence in a marker are supplied by the document we
   are checking. A different filename for this request is a conflict,
   not permission to publish a second row. *)
let read_claim config ~request_id = function
  | String_assoc.Missing -> Ok None
  | Duplicate ->
      Error (Committed_message_corrupt "multiple committed messages share one request identity")
  | One name ->
      let path = Filename.concat (messages_dir config) name in
      match read_committed_message config path with
      | Error _ as error -> error
      | Ok None -> Error (Committed_message_unavailable "committed Broadcast row disappeared")
      | Ok (Some message) ->
          if String.equal request_id message.request_id
             && String.equal path (message_file config message)
          then Ok (Some message)
          else Error (Committed_message_corrupt "committed Broadcast filename and content disagree")

let record_mention_row write config message json =
  match write config (message_file config message) json with
  | Error detail -> Error detail
  | Ok { mirror_error } ->
    Option.iter
      (fun detail ->
         Log.Misc.warn
           "workspace mention recovery rematerialization mirror failed request_id=%s: %s"
           message.request_id detail)
      mirror_error;
    notify_workspace_message_mutation config message;
    Ok message

(* An ambiguous alias has no selected Keeper. It still orders later uses of
   that address, but cannot hold a producer's exact Keeper of the same name.
   All other failures keep the original cross-route barrier. *)
type predecessor_scope = All_routes | Alias_resolution

let same_target a b = String.equal (String.lowercase_ascii a) (String.lowercase_ascii b)

let predecessor_blocks ~routing target blocked =
  List.exists (fun (name, scope) ->
    same_target name target
    && match scope, routing with
       | Alias_resolution, Exact_keeper -> false
       | Alias_resolution, (Routing_unrecorded | Resolve_mentions _) | All_routes, _ -> true)
    blocked
;;

let reconcile_pending_mentions_unlocked ?before config =
  let open Result.Syntax in
  let* current, quarantine_receipts =
    Store.fold_outbox config ~init:([], [])
      ~f:(fun (messages, receipts) ~name ~raw -> function
        | Error (reason, detail) ->
            Log.Misc.error
              "workspace mention recovery quarantining file=%s reason=%s detail=%s"
              name (mention_outbox_quarantine_reason_to_string reason) detail;
            let* receipt = quarantine_outbox_source config ~name ~reason ~detail ~raw in
            Ok (messages, receipt :: receipts)
        | Ok message ->
            match before with
            | Some (own : Masc_domain.message) when String.equal own.request_id message.request_id ->
                (* Already selected and confirmed under the delivery lock.
                   A retry never needs a second full scan for its own row. *)
                if Store.same_submission ~marker:message ~committed:own
                then Ok (messages, receipts)
                else Error "outbox changed during retry"
            | None | Some _ -> Ok (message :: messages, receipts))
  in
  let quarantine_receipts = List.rev quarantine_receipts in
  let* claims = Store.committed_names config
    (List.map (fun (item : Masc_domain.message) -> item.request_id) current) in
  (* Damaged historical counters can yield equal sequence numbers. Use
     the same total order to select predecessors and to replay a batch. *)
  let compare_position seq id other other_id =
    let order = Option.compare Int.compare seq other in
    if order <> 0 then order else String.compare id other_id in
  let current = current
    |> List.filter_map (fun (marker : Masc_domain.message) ->
        let claim = claims marker.request_id in
        (* A disputed marker cannot move its committed row past the
           predecessor cutoff. If either number precedes the current
           request, consider the dispute first. Unorderable rows go first. *)
        let position = match claim with
          | String_assoc.Missing -> Some marker.seq
          | Duplicate -> None
          | One name -> Option.map (min marker.seq) (message_seq_of_filename name) in
        match before with
        | Some own when compare_position position marker.request_id (Some own.seq) own.request_id >= 0 ->
            None
        | None | Some _ -> Some (position, marker, claim))
    |> List.sort (fun (left_seq, (left : Masc_domain.message), _)
                      (right_seq, (right : Masc_domain.message), _) ->
        compare_position left_seq left.request_id right_seq right.request_id)
  in
  let initial_report =
    { empty_reconciliation_report with
      outbox_rows = List.length current + List.length quarantine_receipts
    ; corrupt_rows = List.length quarantine_receipts
    ; quarantine_receipts
    }
  in
  let report, blocked_targets =
    List.fold_left
      (fun (report, blocked_targets)
           (position, (outbox_message : Masc_domain.message), claim) ->
           let target = outbox_message.mention in
           let block_target target scope previous = match target with
             | None -> previous
             | Some name ->
                 (name, scope) :: List.filter (fun (other, _) -> not (same_target name other)) previous
           in
           let block scope = block_target target scope blocked_targets in
           let request_id = outbox_message.request_id in
           let committed =
             let* row = read_claim config ~request_id claim in
             match Store.read_outbox_document config ~request_id with
             | Ok (Some (marker, envelope)) when marker = outbox_message ->
                 (match row with
                  | Some message ->
                      let+ () = Store.confirm_assignment config message
                        |> Result.map_error (fun detail -> Committed_message_corrupt detail) in
                      message
                  | None ->
                      record_mention_row Store.create_receipt config marker envelope
                      |> Result.map_error (fun detail -> Committed_message_unavailable detail))
             | Ok (Some _) | Ok None ->
                 Error (Committed_message_unavailable "outbox changed during recovery")
             | Error detail -> Error (Committed_message_unavailable detail)
           in
             (match committed with
              | Error (Committed_message_unavailable detail | Committed_message_corrupt detail) ->
                Log.Misc.error
                  "workspace mention recovery unavailable request_id=%s: %s" request_id detail;
                ( { report with corrupt_rows = report.corrupt_rows + 1;
                    global_barrier = report.global_barrier || Option.is_none position }
                , block All_routes )
              | Ok message when not (Store.same_submission ~marker:outbox_message ~committed:message) ->
                  Log.Misc.error "workspace mention recovery disputed request_id=%s" request_id;
                  ( { report with corrupt_rows = report.corrupt_rows + 1 }
                  , block_target message.mention All_routes (block All_routes) )
              (* A retry may have bound the committed row while the marker
                 still lacks a route. Only the committed route decides order. *)
              | Ok message when message.mention_delivery = Mention_pending
                  && (report.global_barrier ||
                      Option.exists (fun name ->
                        predecessor_blocks ~routing:(routing_for_delivery message) name blocked_targets)
                        target) ->
                let blocked = match routing_for_delivery message with
                  | Routing_unrecorded -> block All_routes
                  | Resolve_mentions _ | Exact_keeper -> blocked_targets
                in
                ( { report with pending_rows = report.pending_rows + 1; deferred = report.deferred + 1 }
                , blocked )
              | Ok message ->
                (match reconcile_persisted_mention config message with
                 | None -> report, blocked_targets
                 | Some delivery ->
                   let report =
                     { report with pending_rows = report.pending_rows + 1 }
                   in
                   (match delivery with
                    | Accepted ->
                      { report with accepted = report.accepted + 1 }, blocked_targets
                    | Already_accepted ->
                      ( { report with already_accepted = report.already_accepted + 1 }
                      , blocked_targets )
                    | Deferred _ | Pending ->
                      let scope = match routing_for_delivery message with
                        | Resolve_mentions _ when delivery = Deferred Ambiguous_alias -> Alias_resolution
                        | Routing_unrecorded | Resolve_mentions _ | Exact_keeper -> All_routes in
                      ( { report with deferred = report.deferred + 1 }
                      , block scope )
                    | Rejected _ ->
                      { report with rejected = report.rejected + 1 }, blocked_targets
                    | Passive -> report, blocked_targets))))
      (initial_report, [])
      current
  in
  Ok ({ report with blocked_targets = List.rev_map fst blocked_targets }, blocked_targets)

let reconcile_pending_mentions config =
  Store.with_delivery_lock config ~unavailable:Result.error (fun () ->
    Result.map fst (reconcile_pending_mentions_unlocked config))

let deferred_by_predecessor ?before config ~routing target =
  match reconcile_pending_mentions_unlocked ?before config with
  | Error detail ->
    Log.Misc.error
      "workspace mention predecessor reconciliation unavailable target=%s: %s"
      target detail;
    Some Recovery_unavailable
  | Ok (report, blocked) ->
    if report.global_barrier || predecessor_blocks ~routing target blocked
    then Some Predecessor_pending
    else None
;;

let rewrite_task_cache_signal config ~msg_type ~task_cache_signal ~content =
  match task_cache_signal with
  | None -> Ok (content, msg_type)
  | Some signal ->
    if
      (match msg_type with
       | Msg_broadcast -> false
       | Msg_session_bound | Msg_session_rebound | Msg_session_ended
       | Msg_cache_invalidated -> true)
    then
      (* Only a broadcast carries the invalidation replacement, so accepting a
         signal here would drop it after the caller was told it was applied. *)
      Error
        (Broadcast_policy_rejected
           (Printf.sprintf
              "task cache signal is carried by a broadcast, not by %s"
              (message_kind_to_string msg_type)))
    else (
      match
        Workspace_task_cache_invariant.rewrite_signal
          ~config
          ~module_name:"workspace_broadcast"
          ~signal
          ~content
      with
      | Unchanged content -> Ok (content, msg_type)
      | Invalidated content -> Ok (content, Msg_cache_invalidated)
      | Rejected detail -> Error (Broadcast_policy_rejected detail)
      | Dependency_unavailable detail ->
        Error (Broadcast_dependency_unavailable detail))
;;

type fleet_delivery_mode = Immediate_fleet | Deferred_fleet

let commit_broadcast ?trace_context ?request_id ?on_committed ~fleet_delivery ~msg_type ~audience ~sender_origin ~workspace_only
    config ~from_agent ~content ~mention ~routing ~deferred_by_predecessor =
  let started_at = Time_compat.now () in
  let observe final_msg_type =
    let elapsed_s = Float.max 0.0 (Time_compat.now () -. started_at) in
    try (Atomic.get Workspace_hooks.workspace_broadcast_observed_fn)
          ~msg_type:final_msg_type ~elapsed_s
    with Eio.Cancel.Cancelled _ as e -> raise e | _ -> ()
  in
  ensure_initialized config;

  (* The counter is committed before either the outbox or the message.
     A failed reservation has made no publication. *)
  let open Result.Syntax in
  let* seq =
    match Workspace_state.next_seq config with
    | seq -> Ok seq
    | exception Sys_error detail -> Error (Broadcast_not_persisted detail)
  in
  let request_id = match request_id with
    | Some request_id -> request_id
    | None -> Workspace_request_id.create () |> Workspace_request_id.to_string in
  (* Stored as written. This used to HTML-escape the content, so a message
     containing a double quote was persisted as [&quot;] and every consumer
     read the entity: the TUI, the Keeper prompts, the connectors. Models then
     quoted [&quot;] back out of their own transcript into new broadcasts.

     It protected nothing. The one consumer that needs escaping does it at its
     own boundary -- [Keeper_chat_blocks.escape_html] builds the [html] block
     the dashboard renders -- so escaping here only made that boundary escape
     an entity twice and draw it as text.

     Agent name and message type were escaped by the same call. Both are closed
     or validated vocabularies, so that was a no-op; they are raw here for the
     same reason the content is. *)
  let stored_content = content in
  let stored_agent = from_agent in
  let stored_msg_type = message_kind_to_string msg_type in
  let msg = {
    request_id;
    seq;
    from_agent = stored_agent;
    sender_origin;
    msg_type = stored_msg_type;
    content = stored_content;
    mention;
    routing;
    workspace_only;
    mention_delivery =
      (match mention with None -> Mention_passive | Some _ -> Mention_pending);
    timestamp = now_iso ();
    trace_context;
    expires_at = None;
  } in
  let msg_file = message_file config msg in
  let delivery = delivery_of_message ~audience msg in
  let outbox_result =
    match mention with
    | None -> Ok ()
    | Some _ -> write_outbox_marker config msg
  in
  (match outbox_result with
   | Error message ->
     Log.Misc.error
       "workspace broadcast mention outbox write failed request_id=%s seq=%d: %s"
       request_id seq message;
     Error (Broadcast_not_persisted message)
   | Ok () ->
  match (Atomic.get write_json_commit) config msg_file (message_to_yojson msg) with
   | Error message ->
     Log.Misc.error
       "workspace broadcast authoritative write failed request_id=%s seq=%d: %s"
       request_id seq message;
     (match mention with
      | None -> Error (Broadcast_not_persisted message)
      | Some _ ->
        (* The outbox commit above is already the durable acceptance point for
           an explicit mention. Report a typed deferred outcome and retain it
           for reconciliation; deleting it and raising made a failed cleanup
           capable of resurrecting an effect the caller was told did not
           persist. *)
         Ok (fun () ->
           { delivery with
             mention_delivery = Deferred Workspace_status_unavailable
           ; fanout_state = Fanout_not_started
           }))
   | Ok { mirror_error } ->
     Option.iter (fun notify -> notify ()) on_committed;
     Ok (fun () ->
       Option.iter
         (fun message ->
            Log.Misc.warn
              "workspace broadcast local mirror write failed request_id=%s seq=%d: %s"
              request_id seq message)
         mirror_error;
       (let mention_label =
          match mention with
          | Some target -> target
          | None -> "none"
        in
        Log.Misc.info
          ~category:Log.Broadcast
          "workspace broadcast committed from=%s mention=%s request_id=%s seq=%d bytes=%d"
          stored_agent
          mention_label
          request_id
          seq
          (String.length stored_content));
       notify_workspace_message_mutation config msg;
       (match backend_publish config ~channel:(broadcast_channel config)
           ~message:(Yojson.Safe.to_string (message_to_yojson msg)) with
        | Ok _ -> ()
        | Error ((Backend_types.NotFound _ | Backend_types.AlreadyExists _
                 | Backend_types.IOError _ | Backend_types.InvalidKey _) as e) ->
          Log.Misc.error "broadcast publish failed: %s" (Backend_types.show_error e));
       emit_message_activity config ~from_agent:stored_agent ~content:stored_content
         ~mention ();
       let mention_delivery =
         match fleet_delivery, deferred_by_predecessor with
         | Deferred_fleet, _ -> Passive
         | Immediate_fleet, None -> deliver_committed_mention ~audience config msg
         | Immediate_fleet, Some reason -> Deferred reason
       in
       observe stored_msg_type;
       { delivery with mention_delivery; fanout_state=(match fleet_delivery with
         | Immediate_fleet -> Fanout_finished
         | Deferred_fleet -> Fanout_not_started) }))

let matches_recipient recipient (delivery : broadcast_delivery) =
  let conflict () =
    Error (Broadcast_policy_rejected "Broadcast request identity already names a different recipient")
  in
  match recipient, delivery.mention, delivery.routing with
  | None, _, Resolve_mentions _ -> Ok ()
  | None, stored, Routing_unrecorded ->
    (* A producer can quote other addresses in the body. An ordinary
       retry cannot use that text to rewrite the stored destination. *)
    (match Board_addressing.workspace_address delivery.content, stored with
     | (Unaddressed | Explicit_all), None -> Ok ()
     | Addressed { primary; _ }, Some target when same_target primary target -> Ok ()
     | (Unaddressed | Explicit_all | Addressed _ | Invalid_address | Unsupported_selector), _ ->
       conflict ())
  | Some keeper, Some actual, (Routing_unrecorded | Exact_keeper)
    when String.equal actual (Registry_keeper_name.to_string keeper) -> Ok ()
  | None, _, Exact_keeper | Some _, _, _ -> conflict ()
;;

let find_broadcast_message ~recipient ~request_id config ~from_agent ~content =
  ensure_initialized config;
  let audience = Fleet_conversation in
  let open Result.Syntax in
  let* () = match Workspace_request_id.of_string request_id with
    | Ok _ -> Ok ()
    | Error _ -> Error (Broadcast_policy_rejected "invalid Broadcast request identity") in
  let lookup () =
    let* claims = Store.committed_names config [request_id]
      |> Result.map_error (fun detail -> Broadcast_dependency_unavailable detail) in
    let* row = read_claim config ~request_id (claims request_id)
      |> Result.map_error (function
        | Committed_message_unavailable detail | Committed_message_corrupt detail ->
            Broadcast_dependency_unavailable detail) in
    match row with
    | None -> Ok None
    | Some message ->
        if not (String.equal message.from_agent from_agent
          && String.equal message.content content
          && message_kind_of_string message.msg_type = Some Msg_broadcast) then
          Error (Broadcast_policy_rejected "Broadcast request identity already names different content")
        else
          let delivery = delivery_of_message ~audience message in
          let* () = matches_recipient recipient delivery in
          let* () =
            match recipient, message.routing, message.mention_delivery with
            | Some recipient, Routing_unrecorded, Mention_accepted ->
              (Atomic.get Workspace_hooks.confirm_workspace_mention_fn)
                ~base_path:config.base_path ~recipient ~request_id
              |> Result.map_error (fun detail -> Broadcast_dependency_unavailable detail)
            | None, _, _ | Some _, (Exact_keeper | Resolve_mentions _), _
            | Some _, Routing_unrecorded, (Mention_pending | Mention_rejected | Mention_passive) ->
              Ok ()
          in
          let mention_delivery = match message.mention_delivery with
            | Mention_passive -> Passive | Mention_pending -> Pending
            | Mention_accepted -> Already_accepted
            | Mention_rejected -> Rejected Invalid_request in
          Ok (Some (message, {delivery with mention_delivery})) in
  lookup ()

let find_mention_outbox_message ~request_id config ~from_agent ~content =
  let audience = Fleet_conversation in
  match Store.read_outbox config ~request_id with
  | Ok None -> Ok None
  | Error detail -> Error (Broadcast_dependency_unavailable detail)
  | Ok (Some outbox_msg) ->
    if not (String.equal outbox_msg.request_id request_id
      && String.equal outbox_msg.from_agent from_agent
      && String.equal outbox_msg.content content
      && message_kind_of_string outbox_msg.msg_type = Some Msg_broadcast) then
      Error (Broadcast_policy_rejected "Broadcast request identity already names different content")
    else
      Ok (Some (outbox_msg, { (delivery_of_message ~audience outbox_msg) with
        mention_delivery = Deferred Workspace_status_unavailable;
        fanout_state = Fanout_not_started }))

(* Resolve addresses from the original payload exactly once. A producer which
   supplies a typed recipient owns the entire audience even when its payload
   quotes another name. System activity keeps its single notification path. *)
let broadcast_addresses ~audience ~sender_origin ~explicit_mention content =
  let addressed mention routing = Ok (mention, routing, false) in
  match explicit_mention, audience with
  | Some keeper, _ -> addressed (Some (Registry_keeper_name.to_string keeper)) Exact_keeper
  | None, System_record -> addressed (Board_addressing.routing_target content) (Resolve_mentions [])
  | None, Fleet_conversation ->
    (match Board_addressing.workspace_address content with
     | Unaddressed ->
       let workspace_only =
         match sender_origin with
         | Some External_request -> true
         | Some (Keeper_runtime | Authenticated_operator) | None -> false
       in
       Ok (None, Resolve_mentions [], workspace_only)
     | Explicit_all -> addressed None (Resolve_mentions [])
     | Addressed { primary; context_mentions } ->
       addressed (Some primary) (Resolve_mentions context_mentions)
     | Invalid_address ->
       Error (Broadcast_policy_rejected
         "Nothing was published or delivered. Use a configured @name or single-word alias such as @리뷰어. Separate recipients with spaces. Put literal @text in backticks.")
     | Unsupported_selector ->
       Error (Broadcast_policy_rejected
         "Nothing was published or delivered. Use one @ for a Keeper name or alias. Only @@all addresses the fleet. Put literal selectors in backticks."))
;;

let with_broadcast_submission ~admit ?trace_context ?request_id ?on_committed ?(fleet_delivery=Immediate_fleet) ?(msg_type = Msg_broadcast) ?task_cache_signal
      ?sender_origin ?explicit_mention
      ~audience config ~from_agent ~content =
  ensure_initialized config;
  (* Preserve original content and extract mention tokens before any
     fleet-wide invariant rewrite. Explicit mentions share the recovery lock,
     so sequence assignment, commit, intake materialization, and wake request
     cannot overtake an older explicit mention. Producer IDs share the same
     admission through commit only. Passive fanout stays outside the lock. *)
  let open Result.Syntax in
  let* mention, routing, workspace_only =
    broadcast_addresses ~audience ~sender_origin ~explicit_mention content in
  match rewrite_task_cache_signal config ~msg_type ~task_cache_signal ~content with
  | Error _ as error -> error
  | Ok (content, msg_type) ->
    let run deferred_by_predecessor =
      commit_broadcast
        ?trace_context ?request_id ?on_committed ~fleet_delivery
        ~msg_type
        ~audience
        ~sender_origin
        ~workspace_only
        config
        ~from_agent
        ~content
        ~mention
        ~routing
        ~deferred_by_predecessor
    in
    let finish result = Result.map (fun project -> project ()) result in
    match mention, request_id with
    | None, None -> finish (admit (fun () -> run None))
    | None, Some _ ->
        finish (with_broadcast_lock config (fun () -> admit (fun () -> run None)))
    | Some target, _ ->
        with_broadcast_lock config (fun () ->
          finish (admit (fun () -> run (deferred_by_predecessor config ~routing target))))

let broadcast ?trace_context ?msg_type ?task_cache_signal ?sender_origin ~audience config ~from_agent ~content =
  with_broadcast_submission ~admit:(fun publish -> publish ())
    ?trace_context ?msg_type ?task_cache_signal ?sender_origin
    ~audience config ~from_agent ~content

(* The active operation owns message creation and fanout, but retries wait
   only for the authoritative row (or for an attempt that ended without it).
   A resolved promise also closes registration races across Eio domains; raw
   threads wait on the same readiness under a synchronous condition variable. *)
type exact_request_ready = Row_visible | Attempt_finished
type exact_request_operation = {
  ready : exact_request_ready Eio.Promise.t;
  resolve_ready : exact_request_ready Eio.Promise.u;
  ready_condition : Condition.t;
  mutable readiness : exact_request_ready option;
}
type exact_request_admission =
  | Own_request of exact_request_operation
  | Active_request of exact_request_operation
let exact_request_operations = Hashtbl.create 16
let exact_request_operations_mutex = Mutex.create ()
let on_exact_request_wait = Atomic.make (fun (_ : string) -> ())
let signal_exact_request_locked operation readiness =
    match operation.readiness with
    | Some Row_visible | Some Attempt_finished -> ()
    | None ->
        operation.readiness <- Some readiness;
        Eio.Promise.resolve operation.resolve_ready readiness;
        Condition.broadcast operation.ready_condition
let signal_exact_request operation readiness =
  Mutex.protect exact_request_operations_mutex (fun () ->
    signal_exact_request_locked operation readiness)
let admit_exact_request key =
  Mutex.protect exact_request_operations_mutex (fun () ->
    match Hashtbl.find_opt exact_request_operations key with
    | Some operation -> Active_request operation
    | None ->
        let ready, resolve_ready = Eio.Promise.create () in
        let operation = {ready; resolve_ready;
          ready_condition=Condition.create (); readiness=None} in
        Hashtbl.add exact_request_operations key operation;
        Own_request operation)
let finish_exact_request key operation =
  Mutex.protect exact_request_operations_mutex (fun () ->
    Hashtbl.remove exact_request_operations key;
    signal_exact_request_locked operation Attempt_finished)
let await_exact_request request_id operation =
  (Atomic.get on_exact_request_wait) request_id;
  match Eio_guard.execution_context () with
  | Eio_guard.Eio_fiber -> Eio.Promise.await operation.ready
  | Eio_guard.Non_eio ->
      Mutex.protect exact_request_operations_mutex (fun () ->
        let rec wait () =
          match operation.readiness with
          | Some result -> result
          | None ->
              Condition.wait operation.ready_condition exact_request_operations_mutex;
              wait ()
        in
        wait ())

let validate_deferred_fleet_content content =
  match Board_addressing.workspace_address content with
  | Unaddressed -> Ok ()
  | Explicit_all | Addressed _ | Invalid_address | Unsupported_selector ->
    Error (Broadcast_policy_rejected "deferred Fleet publication cannot carry a mention")
;;

let find_broadcast ?recipient ~request_id config ~from_agent ~content =
  Result.map (Option.map snd) (find_broadcast_message ~recipient ~request_id config ~from_agent ~content)

type broadcast_lookup =
  | Committed_broadcast of message * broadcast_delivery
  | Deferred_outbox of message * broadcast_delivery

type keeper_recipient =
  { keeper : Registry_keeper_name.t
  ; request_id : string
  }

type keeper_delivery =
  { keeper : Registry_keeper_name.t
  ; request_id : string
  ; result : (broadcast_delivery, broadcast_error) result
  }

let confirm_replay_marker config (message : Masc_domain.message) =
  match Store.read_outbox config ~request_id:message.request_id with
  | Ok None -> Ok ()
  | Ok (Some marker) when Store.same_submission ~marker ~committed:message ->
      Store.confirm_assignment config message
      |> Result.map_error (fun detail -> Broadcast_dependency_unavailable detail)
  | Ok (Some _) -> Error (Broadcast_dependency_unavailable "disputed mention outbox marker")
  | Error detail -> Error (Broadcast_dependency_unavailable detail)

let broadcast_once_internal ?explicit_mention ?(fleet_delivery=Immediate_fleet) ~request_id config ~from_agent ~content =
  let audience = Fleet_conversation in
  let open Result.Syntax in
  let* () = match fleet_delivery with
    | Deferred_fleet -> validate_deferred_fleet_content content
    | Immediate_fleet -> Ok () in
  let read_existing () =
    let* found = find_broadcast_message ~recipient:explicit_mention ~request_id config ~from_agent ~content in
    match found with
    | Some (message, delivery) ->
        Ok (Some (Committed_broadcast (message, delivery)))
    | None ->
        let* outbox = find_mention_outbox_message ~request_id config ~from_agent ~content in
        (match outbox with
         | None -> Ok None
         | Some (message, deferred_delivery) ->
             let* () = matches_recipient explicit_mention deferred_delivery in
             Ok (Some (Deferred_outbox (message, deferred_delivery)))) in
  (* A stored mention alone does not prove whether it was an alias or an
     exact Keeper. A matching retry supplies that fact. Reread under the
     delivery lock before recording it: recovery may have committed or
     settled the row since the initial read. Never bind on a status query. *)
  let needs_route = function
    | Some (Committed_broadcast (m, _) | Deferred_outbox (m, _)) ->
        Option.is_some explicit_mention && m.routing = Routing_unrecorded
        && m.mention_delivery = Mention_pending
    | None -> false
  in
  let bind_route current =
      let routing = Exact_keeper in
      let unavailable detail = Broadcast_dependency_unavailable detail in
      match current with
      | Some (Committed_broadcast (m, delivery)) when needs_route current ->
        let* () = confirm_replay_marker config m in
        let bound = {m with routing} in
        let rewrite config path _ = Store.rewrite_routing config path ~before:m ~after:bound in
        let* updated = record_mention_row rewrite config bound (message_to_yojson bound)
          |> Result.map_error unavailable in
        Ok (Some (Committed_broadcast (updated, {delivery with routing})))
      | Some (Deferred_outbox (m, delivery)) when needs_route current ->
        let updated = {m with routing} in
        let path = mention_outbox_file config m.request_id in
        let* { mirror_error } =
          Store.rewrite_routing config path ~before:m ~after:updated |> Result.map_error unavailable in
        Option.iter
          (fun detail ->
             Log.Misc.warn
               "workspace mention outbox mirror write failed request_id=%s: %s"
               m.request_id detail)
          mirror_error;
        Ok (Some (Deferred_outbox (updated, {delivery with routing})))
      | Some (Committed_broadcast _ | Deferred_outbox _) | None -> Ok current
  in
  let locked_lookup () =
    let* current = read_existing () in
    bind_route current
  in
  let lookup () =
    let* existing = read_existing () in
    if needs_route existing then with_broadcast_lock config locked_lookup
    else Ok existing
  in
  let replay (message : Masc_domain.message) delivery =
    (* Each Keeper's transcript projects by the persisted request ID. Replaying
       fills recipients missed by cancellation/restart and deduplicates those
       already written. A passive row proves commit, not completed fanout. *)
    let run (message : Masc_domain.message) delivery =
      match fleet_delivery, message.routing, message.mention_delivery with
      | Deferred_fleet, _, _ -> Ok {delivery with fanout_state=Fanout_not_started}
      | Immediate_fleet, _, Mention_rejected ->
        (* A newly registered Keeper must not acquire an old, rejected
           request. Only independent context projections can be retried. *)
        (match message.routing with
         | Resolve_mentions (_ :: _) -> ignore (deliver_delivery delivery)
         | Exact_keeper | Routing_unrecorded | Resolve_mentions [] -> ());
        Ok {delivery with fanout_state=Fanout_finished}
      | Immediate_fleet, routing, Mention_accepted ->
        (* Pass the actual receipt to the server. It may repair a missed
           wake for the existing direct intake, never create another one.
           Pre-routing acceptances have no evidence of an addressing mode. *)
        (match routing with
         | Routing_unrecorded -> ()
         | Resolve_mentions _ | Exact_keeper -> ignore (deliver_delivery delivery));
        Ok {delivery with fanout_state=Fanout_finished}
      | Immediate_fleet, _, (Mention_pending | Mention_passive) ->
        Ok {delivery with mention_delivery=deliver_committed_mention ~audience config message;
          fanout_state=Fanout_finished} in
    match message.mention with
    | None ->
        let* () = confirm_replay_marker config message in
        run message delivery
    | Some target -> with_broadcast_lock config (fun () ->
        (* A producer may have bound this row since an ordinary retry read
           it. That retry cannot overwrite the newly established route. *)
        let* message, delivery =
          if message.mention_delivery <> Mention_pending
          then Ok (message, delivery)
          else
            let* current = find_broadcast_message ~recipient:explicit_mention ~request_id
                config ~from_agent ~content in
            match current with
            | Some row -> Ok row
            | None -> Error (Broadcast_dependency_unavailable "Pending broadcast disappeared")
        in
        let* () = confirm_replay_marker config message in
        (* A retry of a queued row cannot overtake an earlier pending
           delivery or reconcile its own outbox entry twice. *)
        let blocked = match message.mention_delivery with
          | Mention_pending ->
            deferred_by_predecessor ~before:message config ~routing:delivery.routing target
          | Mention_passive | Mention_accepted | Mention_rejected -> None in
        match blocked with
        | None -> run message delivery
        | Some reason ->
          Ok { delivery with mention_delivery = Deferred reason; fanout_state = Fanout_not_started }) in
  let key = masc_dir config, request_id in
  let own operation f =
    Fun.protect ~finally:(fun () -> finish_exact_request key operation) f in
  let active_receipt delivery =
    match fleet_delivery with
    | Immediate_fleet -> delivery
    | Deferred_fleet -> {delivery with fanout_state=Fanout_not_started}
  in
  let rec send ~row_visible =
    (* Register before reading. Otherwise the producer can finish between
       reading its marker and registering this retry, leaving a stale
       deferred result even after the receipt is terminal. *)
    let read () =
      let* existing = lookup () in
      match existing with
      | Some (Committed_broadcast _) -> Ok existing
      | Some (Deferred_outbox _) | None ->
          if row_visible then
            Error (Broadcast_dependency_unavailable "Published broadcast disappeared")
          else Ok existing
    in
    match admit_exact_request key with
    | Active_request operation ->
        let* existing = read () in
        (match existing with
         | Some (Committed_broadcast (_, delivery)) -> Ok (active_receipt delivery)
         | Some (Deferred_outbox _) | None ->
             let result = await_exact_request request_id operation in
             send ~row_visible:(result = Row_visible))
    | Own_request operation -> own operation (fun () ->
        let* existing = read () in
        match existing with
        | Some (Deferred_outbox (_, delivery)) -> Ok delivery
        | Some (Committed_broadcast (message, delivery)) ->
            signal_exact_request operation Row_visible;
            (match fleet_delivery with
             | Deferred_fleet -> Ok (active_receipt delivery)
             | Immediate_fleet -> replay message delivery)
        | None ->
          (* Another process may win while we wait. The final lookup
             and the first durable write share one workspace lock.
             Release it before any idempotent replay. *)
          let admit publish =
            let* existing = locked_lookup () in
            match existing with
            | Some accepted -> Ok (fun () -> `Existing accepted)
            | None ->
                let* () = Store.confirm_fresh_request config ~request_id
                  |> Result.map_error (fun detail -> Broadcast_dependency_unavailable detail) in
                let+ project = publish () in
                fun () -> `Published (project ()) in
          let* outcome =
            with_broadcast_submission ~admit ~request_id ?explicit_mention ~fleet_delivery ~audience
              ~on_committed:(fun () -> signal_exact_request operation Row_visible)
              config ~from_agent ~content in
          match outcome with
          | `Published delivery | `Existing (Deferred_outbox (_, delivery)) -> Ok delivery
          | `Existing (Committed_broadcast (message, delivery)) ->
              signal_exact_request operation Row_visible;
              replay message delivery)
  in
  send ~row_visible:false

let broadcast_once ?fleet_delivery ~request_id config ~from_agent ~content =
  broadcast_once_internal ?fleet_delivery ~request_id config ~from_agent ~content

let broadcast_once_to_keeper ~request_id ~recipient config ~from_agent ~content =
  broadcast_once_internal ~explicit_mention:recipient ~fleet_delivery:Immediate_fleet
    ~request_id config ~from_agent ~content

let broadcast_to_keepers config ~from_agent ~content ~recipients =
  List.map
    (fun ({ keeper; request_id } : keeper_recipient) ->
       let result =
         try
           broadcast_once_to_keeper ~request_id ~recipient:keeper config
             ~from_agent ~content
         with
         | Eio.Cancel.Cancelled _ as exn -> raise exn
         | exn ->
           Error (Broadcast_dependency_unavailable (Printexc.to_string exn))
       in
       { keeper; request_id; result })
    recipients

module For_testing = struct
  let replace_on_exact_request_wait handler = Atomic.exchange on_exact_request_wait handler
  let replace_on_broadcast_mention handler =
    Atomic.exchange on_broadcast_mention handler

  let replace_write_json_commit handler = Atomic.exchange write_json_commit handler
end
