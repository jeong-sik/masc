module Payload = Keeper_chat_operation_payload

type failure =
  | Not_a_slack_turn
  | Token_unavailable of string
  | No_download_url
  | Unreadable_format
  | Download_failed of string
  | Deadline_exceeded
  | Login_page
  | Image_too_large of { bytes : int; maximum : int }
  | Not_stored of string

let reason = function
  | Not_a_slack_turn -> "the operation is not a Slack turn"
  | Token_unavailable detail -> "no Slack token for this channel: " ^ detail
  | No_download_url -> "Slack sent no download URL"
  | Unreadable_format -> "not an image, document or text file"
  | Download_failed detail -> "download failed: " ^ detail
  | Deadline_exceeded -> "the turn's download time ran out"
  | Image_too_large { bytes; maximum } ->
    Printf.sprintf "image is %d bytes; the model takes at most %d" bytes maximum
  | Login_page -> "Slack answered with a web page (200 text/html), not the file"
  | Not_stored detail -> "not stored: " ^ detail
;;

type loaded =
  { files : Keeper_chat_store.attachment list
  ; failures : (Payload.slack_file * failure) list
  }

(* What the type the event declared lets the turn read. Slack sends
   [application/octet-stream] for a file it cannot name (a .md, a source
   file), and so does an event with no type at all: the store decides those
   from the bytes. *)
type reading =
  | Read_as_image
  | Read_as_document
  | Let_store_decide
  | Skip

let octet_stream = "application/octet-stream"
let html = "text/html"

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

let reading_of_declared = function
  | None -> Let_store_decide
  | Some declared ->
    (match Attachment_store.mime_of_string declared with
     | Some
         ((Attachment_store.Image_png | Attachment_store.Image_jpeg
          | Attachment_store.Image_webp | Attachment_store.Image_gif) as mime) ->
       if model_takes_image (Attachment_store.mime_to_string mime) then Read_as_image else Skip
     | Some (Attachment_store.Document _ | Attachment_store.Text _) -> Read_as_document
     | Some
         ( Attachment_store.Audio_mpeg | Attachment_store.Audio_wav | Attachment_store.Audio_ogg
         | Attachment_store.Audio_midi | Attachment_store.Audio_mp4 | Attachment_store.Audio_webm
         | Attachment_store.Video_mp4 | Attachment_store.Video_webm
         | Attachment_store.Video_quicktime ) -> Skip
     | None -> if String.equal (media_type declared) octet_stream then Let_store_decide else Skip)
;;

(* An image is bounded by what the model takes; anything else by what the
   store keeps. *)
let max_bytes_for = function
  | Read_as_image -> Keeper_vision_tool.max_image_bytes ()
  | Read_as_document | Let_store_decide | Skip -> Attachment_store.max_bytes ()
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
let readable_bytes bytes =
  match Attachment_store.sniff_mime bytes with
  | None | Some (Attachment_store.Document _ | Attachment_store.Text _) -> Ok ()
  | Some
      ((Attachment_store.Image_png | Attachment_store.Image_jpeg
       | Attachment_store.Image_webp | Attachment_store.Image_gif) as mime) ->
    let maximum = Keeper_vision_tool.max_image_bytes () in
    let length = String.length bytes in
    if not (model_takes_image (Attachment_store.mime_to_string mime)) then Error Unreadable_format
    else if length > maximum then Error (Image_too_large { bytes = length; maximum })
    else Ok ()
  | Some
      ( Attachment_store.Audio_mpeg | Attachment_store.Audio_wav | Attachment_store.Audio_ogg
      | Attachment_store.Audio_midi | Attachment_store.Audio_mp4 | Attachment_store.Audio_webm
      | Attachment_store.Video_mp4 | Attachment_store.Video_webm
      | Attachment_store.Video_quicktime ) -> Error Unreadable_format
;;

let attachment_of_meta (meta : Attachment_store.meta) : Keeper_chat_store.attachment =
  { id = meta.id
  ; att_type = meta.kind
  ; name = Option.value meta.filename ~default:meta.id
  ; size = meta.bytes
  ; mime_type = meta.mime_type
  ; data = Attachment_store.url_of_id meta.id
  ; width = meta.width
  ; height = meta.height
  }
;;

let resolve ~token ~download ~store ~created_by (files : Payload.slack_file list) =
  match files with
  | [] -> { files = []; failures = [] }
  | _ :: _ ->
  match token () with
  | Error detail ->
    { files = []; failures = List.map (fun file -> file, Token_unavailable detail) files }
  | Ok token ->
    let rec collect seen attached failures = function
      | [] -> { files = List.rev attached; failures = List.rev failures }
      | (file : Payload.slack_file) :: rest ->
        let fail failure = collect seen attached ((file, failure) :: failures) rest in
        (match reading_of_declared file.mimetype, file.url with
         | Skip, (Some _ | None) -> fail Unreadable_format
         | (Read_as_image | Read_as_document | Let_store_decide), None -> fail No_download_url
         | ((Read_as_image | Read_as_document | Let_store_decide) as reading), Some url ->
           let max_bytes = max_bytes_for reading in
           (match download ~token ~url ~max_bytes with
            | Error failure -> fail failure
            | Ok { Slack_rest_client.content_type; _ } when is_web_page content_type -> fail Login_page
            | Ok { Slack_rest_client.bytes; _ } ->
              (match readable_bytes bytes with
               | Error failure -> fail failure
               | Ok () ->
                 (match
                    Attachment_store.put ~max_bytes ?declared_mime:file.mimetype ?filename:file.name
                      ~origin:Attachment_store.Connector_inbound ~created_by
                      ~retention:Attachment_store.Durable store ~bytes
                  with
                  | Error error -> fail (Not_stored (Attachment_store.put_error_to_string error))
                  | Ok meta when List.mem meta.id seen -> collect seen attached failures rest
                  | Ok meta ->
                    collect (meta.id :: seen) (attachment_of_meta meta :: attached) failures rest))))
    in
    collect [] [] [] files
;;

let slack_files (source : Payload.decoded_source) =
  List.filter_map
    (function
      | Payload.Slack_file file -> Some file
      | Payload.Discord_image _ -> None)
    source.connector_attachments
;;

let load ~base_path ~clock ~keeper_name (source : Payload.decoded_source) =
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
          keeps, so a slow file cannot hold the turn once per file. *)
       let deadline = Eio.Time.now clock +. Masc_http_client.default_request_timeout_sec in
       let download ~token ~url ~max_bytes =
         let remaining = deadline -. Eio.Time.now clock in
         if remaining <= 0. then Error Deadline_exceeded
         else
           Slack_rest_client.download_private_file ~clock ~timeout_sec:remaining ~token ~url
             ~max_bytes ()
           |> Result.map_error (fun error ->
             Download_failed (Format.asprintf "%a" Slack_rest_client.pp_error error))
       in
       resolve ~token ~download ~store:(Attachment_store.create ~base_path) ~created_by:user_id
         files
     | Keeper_continuation_channel.Dashboard _ | Keeper_continuation_channel.Discord _
     | Keeper_continuation_channel.Telegram _ | Keeper_continuation_channel.Imessage _
     | Keeper_continuation_channel.Gate _ | Keeper_continuation_channel.Keeper _
     | Keeper_continuation_channel.Unrouted _ ->
       { files = []; failures = List.map (fun file -> file, Not_a_slack_turn) files })
;;

module For_testing = struct
  let resolve = resolve
end
