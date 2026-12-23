module Http = Http_server_eio

type request = {
  operation_id : Keeper_operation_id.t;
  keeper_name : string;
  chat_id : string;
  content : string;
  files : Keeper_surface_post.discord_files;
}

type origin = {
  channel_id : string;
  message_id : string;
  parent_channel_id : string option;
}

(* Where the answered row sits in the Keeper's conversation, so the reply's
   own row joins that conversation. The receipt does not keep it: once the
   reply is delivered its row is written, and a replay reads that row. *)
type place = { surface : Surface_ref.t; conversation_id : string option }

(* What a delivered reply's row says and who wrote it. A service credential
   names no person, so its reply has no writer. [blocks] are built before the
   reply is admitted, so nothing that builds them runs after the send. *)
type sent = {
  operator : Authz_types.User_id.t option;
  content : string;
  blocks : Keeper_chat_blocks.chat_block list option;
  uploads : string Connector_laws.upload_status -> Connector_upload.t list;
}

type refusal = Binding_changed | Discord_unconfigured | Local_request_refused | Discord_rejected
type outcome = Delivered of string | Refused of refusal | Unknown

type admission = {
  actor : string;
  keeper_name : string;
  chat_id : string;
  digest : string;
  worker : string;
  origin : origin;
}

type receipt = { admission : admission; outcome : outcome option }

let ( let* ) = Result.bind
let unavailable = "Discord reply receipt is unavailable"
let invalid_receipt = Error unavailable
let sha256 text = Agent_core_sha256.(digest_string text |> to_hex)

let canonical_snowflake = Discord_rest_client.is_canonical_snowflake

let string_field name fields =
  match List.assoc_opt name fields with
  | Some (`String value) when String.trim value <> "" -> Ok value
  | _ -> Error ("missing or invalid " ^ name)

let body_fields ~expected = function
  | `Assoc fields when List.sort String.compare (List.map fst fields) = expected -> Ok fields
  | _ -> Error "invalid Discord reply request fields"

(* A reply is text, files with or without text, or one voice message.
   Discord allows no text on a voice message. *)
let content_field ~files fields =
  match List.assoc_opt "content" fields with
  | Some (`String value) ->
    let blank = String.trim value = "" in
    (match (files : Keeper_surface_post.discord_files) with
     | Text_only when blank -> Error "missing or invalid content"
     | Files _ when blank && value <> "" ->
       Error "Discord reply content must be text or empty"
     | Voice_message _ when value <> "" -> Error "A Discord voice message carries no text"
     | Text_only | Files _ | Voice_message _ -> Ok value)
  | Some _ | None -> Error "missing or invalid content"

(* The file fields are optional and read as the Keeper's post tool reads them.
   Every other field is required, and nothing else is accepted. *)
let request_of_json json =
  let* file_fields, json =
    match json with
    | `Assoc fields ->
      let file_fields, rest =
        List.partition
          (fun (name, _) -> List.mem name Keeper_surface_post.discord_file_keys)
          fields
      in
      Ok (file_fields, `Assoc rest)
    | _ -> Error "invalid Discord reply request fields"
  in
  let* fields = body_fields ~expected:["chat_id"; "content"; "keeper_name"; "operation_id"] json in
  let* files = Keeper_surface_post.discord_files_of_fields file_fields in
  let* raw_id = string_field "operation_id" fields in
  let* operation_id = Keeper_operation_id.of_string raw_id in
  let* keeper_name = string_field "keeper_name" fields in
  let* chat_id = string_field "chat_id" fields in
  let* content = content_field ~files fields in
  if not (Keeper_config.validate_name keeper_name) then Error "invalid Keeper name"
  else if not (String.is_valid_utf_8 content) then Error "Discord reply content must be UTF-8"
  else
    let _, tail = Discord_rest_client.split_at_codepoint ~limit:Discord_rest_client.message_content_limit content in
    if tail <> "" then Error "Discord reply exceeds its message length limit"
    else Ok { operation_id; keeper_name; chat_id; content; files }

(* What the receipt compares to tell a retry from a different reply. A text
   reply's digest is the hash of its text. A reply with files has a prefixed
   digest, so it never equals a text reply's; an attachment id names its bytes. *)
let request_digest (request : request) =
  match request.files with
  | Keeper_surface_post.Text_only -> sha256 request.content
  | Keeper_surface_post.Files _ | Keeper_surface_post.Voice_message _ ->
    let body =
      `Assoc
        (("content", `String request.content)
         :: Keeper_surface_post.discord_files_to_fields request.files)
    in
    "files:" ^ sha256 (Yojson.Safe.to_string body)

let external_speaker = function
  | Some { Keeper_chat_store.speaker_authority = External; _ } -> true
  | Some { speaker_authority = (Owner | Keeper | Agent_session); _ } | None -> false

let origin_from_chat ~chat_id (row : Keeper_chat_store.chat_message) =
  if row.id <> chat_id || not (Keeper_chat_store.Role.equal row.role User)
     || not (external_speaker row.speaker)
  then None
  else
    match row.surface, row.external_message_id with
    | ( Some (Surface_ref.Discord { guild_id; channel_id; parent_channel_id; thread_id; _ } as surface)
      , Some message_id ) ->
      let valid_thread =
        match parent_channel_id with
        | None -> thread_id = None
        | Some parent -> canonical_snowflake parent && parent <> channel_id && thread_id = Some channel_id
      in
      if canonical_snowflake channel_id && canonical_snowflake message_id
         && Option.for_all canonical_snowflake guild_id && valid_thread
      then
        Some
          ( { channel_id; message_id; parent_channel_id }
          , guild_id
          , { surface; conversation_id = row.conversation_id } )
      else None
    | None, _ | _, None
    | Some (Dashboard _ | Slack _ | Webhook _ | Agent | Broadcast | Gate _), _ -> None

let observe_origin ~(config : Workspace.config) (request : request) =
  match Keeper_chat_store.load_captured_result ~base_dir:config.base_path
          ~keeper_name:request.keeper_name ~select:(fun row -> String.equal row.id request.chat_id) with
  | Error _ -> Error "The original chat record could not be read"
  | Ok [ captured ] ->
    (match origin_from_chat ~chat_id:request.chat_id
             (Keeper_chat_store.captured_row_message captured) with
     | Some observed -> Ok observed
     | None -> Error "The selected record has no verified Discord reply address")
  | Ok ([] | _ :: _ :: _) -> Error "The original chat record is missing or ambiguous"

(* [guild_id] is the observed row's server, so a server binding answers. The
   receipt does not keep it: only a fresh observation is checked and sent. *)
let binding_allows ~(config : Workspace.config) ~keeper_name ~guild_id origin =
  Channel_gate_discord_state.check_recipient ~base_path:config.base_path ~keeper_name
    ~channel_id:origin.channel_id ~parent_channel_id:origin.parent_channel_id ~guild_id

let field name value = name, `String value
let line fields = Yojson.Safe.to_string (`Assoc fields) ^ "\n"

let admission_line admitted =
  line
    [ field "actor" admitted.actor; field "keeper_name" admitted.keeper_name
    ; field "chat_id" admitted.chat_id; field "digest" admitted.digest; field "worker" admitted.worker
    ; field "channel_id" admitted.origin.channel_id; field "original_message_id" admitted.origin.message_id
    ; "parent_channel_id", (match admitted.origin.parent_channel_id with
      | None -> `Null | Some id -> `String id) ]

let refusal_code = function
  | Binding_changed -> "binding_changed"
  | Discord_unconfigured -> "discord_unconfigured"
  | Local_request_refused -> "local_request_refused"
  | Discord_rejected -> "discord_rejected"

let terminal_line = function
  | Delivered message_id -> line [ field "state" "delivered"; field "message_id" message_id ]
  | Refused reason -> line [ field "state" "refused"; field "reason" (refusal_code reason) ]
  | Unknown -> line [ field "state" "outcome_unknown" ]

let decode_admission json =
  let* fields =
    body_fields
      ~expected:["actor"; "channel_id"; "chat_id"; "digest"; "keeper_name";
                 "original_message_id"; "parent_channel_id"; "worker"] json
  in
  let* actor = string_field "actor" fields in
  let* keeper_name = string_field "keeper_name" fields in
  let* chat_id = string_field "chat_id" fields in
  let* digest = string_field "digest" fields in
  let* worker = string_field "worker" fields in
  let* channel_id = string_field "channel_id" fields in
  let* message_id = string_field "original_message_id" fields in
  let* parent_channel_id =
    match List.assoc_opt "parent_channel_id" fields with
    | Some `Null -> Ok None
    | Some (`String id) when canonical_snowflake id -> Ok (Some id)
    | Some _ | None -> invalid_receipt
  in
  if canonical_snowflake channel_id && canonical_snowflake message_id then
    Ok { actor; keeper_name; chat_id; digest; worker; origin = { channel_id; message_id; parent_channel_id } }
  else invalid_receipt

let decode_outcome = function
  | `Assoc [ "state", `String "delivered"; "message_id", `String id ] when canonical_snowflake id ->
    Ok (Delivered id)
  | `Assoc [ "state", `String "refused"; "reason", `String "binding_changed" ] ->
    Ok (Refused Binding_changed)
  | `Assoc [ "state", `String "refused"; "reason", `String "discord_unconfigured" ] ->
    Ok (Refused Discord_unconfigured)
  | `Assoc [ "state", `String "refused"; "reason", `String "local_request_refused" ] ->
    Ok (Refused Local_request_refused)
  | `Assoc [ "state", `String "refused"; "reason", `String "discord_rejected" ] ->
    Ok (Refused Discord_rejected)
  | `Assoc [ "state", `String "outcome_unknown" ] -> Ok Unknown
  | _ -> invalid_receipt

let decode_receipt contents =
  try
    match String.split_on_char '\n' contents with
    | [""] -> Ok None
    | [ admitted; "" ] ->
      let* admission = decode_admission (Yojson.Safe.from_string admitted) in
      Ok (Some { admission; outcome = None })
    | [ admitted; terminal; "" ] ->
      let* admission = decode_admission (Yojson.Safe.from_string admitted) in
      let* outcome = decode_outcome (Yojson.Safe.from_string terminal) in
      Ok (Some { admission; outcome = Some outcome })
    | _ -> invalid_receipt
  with Yojson.Json_error _ -> invalid_receipt

let receipt_path ~root operation_id =
  Filename.concat (Filename.concat root "discord-operator-replies")
    (sha256 (Keeper_operation_id.to_string operation_id) ^ ".jsonl")

let update ~root ~path decide =
  try
    match Fs_compat.update_owned_private_file_durable_locked_result
            ~owner_uid:(Unix.geteuid ()) ~ownership_root:root path
            (fun file -> decide (decode_receipt file.content)) with
    | Private_file_succeeded result -> result
    | Private_file_failed _ | Private_file_failed_with_cleanup_failure _
    | Private_file_succeeded_with_cleanup_failure _ -> invalid_receipt
  with Unix.Unix_error _ | Sys_error _ -> invalid_receipt

let same_request ~actor (request : request) admission =
  String.equal actor admission.actor && request.keeper_name = admission.keeper_name
  && request.chat_id = admission.chat_id && request_digest request = admission.digest

(* The server holds its workspace's writer lease for its lifetime. A
   worker missing from this process after restart is therefore unresolved. *)
let workers = Hashtbl.create 8
let workers_mu = Mutex.create ()
let register worker = Mutex.protect workers_mu (fun () -> Hashtbl.replace workers worker ())
let unregister worker = Mutex.protect workers_mu (fun () -> Hashtbl.remove workers worker)
let running worker = Mutex.protect workers_mu (fun () -> Hashtbl.mem workers worker)

(* The writer settles the receipt before it removes the live worker. Observe
   both facts while holding the receipt lock so a terminal result cannot be
   mistaken for an abandoned admission. *)
let observe_receipt receipt =
  match receipt.outcome with
  | None when not (running receipt.admission.worker) -> { receipt with outcome = Some Unknown }
  | Some _ | None -> receipt

let inspect ~root ~path =
  try
    match Fs_compat.update_existing_owned_private_file_durable_locked_result
            ~owner_uid:(Unix.geteuid ()) ~ownership_root:root path
            (fun file -> None, Result.map (Option.map observe_receipt) (decode_receipt file.content)) with
    | Private_file_succeeded None -> Ok None
    | Private_file_succeeded (Some result) -> result
    | Private_file_failed _ | Private_file_failed_with_cleanup_failure _
    | Private_file_succeeded_with_cleanup_failure _ -> invalid_receipt
  with Unix.Unix_error _ | Sys_error _ -> invalid_receipt

let public_receipt operation_id { admission; outcome } =
  let state, fields =
    match outcome with
    | Some (Delivered id) -> "delivered", [ field "message_id" id ]
    | Some (Refused reason) -> "refused", [ field "reason" (refusal_code reason) ]
    | None -> "sending", []
    | Some Unknown -> "outcome_unknown", []
  in
  `Assoc
    ([ field "operation_id" (Keeper_operation_id.to_string operation_id)
     ; field "state" state; field "keeper_name" admission.keeper_name
     ; field "chat_id" admission.chat_id; field "channel_id" admission.origin.channel_id
     ; field "original_message_id" admission.origin.message_id ] @ fields)

let outcome_of_send = function
  | Ok id when canonical_snowflake id -> Delivered id
  | Error Discord_rest_client.Delivery_withdrawn -> Refused Binding_changed
  | Error Discord_rest_client.Delivery_unverified -> Refused Local_request_refused
  | Error (Discord_rest_client.Request_refused _) -> Refused Local_request_refused
  | Error error when Discord_rest_client.rejected_before_effect error ->
    Refused Discord_rejected
  | Ok _
  | Error
      Discord_rest_client.(Discord_api _ | Http_status _ | Network _ | Rate_limited _ | Other _)
    -> Unknown

let settle ~root ~path worker outcome =
  update ~root ~path (function
    | Ok (Some { admission; outcome = None }) when admission.worker = worker ->
      Some (terminal_line outcome), Ok ()
    | Ok (Some _ | None) | Error _ -> None, invalid_receipt)

(* One request for the whole operator reply. A timeout after dispatch
   leaves its outcome unknown, so an operator refresh cannot send it again. *)
let send_once ~clock ~content ~attachments origin =
  match Env_config_discord.bot_token_opt () with
    | None -> Refused Discord_unconfigured
    | Some token ->
      let channel_id = origin.channel_id and reply_to_message_id = origin.message_id in
      (match (attachments : Channel_gate_discord_state.post_attachments option) with
       | None ->
         Discord_rest_client.send_message ~clock ~token ~channel_id
           ~reply_to_message_id ~content ~nonce:(Discord_rest_client.fresh_nonce ()) ()
       | Some (Uploads (first, rest)) ->
         Discord_rest_client.send_files ~clock ~token ~channel_id ~reply_to_message_id
           ?content:(if content = "" then None else Some content)
           ~nonce:(Discord_rest_client.fresh_nonce ()) ~files:(first, rest) ()
       | Some (Voice clip) ->
         Discord_rest_client.send_voice_message ~clock ~token ~channel_id
           ~reply_to_message_id ~clip ())
      |> outcome_of_send

(* The same files the Keeper may post: each readable by the Keeper whose
   conversation is answered, and read before the reply is admitted. *)
let prepare_files ~base_path ~reply_to_message_id (request : request) =
  let files = request.files in
  let* () = Keeper_discord_post_files.held ~base_path ~keeper:request.keeper_name files in
  let* approved =
    match Keeper_post_uploads.discord_ids files with
    | [] -> Ok Keeper_post_uploads.positional
    | ids ->
      let redaction = Keeper_secret_redaction.snapshot ~base_path ~keeper_name:request.keeper_name in
      Keeper_post_uploads.capture ~base_path ~redact:(Keeper_secret_redaction.redact_text redaction) ids
  in
  let* () = Keeper_discord_post_files.validate_uploads ~approved ~base_path ~content:request.content
    ~reply_to_message_id ~mention_user_ids:[] files in
  let* attachments = Keeper_discord_post_files.prepare ~approved ~base_path files in
  let* () = match attachments with
    | Some (Channel_gate_discord_state.Voice clip) ->
      Discord_rest_client.preflight_voice_message ~reply_to_message_id clip
    | Some (Uploads _) | None -> Ok ()
  in
  Ok attachments

(* The files a reply uploads, as its conversation row keeps them. *)
let sent_file_blocks attachments =
  List.map
    (fun upload ->
       Keeper_chat_blocks.sent_file ~name:(Discord_rest_client.upload_filename upload)
         ~mime_type:(Discord_rest_client.upload_media_type upload)
         ~size_bytes:(Discord_rest_client.upload_byte_size upload))
    (Keeper_discord_post_files.sent_files attachments)

(* Says that a reply's receipt settled, naming only the Keeper and the
   operation: the receipt itself is readable by its admitting actor alone.
   The server publishes it to the observers of [base_path]'s workspace. *)
let announce_settled ~base_path ~keeper_name ~operation_id =
  Dashboard_observation_commit.written ~base_path
    ~scope:(`Operation { keeper_name; operation_id = Keeper_operation_id.to_string operation_id })
    `Discord_reply

(* A delivered reply joins the Keeper's conversation as the row its account
   posted, named by the reply's operation. One operation has one row: a second
   delivery under the same operation ID, which needs its receipt to have been
   lost, gets the first row back. The activity timeline reads the reply's text
   from that row. A row that could not be written leaves the activity without
   a source; the reply was still delivered. *)
let record_delivered ~base_path ~keeper_name ~operation_id place sent =
  let appended =
    let* operation_id =
      Keeper_chat_delivery_identity.Request_id.of_string (Keeper_operation_id.to_string operation_id)
    in
    Keeper_chat_store.append_operator_reply_once ~base_dir:base_path ~keeper_name ~operation_id
      ?operator:sent.operator ~content:sent.content ~surface:place.surface
      ?conversation_id:place.conversation_id ?blocks:sent.blocks ()
  in
  match appended with
  | Ok (Keeper_chat_store.Appended { row_id } | Keeper_chat_store.Already_present { row_id }) ->
    Some (External_activity.Posted_message { message_id = row_id })
  | Error detail ->
    Log.Server.warn "Discord operator reply was sent but its conversation row was not written: %s"
      detail;
    None

let dispatch ~sw ~root ~base_path ~path ~operation_id ~guild_id ~place ~sent admission send =
  let worker = admission.worker in
  let notify = External_activity_capture.chat ~base_path ~keeper:admission.keeper_name
      ~key:(Keeper_operation_id.to_string operation_id) (Discord { guild_id }) in
  if Option.is_some (Eio.Switch.get_error sw) then (
    unregister worker;
    false)
  else
    let store outcome =
      let source, result =
        match outcome with
        | Delivered _ ->
          ( record_delivered ~base_path ~keeper_name:admission.keeper_name ~operation_id place sent
          , External_activity.Confirmed )
        | Refused _ -> None, Not_sent
        | Unknown -> None, Unconfirmed
      in
      let uploads = sent.uploads (match outcome with
        | Delivered id -> Connector_laws.Shared id
        | Refused _ -> Unshared
        | Unknown -> Share_unknown) in
      notify ?source ~uploads (External_activity.Reply result);
      match settle ~root ~path worker outcome with
      | Ok () -> ()
      | Error _ -> Log.Server.warn "Discord operator reply terminal receipt unavailable"
    in
    let started = Atomic.make false in
    try
      Eio.Fiber.fork ~sw (fun () ->
        Atomic.set started true;
        (* Announced once the worker is gone, so a read the announcement prompts
           sees the stored outcome, or [outcome_unknown] when storing it failed.
           [announce_settled] does not raise. *)
        Fun.protect
          ~finally:(fun () ->
            unregister worker;
            announce_settled ~base_path ~keeper_name:admission.keeper_name ~operation_id)
          (fun () ->
          match send () with
          | outcome -> Eio.Cancel.protect (fun () -> store outcome)
          | exception (Eio.Cancel.Cancelled _ as cancel) ->
            Eio.Cancel.protect (fun () -> store Unknown);
            raise cancel
          | exception _ -> Eio.Cancel.protect (fun () -> store Unknown)));
      if (not (Atomic.get started)) && Option.is_some (Eio.Switch.get_error sw) then (
        unregister worker;
        false)
      else true
    with exn ->
      if not (Atomic.get started) then unregister worker;
      raise exn

let error status detail = status, `Assoc [field "error" detail]
let storage_error = error `Service_unavailable unavailable
let conflict = error `Conflict "The operation ID belongs to a different Discord reply"

let send_response ~sw ~root ~base_path ~actor ~operator ~resolve_origin ~is_current ~send json =
  match request_of_json json with
  | Error detail -> error `Bad_request detail
  | Ok request ->
    let path = receipt_path ~root request.operation_id in
    let existing receipt =
      if same_request ~actor request receipt.admission
      then `OK, public_receipt request.operation_id receipt
      else conflict
    in
    match inspect ~root ~path with
    | Error _ -> storage_error
    | Ok (Some receipt) -> existing receipt
    | Ok None ->
      let check ((origin, guild_id, _) as where) =
        is_current ~keeper_name:request.keeper_name ~guild_id origin, where in
      (match Result.map check (resolve_origin request) with
       | Error detail -> error `Conflict detail
       | Ok (Error Discord_rest_client.Unverifiable, _) -> storage_error
       | Ok (Error Withdrawn, _) ->
         error `Conflict "The original Discord conversation is no longer bound to this Keeper"
       | Ok (Ok (), (origin, guild_id, place)) ->
         (* A file that cannot be sent is refused here, so nothing is recorded
            and the operation ID can be sent again. A known operation never
            reaches this: its files are not read twice. *)
         match prepare_files ~base_path ~reply_to_message_id:origin.message_id request with
         | Error detail -> error `Bad_request detail
         | Ok attachments ->
         (* The operation digest and history keep the operator's source.
            A single receipt must still correspond to one Discord message. *)
         let wire_content, wire_attachments =
           let content, files =
             Keeper_discord_post_files.with_figures ~reply_to_message_id:origin.message_id
               ~content:request.content attachments in
           if String_util.utf8_length content > Discord_rest_client.message_content_limit
           then request.content, attachments else content, files
         in
         let files = Option.fold ~none:[] ~some:sent_file_blocks wire_attachments in
         let sent =
           { operator; content = request.content
           ; uploads = Connector_upload.discord_reports ~required:true ~files
           ; blocks =
               Keeper_chat_blocks.with_sent_files
                 ~attachment_ids:(Keeper_post_uploads.discord_ids request.files) request.content
                 files }
         in
         let admission =
           { actor; keeper_name = request.keeper_name; chat_id = request.chat_id
           ; digest = request_digest request; worker = Random_id.uuid_v7 (); origin }
         in
         let receipt = { admission; outcome = None } in
         match Keeper_fs_durable_directory.ensure
                 ~before_prepare:(fun () -> ()) ~before_directory_fsync:(fun _ -> ())
                 ~ownership_root:root (Filename.dirname path) with
         | Error _ -> storage_error
         | Ok lease when not (Keeper_fs_durable_directory.lease_is_current lease) -> storage_error
         | Ok _ ->
           if Option.is_some (Eio.Switch.get_error sw) then storage_error
           else
           (* Once admitted, the worker belongs to the server switch. Request
              cancellation must not leave a live-worker marker without a worker. *)
           Eio.Cancel.protect (fun () ->
             register admission.worker;
             let admitted =
               try update ~root ~path (function
                 | Ok None -> Some (admission_line admission), Ok None
                 | Ok (Some prior) -> None, Ok (Some (observe_receipt prior))
                 | Error _ -> None, invalid_receipt)
               with exn ->
                 unregister admission.worker;
                 raise exn
             in
             match admitted with
             | Error _ -> unregister admission.worker; storage_error
             | Ok (Some prior) -> unregister admission.worker; existing prior
             | Ok None ->
               if dispatch ~sw ~root ~base_path ~path ~operation_id:request.operation_id ~guild_id
                    ~place ~sent admission (fun () ->
                    match is_current ~keeper_name:request.keeper_name ~guild_id origin with
                    | Ok () -> send ~content:wire_content ~attachments:wire_attachments origin
                    | Error Withdrawn -> Refused Binding_changed
                    | Error Unverifiable -> outcome_of_send (Error Discord_rest_client.Delivery_unverified))
               then `Accepted, public_receipt request.operation_id receipt
               else (
                 ignore (settle ~root ~path admission.worker Unknown);
                 storage_error)))

let status_response ~root ~actor json =
  let operation_id =
    let* fields = body_fields ~expected:["operation_id"] json in
    let* value = string_field "operation_id" fields in
    Keeper_operation_id.of_string value
  in
  match operation_id with
  | Error detail -> error `Bad_request detail
  | Ok operation_id ->
    match inspect ~root ~path:(receipt_path ~root operation_id) with
    | Ok (Some receipt) when String.equal actor receipt.admission.actor ->
      `OK, public_receipt operation_id receipt
    | Ok (Some _ | None) -> error `Not_found "Discord reply operation was not observed"
    | Error _ -> storage_error

let handle ~state request reqd make_response =
  let respond (status, json) =
    Http.Response.with_scoped_headers
      [ "cache-control", "no-store"; "referrer-policy", "no-referrer" ]
      (fun () -> Http.Response.json_value ~status ~compress:false ~request json reqd)
  in
  let allow_origin =
    match Server_auth.classify_request_origin
            ~request_authority:(Server_request_authority.current_exn ()) request with
    | Single_origin { admission = Same_origin; _ } -> true
    | Missing_origin -> Httpun.Headers.get_multi request.headers "sec-fetch-site" = []
    | Single_origin { admission = (Allowed_dev_origin | Rejected); _ }
    | Multiple_origins | Malformed_origin -> false
  in
  if not allow_origin then respond (error `Forbidden "Discord reply requires a private operator origin")
  else
    Http.Request.read_body_async_with_limit reqd
      (* One Discord text message, up to ten attachment ids, the JSON encoding and
         the workspace address. File bytes are uploaded separately. *)
      ~max_bytes:(32 * 1024)
      ~on_error:(function
        | Http.Request.Too_large _ -> respond (error `Payload_too_large "Discord reply request is too large")
        | Http.Request.Internal _ -> respond (error `Internal_server_error "Discord reply request was not read"))
      ~on_body:(fun body ->
        let config = Mcp_server.workspace_config state in
        let response =
          try
            match Yojson.Safe.from_string body with
            | `Assoc fields as json when List.mem_assoc "expected_workspace" fields ->
              (match Workspace.validate_expected_workspace ~config json with
               | Ok json -> make_response config json
               | Error reason -> error `Conflict (Workspace.expected_workspace_error_message reason))
            | _ -> error `Bad_request "expected_workspace is required"
          with
          | Yojson.Json_error _ -> error `Bad_request "invalid JSON body"
          | Unix.Unix_error _ | Sys_error _ -> storage_error
        in
        respond response)

(* The person behind the request's credential. It is read here, in the
   request's fiber, where the gate bound the caller. *)
let operator_of_caller () =
  match Server_auth_context.current () with
  | Some { Server_auth_context.caller = { Auth_gate.principal = Authz_types.Principal.Human user_id; _ }; _ } ->
    Some user_id
  | Some { Server_auth_context.caller = { Auth_gate.principal = Authz_types.Principal.Service _; _ }; _ }
  | None -> None

let handle_send ~sw ~clock ~state ~actor request reqd =
  let operator = operator_of_caller () in
  handle ~state request reqd (fun config json ->
    send_response ~sw ~root:(Workspace.masc_dir config) ~base_path:config.base_path ~actor ~operator
      ~resolve_origin:(observe_origin ~config) ~is_current:(binding_allows ~config)
      ~send:(send_once ~clock) json)

let handle_status ~state ~actor request reqd =
  handle ~state request reqd (fun config json ->
    status_response ~root:(Workspace.masc_dir config) ~actor json)

module For_testing = struct
  let reply_place ~chat_id row =
    Option.map
      (fun (_origin, _guild_id, (place : place)) -> place.surface, place.conversation_id)
      (origin_from_chat ~chat_id row)

  let origin_from_chat ~chat_id row =
    Option.map
      (fun (origin, _guild_id, _place) ->
         origin.channel_id, origin.message_id, origin.parent_channel_id)
      (origin_from_chat ~chat_id row)

  (* The answered row's place is the reply's channel, with the conversation
     id the caller names. *)
  let submit ~sw ~root ~base_path ~actor ?operator ?conversation_id ~resolve_origin
      ~binding_allows ~send =
    let resolve_origin (request : request) =
      resolve_origin ~keeper_name:request.keeper_name ~chat_id:request.chat_id
      |> Result.map (fun (channel_id, message_id, parent_channel_id) ->
        let surface =
          Surface_ref.Discord
            { guild_id = None; channel_id; channel_name = None; parent_channel_id
            ; thread_id = Option.map (fun _ -> channel_id) parent_channel_id }
        in
        { channel_id; message_id; parent_channel_id }, None, { surface; conversation_id })
    in
    let is_current ~keeper_name ~guild_id:_ origin =
      Discord_rest_client.permission (binding_allows ~keeper_name ~channel_id:origin.channel_id)
    in
    let send ~content ~attachments origin =
      send ~channel_id:origin.channel_id ~message_id:origin.message_id ~content ~attachments
      |> outcome_of_send
    in
    send_response ~sw ~root ~base_path ~actor ~operator ~resolve_origin ~is_current ~send

  let status = status_response
end
