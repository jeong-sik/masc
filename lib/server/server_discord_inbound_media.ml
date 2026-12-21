module File = Server_connector_file
module Payload = Keeper_chat_operation_payload

type failure =
  | Binding_changed
  | Discord_unconfigured
  | Original_unavailable
  | Original_mismatch
  | Attachment_missing
  | Invalid_attachment
  | Unsupported_format
  | Duplicate_file of string
  | Store_unavailable
  | Byte_budget_exceeded
  | Download_failed
  | Deadline_exceeded

type loaded = {
  files : Keeper_chat_store.attachment list;
  failures : (string * failure) list;
}

let reason = function
  | Binding_changed -> "Discord channel binding changed"
  | Discord_unconfigured -> "Discord bot is not configured"
  | Original_unavailable -> "the original Discord message could not be read"
  | Original_mismatch -> "Discord returned a different message or author"
  | Attachment_missing -> "the attachment is no longer visible on the original message"
  | Invalid_attachment -> "the file did not match its attachment metadata"
  | Unsupported_format -> "the file format is unsupported or encrypted"
  | Duplicate_file id -> "the same bytes as " ^ id
  | Store_unavailable -> "the file could not be stored"
  | Byte_budget_exceeded -> "the file exceeds the turn's attachment byte budget"
  | Download_failed -> "Discord could not deliver the file bytes"
  | Deadline_exceeded -> "the Discord file read timed out"

let field name = function
  | `Assoc fields -> List.assoc_opt name fields
  | _ -> None

let string_field name value =
  match field name value with Some (`String value) -> Some value | _ -> None

let attachment_url ~channel_id ~attachment_id url =
  let uri = Uri.of_string url in
  let path = Uri.path uri in
  let exact_path =
    match String.split_on_char '/' path with
    | [ ""; "attachments"; channel; attachment; filename ] ->
      let filename = Uri.pct_decode filename in
      String.equal channel channel_id && String.equal attachment attachment_id
      && filename <> "" && filename <> "." && filename <> ".."
      && not (String.contains filename '/' || String.contains filename '\\')
    | _ -> false
  in
  String.for_all (fun c -> Char.code c > 32 && Char.code c <> 127) url
  && Uri.scheme uri = Some "https"
  && Uri.host uri = Some "cdn.discordapp.com"
  && (Uri.port uri = None || Uri.port uri = Some 443)
  && Uri.userinfo uri = None && Uri.fragment uri = None && exact_path
;;

let unavailable requested failure =
  { files = []; failures = List.map (fun (id, _) -> id, failure) requested }

let storage_failure = function
  | Attachment_store.Payload_too_large _ -> Byte_budget_exceeded
  | Unsupported_or_unknown_format _ | Encrypted_document _ | Forbidden_mime _ -> Unsupported_format
  | Empty_payload | Mime_mismatch _ -> Invalid_attachment
  | Invalid_keeper_name _ | Store_io_failed _ -> Store_unavailable

let resolve_impl ~store ~budget ~is_bound ~fetch_original ~fetch_bytes
      ~channel_id ~message_id ~author_id ~requested =
  let open Result.Syntax in
  let original =
    if not (is_bound ()) then Error Binding_changed
    else
      let* message = fetch_original () in
      let observed_author = Option.bind (field "author" message) (string_field "id") in
      if string_field "channel_id" message <> Some channel_id
         || string_field "id" message <> Some message_id
         || observed_author <> Some author_id then Error Original_mismatch
      else
        match field "attachments" message with
        | Some (`List _) ->
          (* An edit may have hidden a file since the initial dispatch. *)
          let _, attachments = Discord_message_body.read message in
          Ok attachments
        | _ -> Error Original_mismatch
  in
  match original with
  | Error failure -> unavailable requested failure
  | Ok attachments ->
    let prepare (id, scope) =
      let* attachment =
        match List.filter (fun a -> string_field "id" a = Some id) attachments with
        | [] -> Error Attachment_missing
        | [ item ] -> Ok item
        | _ -> Error Invalid_attachment
      in
      let* name, size, url =
        match string_field "filename" attachment, field "size" attachment, string_field "url" attachment with
        | Some name, Some (`Int size), Some url
          when String.trim name <> "" && size > 0 && attachment_url ~channel_id ~attachment_id:id url ->
          Ok (name, size, url)
        | _ -> Error Invalid_attachment
      in
      let declared_mime = string_field "content_type" attachment in
      let* expected = Option.to_result ~none:Unsupported_format (File.expected declared_mime) in
      Ok (expected, fun budget ->
        let* () =
          if size > File.left_for budget expected then Error Byte_budget_exceeded
          else if not (is_bound ()) then Error Binding_changed
          else Ok ()
        in
        let* bytes = fetch_bytes ~max_bytes:size url in
        let* () =
          if String.length bytes <> size then Error Invalid_attachment
          else if not (is_bound ()) then Error Binding_changed
          else Ok ()
        in
        let* held = Option.to_result ~none:Unsupported_format (File.observed bytes) in
        let* () =
          match scope, held with
          | Payload.Image_only, (File.Document | Audio | Video) -> Error Invalid_attachment
          | Image_only, Image | Supported_file, _ -> Ok ()
        in
        let max_bytes = File.left_for budget held in
        if size > max_bytes then Error Byte_budget_exceeded
        else
          let* meta =
            File.store ~store ~held ~created_by:author_id ~max_bytes ?declared_mime ~filename:name bytes
            |> Result.map_error storage_failure
          in
          Ok (Keeper_chat_attachment.of_meta ~name:(Some name) meta))
    in
    let jobs =
      List.map (fun ((id, _) as item) ->
        match prepare item with
        | Error reason -> id, File.Document, (fun _ -> Error reason)
        | Ok (kind, read) -> id, kind, read)
        requested
    in
    let files, failures =
      File.collect ~budget ~kind:(fun (_, kind, _) -> kind)
        ~read:(fun budget (id, _, read) -> id, read budget)
        ~duplicate:(fun prior -> Duplicate_file prior) jobs
    in
    if not (is_bound ()) then unavailable requested Binding_changed
    else { files; failures }
;;

let load ~base_path ~clock ~keeper_name (source : Keeper_chat_operation_payload.decoded_source) =
  let requested =
    List.filter_map
      (function
        | Payload.Discord_file { attachment_id; scope } -> Some (attachment_id, scope)
        | Keeper_chat_operation_payload.Slack_file _ -> None)
      source.connector_attachments
  in
  match requested, source.continuation_channel with
  | [], _ -> { files = []; failures = [] }
  | _, Keeper_continuation_channel.Discord
      { guild_id; channel_id; parent_channel_id; reply_to_message_id = Some message_id;
        user_id = author_id; _ } ->
    (match Env_config_discord.bot_token_opt () with
     | None -> unavailable requested Discord_unconfigured
     | Some token ->
       let same_workspace =
         try String.equal (Unix.realpath base_path) (Unix.realpath (Env_config_core.base_path ()))
         with Unix.Unix_error _ -> false
       in
       let deadline = Eio.Time.now clock +. Masc_http_client.default_request_timeout_sec in
       let within_deadline run =
         let remaining = deadline -. Eio.Time.now clock in
         if remaining <= 0. then Error Deadline_exceeded
         else
           try Eio.Time.with_timeout_exn clock remaining run
           with Eio.Time.Timeout -> Error Deadline_exceeded
       in
       let fetch_original () = within_deadline (fun () ->
         let open Result.Syntax in
         let snowflake id =
           Discord_rest_client.snowflake_of_string id
           |> Result.map_error (fun _ -> Original_mismatch)
         in
         let* channel_id = snowflake channel_id in
         let* message_id = snowflake message_id in
         Discord_rest_client.get_message ~clock ~token ~channel_id ~message_id ()
         |> Result.map_error (fun _ -> Original_unavailable))
       in
       let fetch_bytes ~max_bytes url = within_deadline (fun () ->
         match Masc_http_client.get_sync ~clock ~max_body_bytes:max_bytes ~url ~headers:[] () with
         | Ok (200, bytes) -> Ok bytes
         | Ok _ | Error _ -> Error Download_failed)
       in
       let is_bound () =
         same_workspace
         && match Channel_gate_discord_state.resolve_keeper_for_recorded_channel_result
                    ~channel_id ~parent_channel_id ~guild_id with
            | Ok (Some binding) -> String.equal binding.keeper_name keeper_name
            | Ok None | Error _ -> false
       in
       resolve_impl ~store:(Attachment_store.create ~base_path) ~budget:(File.full_budget ())
         ~is_bound ~fetch_original ~fetch_bytes ~channel_id ~message_id ~author_id ~requested)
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
  let resolve ~base_path ~max_bytes ~is_bound ~fetch_original ~fetch_bytes
      ~channel_id ~message_id ~author_id ~requested =
    resolve_impl ~store:(Attachment_store.create ~base_path) ~budget:(File.capped ~max_bytes)
      ~is_bound ~fetch_original ~fetch_bytes ~channel_id ~message_id ~author_id ~requested
end
