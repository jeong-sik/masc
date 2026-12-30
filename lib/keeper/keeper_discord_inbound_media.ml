module File = Keeper_connector_file
module Payload = Keeper_chat_operation_payload

type failure =
  | Binding_changed
  | Discord_unconfigured
  | Original_unavailable
  | Original_mismatch
  | Attachment_missing
  | Invalid_attachment
  | Stored_format_conflict
  | Unsupported_format
  | Duplicate_file of string
  | Store_unavailable
  | Byte_budget_exceeded
  | Download_failed
  | Deadline_exceeded

type file = { id : string; name : string option }

type loaded = {
  files : Keeper_chat_store.attachment list;
  failures : (file * failure) list;
}

let reason = function
  | Binding_changed -> "Discord channel binding changed"
  | Discord_unconfigured -> "Discord bot is not configured"
  | Original_unavailable -> "the original Discord message could not be read"
  | Original_mismatch -> "Discord returned a different message or author"
  | Attachment_missing -> "the attachment is no longer visible on the original message"
  | Invalid_attachment -> "the file did not match its attachment metadata"
  | Stored_format_conflict -> Attachment_store.put_error_to_string Attachment_store.Stored_format_conflict
  | Unsupported_format -> "the file format is unsupported or encrypted"
  | Duplicate_file id -> "the same bytes as " ^ id
  | Store_unavailable -> "the file could not be stored"
  | Byte_budget_exceeded -> "the file exceeds the turn's attachment byte budget"
  | Download_failed -> "Discord could not deliver the file bytes"
  | Deadline_exceeded -> "the Discord file read timed out"

let warning (file, failure) =
  let label =
    match file.name, failure with
    | None, _ | Some _, (Binding_changed | Original_unavailable | Original_mismatch
                          | Discord_unconfigured | Attachment_missing) -> file.id
    | Some name, (Invalid_attachment | Unsupported_format | Stored_format_conflict | Duplicate_file _
                 | Store_unavailable | Byte_budget_exceeded | Download_failed | Deadline_exceeded) ->
      Printf.sprintf "%s (%s)" file.id name
  in
  Printf.sprintf "[Discord file %s unavailable: %s]" label (reason failure)
;;

let field = Connector_choice.Wire.field
let string_field = Connector_choice.Wire.string

let unavailable requested failure =
  { files = []; failures = List.map (fun id -> { id; name = None }, failure) requested }

let storage_failure ~id = function
  | Attachment_store.Payload_too_large _ -> Byte_budget_exceeded
  | Unsupported_or_unknown_format _ | Encrypted_document _ | Forbidden_mime _ -> Unsupported_format
  | Attachment_store.Stored_format_conflict -> Stored_format_conflict
  | Empty_payload | Mime_mismatch _ -> Invalid_attachment
  | (Invalid_metadata _ | Invalid_keeper_name _ | Store_io_failed _) as error ->
    Log.Server.warn "Discord file store failed (file=%s): %s" id
      (Keeper_request_failure.sanitize_person_text (Attachment_store.put_error_to_string error));
    Store_unavailable

let original ~is_bound ~fetch_original ~channel_id ~message_id =
  let open Result.Syntax in
  if not (is_bound ()) then Error Binding_changed
  else
    let* message = fetch_original () in
    let author = Option.bind (field "author" message) (string_field "id") in
    if not (is_bound ()) then Error Binding_changed
    else if string_field "channel_id" message <> Some channel_id
         || string_field "id" message <> Some message_id then Error Original_mismatch
    else
      match author, field "attachments" message with
      | Some user, Some (`List _) when Discord_wire.Snowflake.is_valid user ->
        (* An edit may have hidden a file since the initial dispatch. *)
        let _, attachments = Discord_message_body.read message in
        Ok (message, user, attachments)
      | _ -> Error Original_mismatch
;;

let index_by_id attachments =
  let index = Hashtbl.create (List.length attachments) in
  List.iter (fun attachment ->
    let id = (Discord_attachment.metadata attachment).ia_id in
    let unique = if Hashtbl.mem index id then None else Some attachment in
    Hashtbl.replace index id unique) attachments;
  index
;;

let select index id =
  match Hashtbl.find_opt index id with
  | None -> Error Attachment_missing
  | Some (Some item) -> Ok item
  | Some None -> Error Invalid_attachment
;;

let resolve_attachments ~retention ~store ~budget ~is_bound ~fetch_bytes
      ~channel_id ~author_id ~requested index =
  let open Result.Syntax in
  let prepare id =
    let* attachment = select index id in
    let* url, extent = Discord_attachment.download ~channel_id attachment
      |> Option.to_result ~none:Invalid_attachment in
    let declared_mime = (Discord_attachment.metadata attachment).ia_content_type in
    let visible_name =
      Option.bind (Discord_attachment.display_name attachment) (fun name ->
        Attachment_store.sanitize_filename (Observability_redact.redact_text name))
    in
    let file = { id; name = visible_name } in
    match File.expected declared_mime with
    | None -> Ok (file, File.Document, fun _ -> Error Unsupported_format)
    | Some expected -> Ok (file, expected, fun budget ->
      let available = File.left_for budget expected in
      let ceiling = match extent with
        | Discord_attachment.Exact count -> count
        | Within_budget -> available
      in
      let* () =
        if ceiling <= 0 || ceiling > available then Error Byte_budget_exceeded
        else if not (is_bound ()) then Error Binding_changed
        else Ok ()
      in
      let* bytes = fetch_bytes ~max_bytes:ceiling url in
      let size = String.length bytes in
      let* () =
        if not (is_bound ()) then Error Binding_changed
        else match extent with
          | Exact count when size <> count -> Error Invalid_attachment
          | Exact _ | Within_budget ->
            if size = 0 then Error Invalid_attachment
            else if size > ceiling then Error Byte_budget_exceeded
            else Ok ()
      in
      let* meta =
        File.store ~store ~budget ~source:(File.Original expected) ~retention
          ~created_by:author_id ?declared_mime ?filename:visible_name bytes
        |> Result.map_error (storage_failure ~id)
      in
      let name = Option.value visible_name ~default:id in
      Ok (Keeper_chat_attachment.of_meta ~name:(Some name) meta))
  in
  let jobs =
    List.map (fun id ->
      match prepare id with
      | Error reason -> { id; name = None }, File.Document, (fun _ -> Error reason)
      | Ok job -> job)
      requested
  in
  let files, failures =
    File.collect ~budget ~kind:(fun (_, kind, _) -> kind)
      ~read:(fun budget (file, _, read) -> file, read budget)
      ~duplicate:(fun prior -> Duplicate_file prior.id) jobs
  in
  if not (is_bound ()) then unavailable requested Binding_changed
  else { files; failures }
;;

let resolve_impl ~retention ~store ~budget ~is_bound ~fetch_original ~fetch_bytes
      ~channel_id ~message_id ~author_id ~requested =
  match original ~is_bound ~fetch_original ~channel_id ~message_id with
  | Error failure -> unavailable requested failure
  | Ok (_, user, _) when user <> author_id -> unavailable requested Original_mismatch
  | Ok (_, _, attachments) ->
    resolve_attachments ~retention ~store ~budget ~is_bound ~fetch_bytes ~channel_id ~author_id
      ~requested (index_by_id attachments)
;;

let with_requests ~clock ~token ~channel_id ~message_id run =
  (* One deadline for every file of the message. Each request may take
     what is left of it: a request's own limit is shorter, and would end
     a large file however long the setting is. *)
  let deadline = Eio.Time.now clock +. Env_config_discord.download_deadline_sec () in
  let within_deadline run =
    let remaining = deadline -. Eio.Time.now clock in
    if remaining <= 0. then Error Deadline_exceeded
    else
      try Eio.Time.with_timeout_exn clock remaining (fun () -> run ~timeout_sec:remaining)
      with Eio.Time.Timeout -> Error Deadline_exceeded
  in
  let fetch_original () = within_deadline (fun ~timeout_sec ->
    let open Result.Syntax in
    let snowflake id =
      Discord_rest_client.snowflake_of_string id
      |> Result.map_error (fun _ -> Original_mismatch)
    in
    let* channel_id = snowflake channel_id in
    let* message_id = snowflake message_id in
    Discord_rest_client.get_message ~clock ~timeout_sec ~token ~channel_id ~message_id ()
    |> Result.map_error (fun _ -> Original_unavailable))
  in
  let fetch_bytes ~max_bytes url = within_deadline (fun ~timeout_sec ->
    match Masc_http_client.get_sync ~clock ~timeout_sec ~max_body_bytes:max_bytes ~url ~headers:[] () with
    | Ok (200, bytes) -> Ok bytes
    | Ok _ | Error _ -> Error Download_failed)
  in
  run ~fetch_original ~fetch_bytes
;;

type upload =
  { identity : Outside_text_writer.identity
  ; metadata : Yojson.Safe.t
  ; read : authorize:(unit -> bool) -> (Keeper_chat_store.attachment, failure) result
  }

let inspect_impl ~base_path ~keeper_name ~is_bound ~fetch_original ~fetch_bytes
      ~channel_id ~message_id ~file_id =
  let open Result.Syntax in
  let* message, author_id, attachments = original ~is_bound ~fetch_original ~channel_id ~message_id in
  let index = index_by_id attachments in
  let* item = select index file_id in
  let identity = Outside_text_laws.discord_writer
      (Outside_text_writer.discord_author ~bot_user_id:None message) in
  let read ~authorize =
    let allowed () = is_bound () && authorize () in
    let result = resolve_attachments ~retention:(Ephemeral { keeper = keeper_name })
        ~store:(Attachment_store.create ~base_path) ~budget:(File.full_budget ())
        ~is_bound:allowed ~fetch_bytes ~channel_id ~author_id ~requested:[file_id] index in
    match result.files, result.failures with
    | [file], [] -> Ok file
    | _, (_, failure) :: _ -> Error failure
    | ([] | _ :: _ :: _), [] -> Error Invalid_attachment
  in
  Ok { identity; metadata = Discord_message_body.file_metadata item; read }
;;

let inspect ~base_path ~clock ~keeper_name ~token ~is_bound ~channel_id ~message_id ~file_id =
  with_requests ~clock ~token ~channel_id ~message_id @@ fun ~fetch_original ~fetch_bytes ->
  inspect_impl ~base_path ~keeper_name ~is_bound ~fetch_original ~fetch_bytes
    ~channel_id ~message_id ~file_id
;;

let load ~base_path ~clock ~keeper_name (source : Keeper_chat_operation_payload.decoded_source) =
  let requested =
    List.filter_map
      (function
        | Payload.Discord_file { attachment_id } -> Some attachment_id
        | Keeper_chat_operation_payload.Slack_file _ -> None)
      source.connector_attachments
  in
  let route = Keeper_surface_channel.normalize_discord_continuation_channel source.continuation_channel in
  match requested, route with
  | [], _ -> { files = []; failures = [] }
  | _, Keeper_continuation_channel.Discord
      { guild_id; channel_id; parent_channel_id; reply_to_message_id = Some message_id;
        user_id = author_id; _ } ->
    (match Env_config_discord.bot_token_opt () with
     | None -> unavailable requested Discord_unconfigured
     | Some token ->
       let is_bound () =
         Channel_gate_discord_state.current_recipient ~base_path ~keeper_name
           ~channel_id ~parent_channel_id ~guild_id
         && Channel_gate_discord_state.current_installation ~base_path ~token
       in
       with_requests ~clock ~token ~channel_id ~message_id @@ fun ~fetch_original ~fetch_bytes ->
       resolve_impl ~retention:Durable ~store:(Attachment_store.create ~base_path)
         ~budget:(File.full_budget ()) ~is_bound ~fetch_original ~fetch_bytes ~channel_id
         ~message_id ~author_id ~requested)
  (* Only a Discord continuation that names its original message can be read
     back. Every other connector is named so a new one must decide here
     whether its attachments can be read. *)
  | _, ( Keeper_continuation_channel.Discord { reply_to_message_id = None; _ }
       | Keeper_continuation_channel.Dashboard _
       | Keeper_continuation_channel.Slack _
       | Keeper_continuation_channel.Telegram _
       | Keeper_continuation_channel.Imessage _
       | Keeper_continuation_channel.Gate _
       | Keeper_continuation_channel.Keeper _
       | Keeper_continuation_channel.Unrouted _ ) ->
    unavailable requested Original_mismatch
;;

module For_testing = struct
  let inspect = inspect_impl

  let resolve ~base_path ~max_bytes ~is_bound ~fetch_original ~fetch_bytes
      ~channel_id ~message_id ~author_id ~requested =
    resolve_impl ~retention:Durable ~store:(Attachment_store.create ~base_path) ~budget:(File.capped ~max_bytes)
      ~is_bound ~fetch_original ~fetch_bytes ~channel_id ~message_id ~author_id ~requested
end
