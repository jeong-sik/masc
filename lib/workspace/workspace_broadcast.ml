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

type mention_outbox_quarantine_reason =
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
let routing_for_delivery (message : Masc_domain.message) =
  match message.routing, message.sender_origin with
  | Routing_unrecorded, Some _ -> Resolve_mentions []
  | Routing_unrecorded, None | (Resolve_mentions _ | Exact_keeper), _ -> message.routing
;;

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

let message_file config (message : Masc_domain.message) =
  Filename.concat (messages_dir config)
    (Printf.sprintf
       "%09d_%s_%s%s"
       message.seq
       (safe_filename message.from_agent)
       message.request_id
       committed_message_suffix)

let mention_outbox_dirname = "message-mention-outbox"

let mention_outbox_dir config =
  Filename.concat (masc_dir config) mention_outbox_dirname

let mention_outbox_quarantine_dirname = "message-mention-outbox-quarantine"

let mention_outbox_quarantine_dir config =
  Filename.concat (masc_dir config) mention_outbox_quarantine_dirname

let outbox_filename request_id = request_id ^ ".json"

let mention_outbox_file config request_id =
  Filename.concat (mention_outbox_dir config) (outbox_filename request_id)

let delete_outbox_marker config request_id =
  let path = mention_outbox_file config request_id in
  match key_of_path config path with
  | Some key ->
    (match backend_delete config ~key with
     | Error error -> Error (Backend_types.show_error error)
     | Ok _ ->
       (try
          if should_dual_write_local config && Sys.file_exists path
          then Sys.remove path;
          Ok ()
        with
        | Eio.Cancel.Cancelled _ as exn -> raise exn
        | exn -> Error (Printexc.to_string exn)))
  | None ->
    (try
       if Sys.file_exists path then Sys.remove path;
       Ok ()
     with
     | Eio.Cancel.Cancelled _ as exn -> raise exn
     | exn -> Error (Printexc.to_string exn))

let delete_outbox_source config name =
  let path = Filename.concat (mention_outbox_dir config) name in
  match key_of_path config path with
  | Some key ->
    (match backend_delete config ~key with
     | Error error -> Error (Backend_types.show_error error)
     | Ok _ ->
       (try
          if should_dual_write_local config && Sys.file_exists path
          then Sys.remove path;
          Ok ()
        with
        | Eio.Cancel.Cancelled _ as exn -> raise exn
        | exn -> Error (Printexc.to_string exn)))
  | None ->
    (try
       if Sys.file_exists path then Sys.remove path;
       Ok ()
     with
     | Eio.Cancel.Cancelled _ as exn -> raise exn
     | exn -> Error (Printexc.to_string exn))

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
    match
      write_json_commit_result config (message_file config message)
        (message_to_yojson settled)
    with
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
         delete_outbox_marker config message.request_id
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
  delivery_of_message ~audience message
  |> deliver_delivery
  |> persist_delivery_status config message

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
    delete_outbox_marker config message.request_id
    |> Result.iter_error (fun detail ->
      Log.Misc.warn
        "workspace mention settled outbox cleanup failed request_id=%s: %s"
        message.request_id detail);
    None

let outbox_filename_suffix = ".json"
let current_request_id_of_filename name =
  if not (Filename.check_suffix name outbox_filename_suffix) then None
  else
    Filename.chop_suffix name outbox_filename_suffix
    |> Workspace_request_id.of_string
    |> Result.to_option
    |> Option.map Workspace_request_id.to_string

let authoritative_directory_names config directory =
  match key_of_path config directory with
  | None ->
    (try
       if Fs_compat.is_directory directory
       then Ok (Sys.readdir directory |> Array.to_list)
       else Ok []
     with
     | Eio.Cancel.Cancelled _ as exn -> raise exn
     | exn -> Error (Printexc.to_string exn))
  | Some _ when backend_supports_local_dir config.backend ->
    (try
       if Fs_compat.is_directory directory
       then Ok (Sys.readdir directory |> Array.to_list)
       else Ok []
     with
     | Eio.Cancel.Cancelled _ as exn -> raise exn
     | exn -> Error (Printexc.to_string exn))
  | Some key_prefix ->
    let prefix = key_prefix ^ ":" in
    backend_list_keys config ~prefix
    |> Result.map_error Backend_types.show_error
    |> Result.map (List.map (strip_prefix prefix))

let authoritative_outbox_names config =
  authoritative_directory_names config (mention_outbox_dir config)

let read_source_raw config path =
  match key_of_path config path with
  | Some key ->
    (match config.backend with
     | FileSystem _ when Sys.file_exists path ->
       (try Ok (Fs_compat.load_file path) with
        | Eio.Cancel.Cancelled _ as exn -> raise exn
        | exn -> Error (Printexc.to_string exn))
     | Memory _ | FileSystem _ ->
       (match backend_get config ~key with
        | Error error -> Error (Backend_types.show_error error)
        | Ok (Some raw) -> Ok raw
        | Ok None -> Error "authoritative row is missing"))
  | None ->
    (try
       if Sys.file_exists path
       then Ok (Fs_compat.load_file path)
       else Error "local row is missing"
     with
     | Eio.Cancel.Cancelled _ as exn -> raise exn
     | exn -> Error (Printexc.to_string exn))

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
    delete_outbox_source config name
    |> Result.map_error (fun error -> "quarantine source delete failed: " ^ error)
    |> Result.map (fun () ->
      { source_name = name; quarantine_name; reason; detail; raw_sha256 })

let validate_current_message_schema config =
  match authoritative_directory_names config (messages_dir config) with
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
        match read_source_raw config path with
        | Error detail -> Some { source_name = name; kind = Message_row_unreadable; detail }
        | Ok raw ->
          (match Safe_ops.parse_json_safe ~context:"workspace message schema preflight" raw with
           | Error detail ->
             Some { source_name = name; kind = Message_row_malformed_json; detail }
           | Ok json ->
             (match message_of_yojson json with
              | Ok _ -> None
              | Error detail ->
                Some { source_name = name; kind = Message_row_incompatible; detail })))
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

let mention_delivery_mutex = Cross_context_mutex.create ()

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
              (Filename.concat directory (outbox_filename message.request_id)) with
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
          else Cross_context_mutex.with_lock mention_delivery_mutex decide
      | Error _ ->
          (* A legacy passive row has no current identity in either place.
             A current filename with somebody else's body is disputed. *)
          let stem = Filename.chop_suffix name committed_message_suffix in
          let current =
            match String.rindex_opt stem '_' with
            | None -> false
            | Some i ->
                let id = String.sub stem (i + 1) (String.length stem - i - 1) in
                Result.is_ok (Workspace_request_id.of_string id)
          in
          if message.mention_delivery = Mention_passive && not current
          then expire () else `Unconfirmed

type committed_message_failure =
  | Committed_message_unavailable of string
  | Committed_message_corrupt of string

(* [Ok None]: no committed row exists at [path]. *)
let read_committed_message config path
  : (Masc_domain.message option, committed_message_failure) result =
  match key_of_path config path with
  | Some key ->
    (match backend_get config ~key with
     | Error error ->
       Error (Committed_message_unavailable (Backend_types.show_error error))
     | Ok None -> Ok None
     | Ok (Some content) ->
       (match Safe_ops.parse_json_safe ~context:"workspace mention committed row" content with
        | Error detail -> Error (Committed_message_corrupt detail)
        | Ok json ->
          (match message_of_yojson json with
           | Ok message -> Ok (Some message)
           | Error detail -> Error (Committed_message_corrupt detail))))
  | None ->
    (try
       if not (Sys.file_exists path)
       then Ok None
       else
         match read_json_local_result path with
         | Error detail -> Error (Committed_message_unavailable detail)
         | Ok json ->
           (match message_of_yojson json with
            | Ok message -> Ok (Some message)
            | Error detail -> Error (Committed_message_corrupt detail))
     with
     | Eio.Cancel.Cancelled _ as exn -> raise exn
     | exn -> Error (Committed_message_unavailable (Printexc.to_string exn)))

let rematerialize_committed_message config message =
  match
    write_json_commit_result config (message_file config message)
      (message_to_yojson message)
  with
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

let reconcile_pending_mentions_unlocked ?before_seq config =
  let open Result.Syntax in
  let* names = authoritative_outbox_names config in
  let* current, quarantine_receipts =
    names
    |> List.filter (fun name -> Filename.check_suffix name outbox_filename_suffix)
    |> List.fold_left
         (fun result name ->
            let* messages, receipts = result in
            let path = Filename.concat (mention_outbox_dir config) name in
            let* raw =
              read_source_raw config path
              |> Result.map_error (fun detail ->
                Printf.sprintf "workspace mention outbox read failed file=%s: %s" name detail)
            in
            let quarantine reason detail =
              Log.Misc.error
                "workspace mention recovery quarantining file=%s reason=%s detail=%s"
                name
                (mention_outbox_quarantine_reason_to_string reason)
                detail;
              let* receipt =
                quarantine_outbox_source config ~name ~reason ~detail ~raw
              in
              Ok (messages, receipt :: receipts)
            in
            match current_request_id_of_filename name with
            | None -> quarantine Malformed_filename "filename is not a current request id"
            | Some filename_request_id ->
              (match Safe_ops.parse_json_safe ~context:"workspace mention outbox" raw with
               | Error detail -> quarantine Malformed_json detail
               | Ok json ->
                 (match message_of_yojson json with
                  | Error detail -> quarantine Invalid_current_schema detail
                  | Ok (message : Masc_domain.message) when
                      not (String.equal message.request_id filename_request_id) ->
                    quarantine
                      Request_identity_mismatch
                      (Printf.sprintf
                         "filename_request_id=%s payload_request_id=%s"
                         filename_request_id message.request_id)
                  | Ok (message : Masc_domain.message) ->
                    (match before_seq with
                     | Some seq when message.seq >= seq -> Ok (messages, receipts)
                     | Some _ | None -> Ok ((message, name) :: messages, receipts)))))
         (Ok ([], []))
    |> Result.map (fun (messages, receipts) ->
      ( List.sort
          (fun ((left : Masc_domain.message), left_name)
               ((right : Masc_domain.message), right_name) ->
             let by_seq = Int.compare left.seq right.seq in
             if by_seq <> 0 then by_seq else String.compare left_name right_name)
          messages
      , List.rev receipts ))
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
           ((outbox_message : Masc_domain.message), _name) ->
           let target = outbox_message.mention in
           let block scope = match target with
             | None -> blocked_targets
             | Some name ->
                 (name, scope) :: List.filter (fun (other, _) -> not (same_target name other)) blocked_targets
           in
           let committed_path = message_file config outbox_message in
             let committed =
               match read_committed_message config committed_path with
               | Ok None ->
                 rematerialize_committed_message config outbox_message
                 |> Result.map_error (fun detail -> Committed_message_unavailable detail)
               | Ok (Some message) -> Ok message
               | Error failure -> Error failure
             in
             (match committed with
              | Error (Committed_message_unavailable detail) ->
                Log.Misc.error
                  "workspace mention recovery committed read failed request_id=%s: %s"
                  outbox_message.request_id detail;
                ( { report with corrupt_rows = report.corrupt_rows + 1 }
                , block All_routes )
              | Error (Committed_message_corrupt detail) ->
                   Log.Misc.error
                     "workspace mention recovery committed decode failed request_id=%s: %s"
                     outbox_message.request_id detail;
                   ( { report with corrupt_rows = report.corrupt_rows + 1 }
                   , block All_routes )
              | Ok message when
                     not (String.equal message.request_id outbox_message.request_id) ->
                   Log.Misc.error
                     "workspace mention recovery committed identity mismatch outbox_request_id=%s request_id=%s"
                     outbox_message.request_id message.request_id;
                   ( { report with corrupt_rows = report.corrupt_rows + 1 }
                   , block All_routes )
              (* A retry may have bound the committed row while the marker
                 still lacks a route. Only the committed route decides order. *)
              | Ok message when message.mention_delivery = Mention_pending
                  && Option.fold ~none:false
                       ~some:(fun name -> predecessor_blocks ~routing:(routing_for_delivery message) name blocked_targets)
                       target ->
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
  Cross_context_mutex.with_lock mention_delivery_mutex (fun () ->
    Result.map fst (reconcile_pending_mentions_unlocked config))

let deferred_by_predecessor ?before_seq config ~routing target =
  match reconcile_pending_mentions_unlocked ?before_seq config with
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

let broadcast_with_mention ?trace_context ?request_id ?on_committed ~fleet_delivery ~msg_type ~audience ~sender_origin ~workspace_only
    config ~from_agent ~content ~mention ~routing ~deferred_by_predecessor =
  let started_at = Time_compat.now () in
  let observe final_msg_type =
    let elapsed_s = Float.max 0.0 (Time_compat.now () -. started_at) in
    try (Atomic.get Workspace_hooks.workspace_broadcast_observed_fn)
          ~msg_type:final_msg_type ~elapsed_s
    with Eio.Cancel.Cancelled _ as e -> raise e | _ -> ()
  in
  ensure_initialized config;

  let seq = Workspace_state.next_seq config in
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
         Ok
           { delivery with
             mention_delivery = Deferred Workspace_status_unavailable
           ; fanout_state = Fanout_not_started
           })
   | Ok { mirror_error } ->
     Option.iter (fun notify -> notify ()) on_committed;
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
     Ok { delivery with mention_delivery; fanout_state=(match fleet_delivery with
       | Immediate_fleet -> Fanout_finished
       | Deferred_fleet -> Fanout_not_started) })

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
  let* () = match current_request_id_of_filename (request_id ^ ".json") with
    | Some _ -> Ok ()
    | None -> Error (Broadcast_policy_rejected "invalid Broadcast request identity") in
  let lookup () =
    let* names = authoritative_directory_names config (messages_dir config)
      |> Result.map_error (fun detail -> Broadcast_dependency_unavailable detail) in
    let suffix = "_" ^ request_id ^ committed_message_suffix in
    match List.filter (fun name -> Filename.check_suffix name suffix) names with
    | [] -> Ok None
    | [name] ->
        let* message = match read_committed_message config (Filename.concat (messages_dir config) name) with
          | Ok (Some message) -> Ok message
          | Ok None -> Error (Broadcast_dependency_unavailable "committed Broadcast row disappeared")
          | Error (Committed_message_unavailable detail | Committed_message_corrupt detail) ->
              Error (Broadcast_dependency_unavailable detail) in
        if not (String.equal message.request_id request_id
          && String.equal message.from_agent from_agent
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
          Ok (Some (message, {delivery with mention_delivery}))
    | _ -> Error (Broadcast_dependency_unavailable "multiple committed messages share one request identity") in
  lookup ()

let find_mention_outbox_message ~request_id config ~from_agent ~content =
  let audience = Fleet_conversation in
  match read_committed_message config (mention_outbox_file config request_id) with
  | Ok None -> Ok None
  | Error (Committed_message_unavailable detail | Committed_message_corrupt detail) ->
    Error (Broadcast_dependency_unavailable detail)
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

let broadcast_internal ?trace_context ?request_id ?on_committed ?(fleet_delivery=Immediate_fleet) ?(msg_type = Msg_broadcast) ?task_cache_signal
      ?sender_origin ?explicit_mention
      ~audience config ~from_agent ~content =
  ensure_initialized config;
  (* Preserve original content and extract mention tokens before any
     fleet-wide invariant rewrite. Explicit mentions share the recovery lock,
     so sequence assignment, commit, intake materialization, and wake request
     cannot overtake an older explicit mention. Passive fanout remains
     unsynchronized. *)
  let open Result.Syntax in
  let* mention, routing, workspace_only =
    broadcast_addresses ~audience ~sender_origin ~explicit_mention content in
  match rewrite_task_cache_signal config ~msg_type ~task_cache_signal ~content with
  | Error _ as error -> error
  | Ok (content, msg_type) ->
    let run deferred_by_predecessor =
      broadcast_with_mention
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
    (match mention with
     | None -> run None
     | Some target ->
       Cross_context_mutex.with_lock mention_delivery_mutex (fun () ->
         run (deferred_by_predecessor config ~routing target)))

let broadcast ?trace_context ?msg_type ?task_cache_signal ?sender_origin ~audience config ~from_agent ~content =
  broadcast_internal ?trace_context ?msg_type ?task_cache_signal ?sender_origin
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
  | Eio_guard.Eio_fiber -> ignore (Eio.Promise.await operation.ready : exact_request_ready)
  | Eio_guard.Non_eio ->
      Mutex.protect exact_request_operations_mutex (fun () ->
        while Option.is_none operation.readiness do
          Condition.wait operation.ready_condition exact_request_operations_mutex
        done)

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
  let lookup () =
    let needs_route = function
      | Some (Committed_broadcast (m, _) | Deferred_outbox (m, _)) ->
        m.routing = Routing_unrecorded && m.mention_delivery = Mention_pending
      | None -> false
    in
    let* existing = read_existing () in
    if Option.is_none explicit_mention || not (needs_route existing) then Ok existing
    else Cross_context_mutex.with_lock mention_delivery_mutex (fun () ->
      let* current = read_existing () in
      let routing = Exact_keeper in
      let unavailable detail = Broadcast_dependency_unavailable detail in
      match current with
      | Some (Committed_broadcast (m, delivery)) when needs_route current ->
        let* updated = rematerialize_committed_message config {m with routing}
          |> Result.map_error unavailable in
        Ok (Some (Committed_broadcast (updated, {delivery with routing})))
      | Some (Deferred_outbox (m, delivery)) when needs_route current ->
        let updated = {m with routing} in
        let* () = write_outbox_marker config updated |> Result.map_error unavailable in
        Ok (Some (Deferred_outbox (updated, {delivery with routing})))
      | Some (Committed_broadcast _ | Deferred_outbox _) | None -> Ok current)
  in
  let replay (message : Masc_domain.message) delivery =
    (* Each Keeper's transcript projects by the persisted request ID. Replaying
       fills recipients missed by cancellation/restart and deduplicates those
       already written. A passive row proves commit, not completed fanout. *)
    let run (message : Masc_domain.message) delivery =
      match fleet_delivery, message.routing, message.mention_delivery with
      | Deferred_fleet, _, _ -> Ok {delivery with fanout_state=Fanout_not_started}
      | Immediate_fleet, Routing_unrecorded, (Mention_accepted | Mention_rejected) ->
        (* A terminal receipt predating routing is evidence of the previous
           outcome, not permission to dispatch again under today's aliases. *)
        Ok {delivery with fanout_state=Fanout_finished}
      | Immediate_fleet, Routing_unrecorded, (Mention_passive | Mention_pending)
      | Immediate_fleet, (Resolve_mentions _ | Exact_keeper), _ ->
        Ok {delivery with mention_delivery=deliver_committed_mention ~audience config message;
          fanout_state=Fanout_finished} in
    match message.mention with
    | None -> run message delivery
    | Some target -> Cross_context_mutex.with_lock mention_delivery_mutex (fun () ->
        (* A producer may have bound this row since an ordinary retry read
           it. That retry cannot overwrite the newly established route. *)
        let* message, delivery =
          if message.routing <> Routing_unrecorded || message.mention_delivery <> Mention_pending
          then Ok (message, delivery)
          else
            let* current = find_broadcast_message ~recipient:explicit_mention ~request_id
                config ~from_agent ~content in
            match current with
            | Some row -> Ok row
            | None -> Error (Broadcast_dependency_unavailable "Pending broadcast disappeared")
        in
        (* A retry of a queued row cannot overtake an earlier pending
           delivery or reconcile its own outbox entry twice. *)
        let blocked = match message.mention_delivery with
          | Mention_pending ->
            deferred_by_predecessor ~before_seq:message.seq config ~routing:delivery.routing target
          | Mention_passive | Mention_accepted | Mention_rejected -> None in
        match blocked with
        | None -> run message delivery
        | Some reason ->
          Ok { delivery with mention_delivery = Deferred reason; fanout_state = Fanout_not_started }) in
  let key = masc_dir config, request_id in
  let own operation f =
    Fun.protect ~finally:(fun () -> finish_exact_request key operation) f in
  let rec send () =
    let* existing = lookup () in
    match existing with
    | Some (Deferred_outbox (_, delivery)) -> Ok delivery
    | Some (Committed_broadcast (message, delivery)) ->
        (match fleet_delivery with
         | Deferred_fleet -> Ok {delivery with fanout_state=Fanout_not_started}
         | Immediate_fleet -> match admit_exact_request key with
         | Active_request _ -> Ok delivery
         | Own_request operation -> own operation (fun () ->
             signal_exact_request operation Row_visible;
             replay message delivery))
    | None ->
        (match admit_exact_request key with
         | Active_request operation ->
             await_exact_request request_id operation;
             send ()
         | Own_request operation -> own operation (fun () ->
             (* Another process may have committed between our first read and
                admission. Read again before creating any authoritative row. *)
             let* existing = lookup () in
             match existing with
             | Some (Deferred_outbox (_, delivery)) -> Ok delivery
             | Some (Committed_broadcast (message, delivery)) ->
                 signal_exact_request operation Row_visible;
                 replay message delivery
             | None -> broadcast_internal ~request_id ?explicit_mention ~fleet_delivery ~audience
                 ~on_committed:(fun () -> signal_exact_request operation Row_visible)
                 config ~from_agent ~content))
  in
  send ()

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
