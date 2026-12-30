module Payload = Keeper_chat_operation_payload
module File = Keeper_connector_file

type failure =
  | Not_a_slack_turn
  | Token_unavailable of string
  | Details_unavailable of string
  | No_download_url
  | Encrypted_document
  | Invalid_file
  | Stored_format_conflict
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
  | Encrypted_document -> "the document is password-protected"
  | Invalid_file -> "the file is empty or does not match the declared type"
  | Stored_format_conflict -> Attachment_store.put_error_to_string Attachment_store.Stored_format_conflict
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
let present = function
  | Some value when String.trim value <> "" -> Some value
  | Some _ | None -> None

let slack_file_of_object (file : Slack_file_object.t) : Payload.slack_file =
  { file_id = file.if_id
  ; name = present file.if_name
  ; mimetype = present file.if_mimetype
  ; size =
      (match file.if_size with
       | Some bytes when bytes >= 0 -> Some bytes
       | Some _ | None -> None)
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
    (match Option.map Attachment_store.normalize_mime_header mime with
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
  | Some content_type -> String.equal (Attachment_store.normalize_mime_header content_type) "text/html"
;;

(* Operations carry no private URL. Resolve the original file or HEIC
   preview by ID through [files.info] at turn time. *)
let resolve_details ~token ~describe (file : Payload.slack_file) =
  match reading_of_declared file.mimetype with
  | Skip -> Ok (file, None, None)
  | Slack_preview ->
    let open Result.Syntax in
    let* described = describe ~token ~file_id:file.file_id in
    Ok (file, None, present described.Slack_file_object.if_preview_url)
  | Original _ ->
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
    Ok
      ( { details with size; name; mimetype }
      , present (Slack_file_object.download_url described)
      , present described.if_preview_url )
;;

(* Every file of a message shares one deadline, and one video may take all
   of it. So the turn reads the rest first, then the sounds, then the
   videos; files of one kind keep the order they were posted in. *)
let reading_kind (file : Payload.slack_file) =
  match reading_of_declared file.mimetype with
  | Original kind -> kind
  | Slack_preview | Skip -> File.Image
;;

let resolve ~retention ~token ~describe ~download ~store ~created_by (files : Payload.slack_file list) =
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
      | Ok answer when not (Slack_file_object.access_permits_read answer) ->
        Error (Details_unavailable "files.info did not confirm visibility")
      | (Ok _ | Error _) as answer -> answer
    in
    let collect_file budget ~url ~preview_url (file : Payload.slack_file) =
      let fail error = Error error in
      (* Downloads [url], whose size Slack may have given, within what the
         expected kind has left. The store verifies the actual kind before
         retaining anything. *)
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
                store bytes))
      in
      let keep ?declared_mime ?filename source bytes =
        match
          File.store ~store ~budget ~source ~created_by ~retention ?declared_mime ?filename bytes
        with
        | Error (Attachment_store.Payload_too_large { actual; maximum }) ->
          fail (Over_message_budget { size = Some actual; left = maximum })
        | Error (Unsupported_or_unknown_format _ | Forbidden_mime _) ->
          fail (match source with File.Preview -> No_preview_image | Original _ -> Unreadable_format)
        | Error Attachment_store.Stored_format_conflict -> fail Stored_format_conflict
        | Error (Empty_payload | Mime_mismatch _) -> fail Invalid_file
        | Error (Encrypted_document _) -> fail Encrypted_document
        | Error ((Invalid_metadata _ | Invalid_keeper_name _ | Store_io_failed _) as error) ->
          fail (Not_stored (Attachment_store.put_error_to_string error))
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
         (match url with
          | None -> fail No_download_url
          | Some url ->
            fetch ~size:file.size ~expected ~url
              (keep ?declared_mime:file.mimetype ?filename:file.name (File.Original expected)))
       | Slack_preview ->
         (* The preview is not the HEIC bytes, so neither the declared type,
            the file's size nor its name describes it; the store names it
            from its bytes, and the turn shows the person's name for it. *)
         (match preview_url with
          | None -> fail No_preview_image
          | Some url ->
            fetch ~size:None ~expected:File.Image ~url (keep File.Preview)))
    in
    let read budget event_file =
      match resolve_details ~token ~describe event_file with
      | Error failure -> event_file, Error failure
      | Ok (file, url, preview_url) -> file, collect_file budget ~url ~preview_url file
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
    | Not_a_slack_turn | No_download_url | Unreadable_format | Stored_format_conflict | No_preview_image
    | Encrypted_document | Invalid_file
    | Size_mismatch | Deadline_exceeded | Login_page | Over_message_budget _ | Same_bytes_as _ -> ""
  in
  Log.Server.warn "slack inbound file not read (keeper=%s file=%s mimetype=%s): %s" keeper_name
    file.file_id
    (Option.value file.mimetype ~default:"none")
    (reason failure ^ detail)
;;

type inspection_error =
  | Lookup_failed of Slack_rest_client.error
  | Invalid_details of failure

let requests ~clock =
  (* One deadline for every file of the message, as Discord's loader
     keeps, so a slow file cannot hold the turn once per file. It starts
     with the first request: waiting for the app's token spends none. *)
  let deadline =
    lazy (Eio.Time.now clock +. Env_config_slack.download_deadline_sec ())
  in
  let within_deadline ~expired request =
    let remaining = Lazy.force deadline -. Eio.Time.now clock in
    if remaining <= 0. then Error expired else request ~timeout_sec:remaining
  in
  let describe ~authorize ~token ~file_id =
    within_deadline ~expired:(Invalid_details Deadline_exceeded) (fun ~timeout_sec ->
      Slack_rest_client.files_info ~authorize ~clock ~timeout_sec ~token ~file_id ()
      |> Result.map_error (fun error -> Lookup_failed error))
  in
  let download ~authorize ~token ~url ~max_bytes =
    within_deadline ~expired:Deadline_exceeded (fun ~timeout_sec ->
      match Slack_rest_client.download_private_file ~authorize
              ~clock ~timeout_sec ~token ~url ~max_bytes () with
      | Ok file when authorize () -> Ok file
      | Ok _ -> Error (Token_unavailable (request_error Slack_rest_client.Delivery_withdrawn))
      | Error error -> Error (Download_failed (request_error error)))
  in
  describe, download
;;

let download_files ~base_path ~clock ~token ~authorize ~created_by ~retention files =
  let describe, download = requests ~clock in
  resolve ~retention ~token
    ~describe:(fun ~token ~file_id ->
      describe ~authorize:(authorize token) ~token ~file_id
      |> Result.map_error (function
        | Lookup_failed error -> Details_unavailable (request_error error)
        | Invalid_details failure -> failure))
    ~download:(fun ~token -> download ~authorize:(authorize token) ~token)
    ~store:(Attachment_store.create ~base_path) ~created_by files
;;

type inspection =
  { uploader : Outside_text_writer.identity
  ; metadata : Yojson.Safe.t
  ; read : authorize_writer:(unit -> bool) -> (Keeper_chat_store.attachment, failure) result
  }

(* A stub from a block or Slack Connect can gain a creator. An
   already named creator cannot become somebody else on refresh. *)
let consistent_creator (listed : Slack_file_object.t) (current : Slack_file_object.t)
      (uploader : Outside_text_writer.identity) =
  let verified_team = match uploader with
    | Slack_account (workspace, _) -> workspace
    | Discord_account _ | Masc_person _ | Operator_console | Bot_app _
    | Web_domain _ | Addon_output _ | Workspace | Unknown_writer -> None
  in
  match listed.if_creator, current.if_creator with
  | None, (Some _ | None) | Some _, None -> true
  | Some (Bot a), Some (Bot b) -> String.equal a b
  | Some (User a), Some (User b) ->
    String.equal a.user_id b.user_id
    && (match a.team_id, (match b.team_id with Some _ as team -> team | None -> verified_team) with
        | Some a, Some b -> String.equal a b
        | None, (Some _ | None) | Some _, None -> true)
  | Some (User _), Some (Bot _) | Some (Bot _), Some (User _) -> false
;;

let inspect ~base_path ~keeper_name ~token ~file_writer ~describe ~download (listed : Slack_file_object.t) =
  let open Result.Syntax in
  let* (details : Slack_file_object.t) = describe ~token ~file_id:listed.if_id in
  if not (String.equal listed.if_id details.if_id)
  then Error (Invalid_details (Details_unavailable "files.info returned a different file"))
  else
    let uploader = file_writer details in
    let* () =
      if consistent_creator listed details uploader then Ok ()
      else Error (Invalid_details (Details_unavailable "files.info returned a different creator"))
    in
    let read ~authorize_writer =
      match uploader with
      | Outside_text_laws.Slack_account (Some _, created_by) when authorize_writer () ->
        let result =
          resolve ~retention:(Ephemeral { keeper = keeper_name }) ~token:(fun () -> Ok token)
            ~describe:(fun ~token:_ ~file_id:_ -> Ok details)
            ~download:(download ~authorize:authorize_writer)
            ~store:(Attachment_store.create ~base_path) ~created_by [slack_file_of_object listed] in
        (match result.files, result.failures with
         | [file], [] -> Ok file
         | _, (_, failure) :: _ -> Error failure
         | ([] | _ :: _ :: _), [] -> Error (Not_stored "unexpected Slack upload count"))
      | Slack_account _ | Discord_account _ | Masc_person _ | Operator_console | Bot_app _
      | Web_domain _ | Addon_output _ | Workspace | Unknown_writer ->
        Error (Token_unavailable "unverified Slack upload")
    in
    let metadata =
      if Slack_file_object.access_permits_read details
      then Slack_file_object.display_json ~fallback:listed details
      else Slack_file_object.display_json listed in
    Ok { uploader; metadata; read }
;;

let inspect_file ~base_path ~clock ~keeper_name ~token ~authorize ~file_writer listed =
  let describe, download = requests ~clock in
  inspect ~base_path ~keeper_name ~token ~file_writer ~describe:(describe ~authorize)
    ~download:(fun ~authorize:writer -> download ~authorize:(fun () -> authorize () && writer ()))
    listed
;;

let load_files ~base_path ~clock ~keeper_name (source : Payload.decoded_source) =
  match slack_files source with
  | [] -> { files = []; failures = [] }
  | _ :: _ as files ->
    (match source.continuation_channel with
     | Keeper_continuation_channel.Slack { user_id; _ } ->
       let token () =
         Slack_apps.await_delivery_token ~clock ~keeper_name
         |> Result.map_error Slack_app.token_error_to_string
       in
       let authorize token =
         Slack_sender_access.authorize_read ~keeper:keeper_name ~token source.continuation_channel
       in
       download_files ~base_path ~clock ~token ~authorize ~retention:Durable ~created_by:user_id files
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
  let inspect = inspect
  let resolve = resolve ~retention:Durable
end
