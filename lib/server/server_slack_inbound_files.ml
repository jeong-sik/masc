module Payload = Keeper_chat_operation_payload

type failure =
  | Not_a_slack_turn
  | Token_unavailable of string
  | Details_unavailable of string
  | No_download_url
  | Unreadable_format
  | No_preview_image
  | Download_failed of string
  | Deadline_exceeded
  | Login_page
  | Over_message_budget of { size : int option; left : int }
  | Same_bytes_as of string
  | Not_stored of string

let reason = function
  | Not_a_slack_turn -> "the operation is not a Slack turn"
  | Token_unavailable detail -> "no Slack token for this channel: " ^ detail
  | Details_unavailable detail -> "Slack did not give the file's details: " ^ detail
  | No_download_url -> "Slack sent no download URL"
  | Unreadable_format -> "not an image, document, text, sound or video file the turn reads"
  | No_preview_image -> "a HEIC/HEIF picture, and Slack gave no preview image of it the model reads"
  | Download_failed detail -> "download failed: " ^ detail
  | Deadline_exceeded -> "the turn's download time ran out"
  | Over_message_budget { size = Some size; left } ->
    Printf.sprintf "%d bytes; the message's limit for this kind of file has %d left" size left
  | Over_message_budget { size = None; left } ->
    Printf.sprintf "the message's limit for this kind of file has %d bytes left" left
  | Same_bytes_as file_id -> "the same bytes as " ^ file_id
  | Login_page -> "Slack answered with a web page (200 text/html), not the file"
  | Not_stored detail -> "not stored: " ^ detail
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

(* What a message's files may still take, counted as they are kept. Its
   images share what the model takes ([vision.max_image_bytes]), as the
   gateway's download and Discord's loader count; its documents and text, its
   sounds, and its videos each share one store upload of their kind. *)
type budget =
  { images : int
  ; documents : int
  ; sounds : int
  ; videos : int
  }

let full_budget () =
  { images = Keeper_vision_tool.max_image_bytes ()
  ; documents = Attachment_store.max_bytes ()
  ; sounds = Attachment_store.max_bytes ()
  ; videos = Attachment_store.max_video_bytes ()
  }
;;

(* What the bytes are, once the turn holds them. *)
type held =
  | Held_image
  | Held_document
  | Held_sound
  | Held_video

let left_for budget = function
  | Held_image -> budget.images
  | Held_document -> budget.documents
  | Held_sound -> budget.sounds
  | Held_video -> budget.videos
;;

let spend budget held bytes =
  match held with
  | Held_image -> { budget with images = budget.images - bytes }
  | Held_document -> { budget with documents = budget.documents - bytes }
  | Held_sound -> { budget with sounds = budget.sounds - bytes }
  | Held_video -> { budget with videos = budget.videos - bytes }
;;

(* What the type the event declared lets the turn read. Slack sends
   [application/octet-stream] for a file it cannot name (a .md, a source
   file), and so does an event with no type at all: the store decides those
   from the bytes, bounded as a document. A HEIC or HEIF picture (a phone
   camera's format) is not one the store reads, so the turn reads Slack's
   preview of it. *)
type reading =
  | Original of held
  | Slack_preview
  | Skip

let octet_stream = "application/octet-stream"
let html = "text/html"

(* The IANA names of HEIF pictures, HEIC among them. *)
let heif_types = [ "image/heic"; "image/heic-sequence"; "image/heif"; "image/heif-sequence" ]

(* A MIME type's [type/subtype], without parameters or case. *)
let media_type value =
  match String.index_opt value ';' with
  | None -> String.lowercase_ascii (String.trim value)
  | Some index -> String.lowercase_ascii (String.trim (String.sub value 0 index))
;;

let model_takes_image mime =
  match Keeper_vision_tool.validate_media_type mime with
  | Ok _ -> true
  | Error _ -> false
;;

(* The turn hands sounds on as audio (the model hears them, or reads what
   speech-to-text wrote) and videos as a stored reference. Nothing reads a
   MIDI score. *)
let reading_of_declared = function
  | None -> Original Held_document
  | Some declared ->
    (match Attachment_store.mime_of_string declared with
     | Some
         ((Attachment_store.Image_png | Attachment_store.Image_jpeg
          | Attachment_store.Image_webp | Attachment_store.Image_gif) as mime) ->
       if model_takes_image (Attachment_store.mime_to_string mime) then Original Held_image
       else Skip
     | Some (Attachment_store.Document _ | Attachment_store.Text _) -> Original Held_document
     | Some
         ( Attachment_store.Audio_mpeg | Attachment_store.Audio_wav | Attachment_store.Audio_ogg
         | Attachment_store.Audio_mp4 | Attachment_store.Audio_webm ) -> Original Held_sound
     | Some Attachment_store.Audio_midi -> Skip
     | Some
         ( Attachment_store.Video_mp4 | Attachment_store.Video_webm
         | Attachment_store.Video_quicktime ) -> Original Held_video
     | None ->
       let base = media_type declared in
       if String.equal base octet_stream then Original Held_document
       else if List.mem base heif_types then Slack_preview
       else Skip)
;;

(* Slack's own error code, never a response body: a failed request can
   answer with a whole web page. *)
let request_error = function
  | Slack_rest_client.Network detail -> "network: " ^ detail
  | Slack_rest_client.Http_status { code; body = _ } -> Printf.sprintf "http %d" code
  | Slack_rest_client.Slack_api { error; _ } -> "slack api: " ^ error
  | Slack_rest_client.Other detail -> detail
;;

(* Without [files:read], or with a token Slack no longer takes, the private
   URL answers with Slack's sign-in page. The response's own type names it,
   whatever the file was called. *)
let is_web_page = function
  | None -> false
  | Some content_type -> String.equal (media_type content_type) html
;;

(* The bytes are judged before the store keeps them, so a file the turn
   will not hand on leaves nothing behind. Bytes no signature names go to
   the store, which keeps them only as text. *)
let held_of_bytes bytes =
  match Attachment_store.sniff_mime bytes with
  | None | Some (Attachment_store.Document _ | Attachment_store.Text _) -> Ok Held_document
  | Some
      ((Attachment_store.Image_png | Attachment_store.Image_jpeg
       | Attachment_store.Image_webp | Attachment_store.Image_gif) as mime) ->
    if model_takes_image (Attachment_store.mime_to_string mime) then Ok Held_image
    else Error Unreadable_format
  | Some
      ( Attachment_store.Audio_mpeg | Attachment_store.Audio_wav | Attachment_store.Audio_ogg
      | Attachment_store.Audio_mp4 | Attachment_store.Audio_webm ) -> Ok Held_sound
  | Some Attachment_store.Audio_midi -> Error Unreadable_format
  | Some
      ( Attachment_store.Video_mp4 | Attachment_store.Video_webm
      | Attachment_store.Video_quicktime ) -> Ok Held_video
;;

let readable_bytes budget bytes =
  match held_of_bytes bytes with
  | Error _ as refused -> refused
  | Ok held ->
    let length = String.length bytes in
    let left = left_for budget held in
    if length > left then Error (Over_message_budget { size = Some length; left }) else Ok held
;;

(* The name the person gave the file in Slack; the store keeps the name of
   the first upload of the same bytes. *)
let attachment_of_meta (file : Payload.slack_file) (meta : Attachment_store.meta)
  : Keeper_chat_store.attachment
  =
  { id = meta.id
  ; att_type = meta.kind
  ; name =
      (match file.name, meta.filename with
       | Some name, (Some _ | None) | None, Some name -> name
       | None, None -> meta.id)
  ; size = meta.bytes
  ; mime_type = meta.mime_type
  ; data = Attachment_store.url_of_id meta.id
  ; width = meta.width
  ; height = meta.height
  }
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
    describe ~token ~file_id:file.file_id
    |> Result.map (fun described ->
      { (slack_file_of_object described) with file_id = file.file_id })
;;

(* Every file of a message shares one deadline, and one video may take all
   of it. So the turn reads the rest first, then the sounds, then the
   videos; files of one kind keep the order they were posted in. *)
let reading_rank (file : Payload.slack_file) =
  match reading_of_declared file.mimetype with
  | Original (Held_image | Held_document) | Slack_preview | Skip -> 0
  | Original Held_sound -> 1
  | Original Held_video -> 2
;;

let in_reading_order files =
  List.stable_sort (fun a b -> Int.compare (reading_rank a) (reading_rank b)) files
;;

let resolve ~token ~describe ~download ~store ~created_by (files : Payload.slack_file list) =
  match files with
  | [] -> { files = []; failures = [] }
  | _ :: _ ->
  match token () with
  | Error detail ->
    { files = []; failures = List.map (fun file -> file, Token_unavailable detail) files }
  | Ok token ->
    (* [kept] pairs each store ID with the Slack file that brought it. *)
    let rec collect budget kept attached failures = function
      | [] -> { files = List.rev attached; failures = List.rev failures }
      | event_file :: rest ->
        (match with_details ~token ~describe event_file with
         | Error failure ->
           collect budget kept attached ((event_file, failure) :: failures) rest
         | Ok file -> collect_file budget kept attached failures file rest)
    and collect_file budget kept attached failures (file : Payload.slack_file) rest =
      let fail failure = collect budget kept attached ((file, failure) :: failures) rest in
      (* Downloads [url], whose size Slack may have given, within what the
         expected kind has left, then judges the bytes; [store] keeps what
         [readable_bytes] let through. *)
      let fetch ~size ~expected ~url store =
        let left = left_for budget expected in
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
             (match readable_bytes budget bytes with
              | Error failure -> fail failure
              | Ok held -> store held bytes))
      in
      let keep ?declared_mime ?filename held bytes =
        match
          Systhread_host.run ~label:__FUNCTION__ (fun () ->
            Attachment_store.put ~max_bytes:(left_for budget held) ?declared_mime ?filename
              ~origin:Attachment_store.Connector_inbound ~created_by
              ~retention:Attachment_store.Durable store ~bytes)
        with
        | Error error -> fail (Not_stored (Attachment_store.put_error_to_string error))
        | Ok meta ->
          (match List.assoc_opt meta.id kept with
           | Some (earlier : Payload.slack_file) -> fail (Same_bytes_as earlier.file_id)
           | None ->
             collect (spend budget held meta.bytes) ((meta.id, file) :: kept)
               (attachment_of_meta file meta :: attached) failures rest)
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
               fetch ~size:None ~expected:Held_image ~url (fun held bytes ->
                 match held with
                 | Held_image -> keep held bytes
                 | Held_document | Held_sound | Held_video -> fail No_preview_image))))
    in
    collect (full_budget ()) [] [] [] (in_reading_order files)
;;

let slack_files (source : Payload.decoded_source) =
  List.filter_map
    (function
      | Payload.Slack_file file -> Some file
      | Payload.Discord_image _ -> None)
    source.connector_attachments
;;

(* The Keeper reads the reason in its message; the operator reads it here,
   with the type Slack declared. A file's name can say what it holds, so the
   log carries its ID. *)
let log_failure ~keeper_name ((file : Payload.slack_file), failure) =
  Log.Server.warn "slack inbound file not read (keeper=%s file=%s mimetype=%s): %s" keeper_name
    file.file_id
    (Option.value file.mimetype ~default:"none")
    (reason failure)
;;

let load_files ~base_path ~clock ~keeper_name (source : Payload.decoded_source) =
  match slack_files source with
  | [] -> { files = []; failures = [] }
  | _ :: _ as files ->
    (match source.continuation_channel with
     | Keeper_continuation_channel.Slack { channel_id; direct_messages_team_id; user_id; _ } ->
       let token () =
         Server_slack_delivery_token.await ~keeper_name ~channel_id ~direct_messages_team_id
         |> Result.map_error Slack_app.token_error_to_string
       in
       (* One deadline for every file of the message, as Discord's loader
          keeps, so a slow file cannot hold the turn once per file. It starts
          with the first request: waiting for the app's token spends none. *)
       let deadline =
         lazy (Eio.Time.now clock +. Masc_http_client.default_request_timeout_sec)
       in
       let within_deadline request =
         let remaining = Lazy.force deadline -. Eio.Time.now clock in
         if remaining <= 0. then Error Deadline_exceeded else request ~timeout_sec:remaining
       in
       let describe ~token ~file_id =
         within_deadline (fun ~timeout_sec ->
           Slack_rest_client.files_info ~clock ~timeout_sec ~token ~file_id ()
           |> Result.map_error (fun error -> Details_unavailable (request_error error)))
       in
       let download ~token ~url ~max_bytes =
         within_deadline (fun ~timeout_sec ->
           Slack_rest_client.download_private_file ~clock ~timeout_sec ~token ~url ~max_bytes ()
           |> Result.map_error (fun error -> Download_failed (request_error error)))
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
