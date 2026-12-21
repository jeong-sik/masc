module Payload = Keeper_chat_operation_payload
module File = Server_connector_file

type failure =
  | Not_a_slack_turn
  | Token_unavailable of string
  | Details_unavailable of string
  | No_download_url
  | Unreadable_format
  | No_preview_image
  | Download_failed of string
  | Size_mismatch
  | Deadline_exceeded
  | Login_page
  | Over_message_budget of { size : int option; left : int }
  | Same_bytes_as of string
  | Not_stored of string

let reason = function
  | Not_a_slack_turn -> "the operation is not a Slack turn"
  | Token_unavailable _ -> "this Slack connection is unavailable"
  | Details_unavailable _ -> "Slack did not provide the file details"
  | No_download_url -> "Slack sent no download URL"
  | Unreadable_format -> "not an image, document, text, sound or video file the turn reads"
  | No_preview_image -> "a HEIC/HEIF picture, and Slack gave no preview image of it the model reads"
  | Download_failed _ -> "the file could not be downloaded"
  | Size_mismatch -> "the file size did not match Slack's metadata"
  | Deadline_exceeded -> "the turn's download time ran out"
  | Over_message_budget { size = Some size; left } ->
    Printf.sprintf "%d bytes; the message's limit for this kind of file has %d left" size left
  | Over_message_budget { size = None; left } ->
    Printf.sprintf "the message's limit for this kind of file has %d bytes left" left
  | Same_bytes_as file_id -> "the same bytes as " ^ file_id
  | Login_page -> "Slack answered with a web page (200 text/html), not the file"
  | Not_stored _ -> "the file could not be stored"
;;

type loaded =
  { files : Keeper_chat_store.attachment list
  ; failures : (Payload.slack_file * failure) list
  }

(* A field Slack left blank is [None]. *)
let slack_file_of_object (file : Slack_file_object.t) : Payload.slack_file =
  let present = function
    | Some value when String.trim value <> "" -> Some value
    | Some _ | None -> None
  in
  { file_id = file.if_id
  ; name = present file.if_name
  ; mimetype = present file.if_mimetype
  ; size =
      (match file.if_size with
       | Some bytes when bytes >= 0 -> Some bytes
       | Some _ | None -> None)
  ; url = present (Slack_file_object.download_url file)
  }
;;

(* What the type the event declared lets the turn read. Slack sends
   [application/octet-stream] for a file it cannot name (a .md, a source
   file), and so does an event with no type at all: the store decides those
   from the bytes, bounded as a document. A HEIC or HEIF picture (a phone
   camera's format) is not one the store reads, so the turn reads Slack's
   preview of it. *)
type reading =
  | Original of File.kind
  | Slack_preview
  | Skip

let reading_of_declared mime =
  match File.expected mime with
  | Some kind -> Original kind
  | None ->
    (* Slack supplies a converted preview for images the model cannot read. *)
    (match Option.map File.media_type mime with
     | Some ("image/heic" | "image/heic-sequence" | "image/heif" | "image/heif-sequence") ->
       Slack_preview
     | None | Some _ -> Skip)
;;

(* Slack's own error code, never a response body: a failed request can
   answer with a whole web page. *)
let request_error = function
  | Slack_rest_client.Network failure ->
    "network: " ^ Masc_http_client.failure_to_string failure
  | Slack_rest_client.Http_status { code; body = _ } -> Printf.sprintf "http %d" code
  | Slack_rest_client.Slack_api { error; _ } -> "slack api: " ^ error
  | Slack_rest_client.Delivery_withdrawn -> "Slack delivery no longer authorized"
  | Slack_rest_client.Other detail -> detail
;;

(* Without [files:read], or with a token Slack no longer takes, the private
   URL answers with Slack's sign-in page. The response's own type names it,
   whatever the file was called. *)
let is_web_page = function
  | None -> false
  | Some content_type -> String.equal (File.media_type content_type) "text/html"
;;

(* The bytes are judged before the store keeps them, so a file the turn
   will not hand on leaves nothing behind. Bytes no signature names go to
   the store, which keeps them only as text. *)
let readable_bytes budget bytes =
  match File.observed bytes with
  | None -> Error Unreadable_format
  | Some held ->
    let length = String.length bytes in
    let left = File.left_for budget held in
    if length > left then Error (Over_message_budget { size = Some length; left }) else Ok held
;;

(* An event in a Slack Connect channel names a file by its ID only, and Slack
   says to ask [files.info] for the rest. A file with a URL, or of a type the
   turn does not read, is not asked about. *)
(* A HEIC picture is read through [files.info] anyway, for its preview, so
   only an original asks for the details here. *)
let with_details ~token ~describe (file : Payload.slack_file) =
  match file.url, reading_of_declared file.mimetype with
  | Some _, (Original _ | Slack_preview | Skip) | None, (Slack_preview | Skip) -> Ok file
  | None, Original _ ->
    let open Result.Syntax in
    let* described = describe ~token ~file_id:file.file_id in
    let details = slack_file_of_object described in
    let* size =
      match file.size, details.size with
      | Some a, Some b when a > 0 && b > 0 && a <> b -> Error Size_mismatch
      | Some a, _ when a > 0 -> Ok file.size
      | Some _, _ | None, _ -> Ok details.size
    in
    let name = match file.name with Some _ as name -> name | None -> details.name in
    let mimetype = match details.mimetype with Some _ as mime -> mime | None -> file.mimetype in
    Ok { details with size; name; mimetype }
;;

(* Every file of a message shares one deadline, and one video may take all
   of it. So the turn reads the rest first, then the sounds, then the
   videos; files of one kind keep the order they were posted in. *)
let reading_kind (file : Payload.slack_file) =
  match reading_of_declared file.mimetype with
  | Original kind -> kind
  | Slack_preview | Skip -> File.Image
;;

let resolve ~token ~describe ~download ~store ~created_by (files : Payload.slack_file list) =
  match files with
  | [] -> { files = []; failures = [] }
  | _ :: _ ->
  match token () with
  | Error detail ->
    { files = []; failures = List.map (fun file -> file, Token_unavailable detail) files }
  | Ok token ->
    let describe ~token ~file_id =
      match describe ~token ~file_id with
      | Ok (answer : Slack_file_object.t) when not (String.equal answer.if_id file_id) ->
        Error (Details_unavailable "files.info returned a different file")
      | (Ok _ | Error _) as answer -> answer
    in
    let collect_file budget (file : Payload.slack_file) =
      let fail error = Error error in
      (* Downloads [url], whose size Slack may have given, within what the
         expected kind has left, then judges the bytes; [store] keeps what
         [readable_bytes] let through. *)
      let fetch ~size ~expected ~url store =
        let left = File.left_for budget expected in
        match size with
        | Some size when size > left -> fail (Over_message_budget { size = Some size; left })
        | Some _ | None when left <= 0 -> fail (Over_message_budget { size; left })
        | Some _ | None ->
          (match download ~token ~url ~max_bytes:left with
           | Error failure -> fail failure
           | Ok ({ content_type; _ } : Slack_rest_client.downloaded_file)
             when is_web_page content_type ->
             fail Login_page
           | Ok ({ bytes; _ } : Slack_rest_client.downloaded_file) ->
             (match size with
              | Some expected when expected > 0 && expected <> String.length bytes ->
                fail Size_mismatch
              | Some _ | None ->
                Result.bind (readable_bytes budget bytes) (fun held -> store held bytes)))
      in
      let keep ?declared_mime ?filename held bytes =
        match
          File.store ~store ~held ~created_by ~max_bytes:(File.left_for budget held)
            ?declared_mime ?filename bytes
        with
        | Error error -> fail (Not_stored (Attachment_store.put_error_to_string error))
        | Ok meta ->
          let name =
            match file.name with
            | Some name when String.trim name <> "" -> name
            | Some _ | None -> file.file_id
          in
          Ok (Keeper_chat_attachment.of_meta ~name:(Some name) meta)
      in
      (match reading_of_declared file.mimetype with
       | Skip -> fail Unreadable_format
       | Original expected ->
         (match file.url with
          | None -> fail No_download_url
          | Some url ->
            fetch ~size:file.size ~expected ~url
              (keep ?declared_mime:file.mimetype ?filename:file.name))
       | Slack_preview ->
         (* The preview is not the HEIC bytes, so neither the declared type,
            the file's size nor its name describes it; the store names it
            from its bytes, and the turn shows the person's name for it. *)
         (match describe ~token ~file_id:file.file_id with
          | Error failure -> fail failure
          | Ok (described : Slack_file_object.t) ->
            (match described.if_preview_url with
             | None -> fail No_preview_image
             | Some url ->
               fetch ~size:None ~expected:File.Image ~url (fun held bytes ->
                 match held with
                 | File.Image -> keep held bytes
                 | Document | Audio | Video -> fail No_preview_image))))
    in
    let read budget event_file =
      match with_details ~token ~describe event_file with
      | Error failure -> event_file, Error failure
      | Ok file -> file, collect_file budget file
    in
    let files, failures =
      File.collect ~budget:(File.full_budget ()) ~kind:reading_kind ~read
        ~duplicate:(fun earlier -> Same_bytes_as earlier.file_id) files
    in
    { files; failures }
;;

let slack_files (source : Payload.decoded_source) =
  List.filter_map
    (function
      | Payload.Slack_file file -> Some file
      | Payload.Discord_file _ -> None)
    source.connector_attachments
;;

(* The Keeper reads the reason in its message; the operator reads it here,
   with the type Slack declared. A file's name can say what it holds, so the
   log carries its ID. *)
let log_failure ~keeper_name ((file : Payload.slack_file), failure) =
  let detail =
    match failure with
    | Token_unavailable detail | Details_unavailable detail | Download_failed detail
    | Not_stored detail -> ": " ^ Observability_redact.redact_text detail
    | Not_a_slack_turn | No_download_url | Unreadable_format | No_preview_image
    | Size_mismatch | Deadline_exceeded | Login_page | Over_message_budget _ | Same_bytes_as _ -> ""
  in
  Log.Server.warn "slack inbound file not read (keeper=%s file=%s mimetype=%s): %s" keeper_name
    file.file_id
    (Option.value file.mimetype ~default:"none")
    (reason failure ^ detail)
;;

let load_files ~base_path ~clock ~keeper_name (source : Payload.decoded_source) =
  match slack_files source with
  | [] -> { files = []; failures = [] }
  | _ :: _ as files ->
    (match source.continuation_channel with
     | Keeper_continuation_channel.Slack { channel_id; user_id; _ } ->
       let token () =
         Server_slack_delivery_token.await ~keeper_name
         |> Result.map_error Slack_app.token_error_to_string
       in
       (* One deadline for every file of the message, as Discord's loader
          keeps, so a slow file cannot hold the turn once per file. It starts
          with the first request: waiting for the app's token spends none. *)
       let deadline =
         lazy (Eio.Time.now clock +. Env_config_slack.download_deadline_sec ())
       in
       let within_deadline request =
         let remaining = Lazy.force deadline -. Eio.Time.now clock in
         if remaining <= 0. then Error Deadline_exceeded else request ~timeout_sec:remaining
       in
       let authorize token () =
         Slack_apps.permits_delivery ~keeper_name ~token (fun ~app_workspace ->
           Slack_sender_access.may_post_reply (Runtime_account_access.keeper_access_environment ())
             ~keeper:keeper_name ~app_workspace:(Some app_workspace) source.continuation_channel)
       in
       let describe ~token ~file_id =
         within_deadline (fun ~timeout_sec ->
           Slack_rest_client.files_info ~authorize:(authorize token) ~clock ~timeout_sec ~token ~file_id ()
           |> Result.map_error (fun error -> Details_unavailable (request_error error)))
       in
       let download ~token ~url ~max_bytes =
         within_deadline (fun ~timeout_sec ->
           match Slack_rest_client.download_private_file ~authorize:(authorize token)
                   ~clock ~timeout_sec ~token ~url ~max_bytes () with
           | Ok file when authorize token () -> Ok file
           | Ok _ -> Error (Token_unavailable (request_error Slack_rest_client.Delivery_withdrawn))
           | Error error -> Error (Download_failed (request_error error)))
       in
       resolve ~token ~describe ~download ~store:(Attachment_store.create ~base_path) ~created_by:user_id
         files
     | Keeper_continuation_channel.Dashboard _ | Keeper_continuation_channel.Discord _
     | Keeper_continuation_channel.Telegram _ | Keeper_continuation_channel.Imessage _
     | Keeper_continuation_channel.Gate _ | Keeper_continuation_channel.Keeper _
     | Keeper_continuation_channel.Unrouted _ ->
       { files = []; failures = List.map (fun file -> file, Not_a_slack_turn) files })
;;

let load ~base_path ~clock ~keeper_name source =
  let loaded = load_files ~base_path ~clock ~keeper_name source in
  List.iter (log_failure ~keeper_name) loaded.failures;
  loaded
;;

module For_testing = struct
  let resolve = resolve
end
