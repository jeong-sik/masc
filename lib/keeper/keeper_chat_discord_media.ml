module Media = Keeper_chat_reply_media
module Discord = Discord_rest_client

type destination =
  { base_path : string
  ; keeper_name : string }

type write =
  | Embed of Discord.embed
  | Audio_link of string
  | Upload of Discord.upload * Discord.upload list
  | Refused of Discord.error

module Seen = Set.Make (String)

type t =
  { destination : destination option
  ; base_url : string option
  ; mutable files : unit Media.batch
  ; mutable seen : Seen.t
  ; mutable writes_rev : write list }

let create ?destination ?base_url () =
  { destination; base_url; files = Media.empty; seen = Seen.empty; writes_rev = [] }

let refuse reason = Refused (Discord.Other { request_id = "discord-reply-media"; reason; body_bytes = 0 })
let queue t write = t.writes_rev <- write :: t.writes_rev

let once t key f =
  if not (Seen.mem key t.seen) then (
    t.seen <- Seen.add key t.seen;
    f ())

let add_file t item =
  match Media.add ~max_files:Discord.max_files_per_message t.files item with
  | Ok files -> t.files <- files
  | Error File_count -> queue t (refuse "file count exceeds the Discord message limit")
  | Error Total_bytes -> queue t (refuse "reply files exceed the local byte limit")

let attachment t ~attachment_id ~caption =
  match t.destination with
  | None -> ()
  | Some { base_path; keeper_name } ->
    let title = Option.map Observability_redact.redact_text caption in
    Option.iter (add_file t) (Media.reply_attachment ~batch:t.files ~base_path ~keeper_name ~title attachment_id)

let safe_url url =
  Keeper_chat_blocks.redacted_http_url_opt
    ~on_drop:(fun _ -> Log.Keeper.warn "keeper_chat_discord: omitted invalid rich URL") url

let image t ~url ~caption =
  match Media.extract_local_media_token_from_url ?base_url:t.base_url url with
  | Some attachment_id -> attachment t ~attachment_id ~caption
  | None ->
    (match safe_url url with
     | None -> ()
     | Some url ->
       once t ("image:" ^ url) (fun () ->
         let caption = Option.map Observability_redact.redact_text caption in
         queue t (Embed (Discord.image_embed ~url ~caption))))

let generated t ~media_type ~media_ref =
  match Media.extract_local_media_token_from_url ?base_url:t.base_url media_ref with
  | Some attachment_id -> attachment t ~attachment_id ~caption:None
  | None ->
    match Option.map Attachment_store.media_kind_of_mime (Attachment_store.mime_of_string media_type) with
    | Some Image -> image t ~url:media_ref ~caption:None
    | Some (Document | Audio | Video) ->
      Option.iter (fun url ->
        once t ("link:" ^ url) (fun () ->
          queue t (Embed (Discord.link_embed ~url ~title:media_type ~description:None ~image:None))))
        (safe_url media_ref)
    | None -> ()

let audio t ~token ~message_text ~duration_sec =
  let item =
    Option.bind t.destination (fun { base_path; keeper_name } ->
      Media.load_local_audio_clip ~batch:t.files ~base_path ~keeper_name ~message_text token)
  in
  match item with
  | Some file -> add_file t file
  | None ->
    match Media.public_audio_url ?base_url:t.base_url token with
    | Some url ->
      once t ("audio:" ^ token) (fun () ->
        let duration =
          match duration_sec with
          | None -> ""
          | Some seconds -> Printf.sprintf "%.1fs " seconds
        in
        queue t (Audio_link (Printf.sprintf "🔊 %s%s\n%s" duration
          (Observability_redact.redact_text message_text) url)))
    | None -> queue t (refuse "voice clip unavailable")

let embed t (entry : Discord.embed) =
  match entry.url, entry.image with
  | None, Some url -> image t ~url ~caption:entry.description
  | Some raw, thumbnail ->
    Option.iter (fun url ->
      once t ("link:" ^ url) (fun () ->
        let image = Option.bind thumbnail (fun thumbnail ->
          match Media.extract_local_media_token_from_url ?base_url:t.base_url thumbnail with
          | Some _ -> None
          | None -> safe_url thumbnail)
        in
        queue t (Embed { entry with url = Some url; image })))
      (safe_url raw)
  | None, None -> queue t (Embed entry)

let upload (item : unit Media.item) =
  let description =
    Option.map (fun title -> fst (Discord.split_at_codepoint title ~limit:Discord.upload_description_limit))
      item.title
  in
  Discord.upload ~filename:item.filename ~media_type:item.content_type ?description item.bytes

type pending = { embeds : int; uploads : int }

(* Count the contents without opening the store, computing filenames or
   preparing an upload after the turn has failed. *)
let pending t =
  let uploads = List.length (Media.items t.files) in
  match t.writes_rev, uploads with
  | [], 0 -> None
  | writes, _ -> Some { embeds = List.length writes; uploads }
;;

let finish t =
  let uploads, errors =
    List.partition_map (fun item ->
      match upload item with
      | Ok file -> Either.Left file
      | Error detail -> Either.Right (refuse detail))
      (Media.items t.files)
  in
  let files = match uploads with [] -> [] | first :: rest -> [ Upload (first, rest) ] in
  List.rev_append t.writes_rev (files @ errors)
