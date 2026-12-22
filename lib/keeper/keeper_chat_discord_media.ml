module Media = Keeper_chat_reply_media
module Discord = Discord_rest_client

type destination =
  { base_path : string
  ; keeper_name : string }

type file =
  { upload : Discord.upload
  ; description : string option }

type write =
  | Embed of Discord.embed
  | Upload of Keeper_chat_discord_visuals.coverage * file * file list
  | Refused of Discord.error

module Seen = Set.Make (String)

type t =
  { destination : destination option
  ; base_url : string option
  ; mutable figures : Keeper_chat_discord_visuals.coverage * Discord.upload list
  ; mutable files : Media.batch
  ; mutable seen : Seen.t
  ; mutable writes_rev : write list }

let create ?destination ?base_url () =
  { destination; base_url; files = Media.empty
  ; figures = (Keeper_chat_discord_visuals.Complete_text, []); seen = Seen.empty; writes_rev = [] }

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

let resolve_file t load =
  match t.destination with
  | None -> queue t (refuse "reply attachment store unavailable")
  | Some { base_path; keeper_name } ->
    match load ~base_path ~keeper_name with
    | Media.Ready file -> add_file t file
    | Excluded -> ()
    | Unavailable reason -> queue t (refuse reason)

let attachment t ~attachment_id ~caption =
  let title = Option.map Observability_redact.redact_text caption in
  resolve_file t (fun ~base_path ~keeper_name ->
    Media.reply_attachment ~batch:t.files ~base_path ~keeper_name ~title attachment_id)

let safe_url url =
  Keeper_chat_blocks.redacted_http_url_opt
    ~on_drop:(fun _ -> Log.Keeper.warn "keeper_chat_discord: omitted invalid rich URL") url

let remote_image t ~url ~caption =
  Option.iter (fun url ->
    once t ("image:" ^ url) (fun () ->
      let caption = Option.map Observability_redact.redact_text caption in
      queue t (Embed (Discord.image_embed ~url ~caption))))
    (safe_url url)

let image t ~url ~caption =
  match Media.extract_local_media_token_from_url ?base_url:t.base_url url with
  | Some attachment_id -> attachment t ~attachment_id ~caption
  | None -> remote_image t ~url ~caption

let generated t ~media_type ~media_ref =
  match Media.extract_local_media_token_from_url ?base_url:t.base_url media_ref with
  | Some attachment_id -> attachment t ~attachment_id ~caption:None
  | None ->
    match Option.map Attachment_store.media_kind_of_mime (Attachment_store.mime_of_string media_type) with
    | Some Image -> remote_image t ~url:media_ref ~caption:None
    | Some (Document | Audio | Video) ->
      Option.iter (fun url ->
        once t ("link:" ^ url) (fun () ->
          queue t (Embed (Discord.link_embed ~url ~title:media_type ~description:None ~image:None))))
        (safe_url media_ref)
    | None -> ()

let audio t ~token ~message_text =
  resolve_file t (fun ~base_path ~keeper_name ->
    Media.load_local_audio_clip ~batch:t.files ~base_path ~keeper_name ~message_text token)

(* A reference in Markdown can display an external image. Only the typed
   events above can read and upload an attachment from the local store. *)
let embed t (entry : Discord.embed) =
  let remote url =
    match Media.extract_local_media_token_from_url ?base_url:t.base_url url with
    | Some _ -> None
    | None -> safe_url url
  in
  match entry.url, entry.image with
  | None, Some raw ->
    Option.iter (fun url -> remote_image t ~url ~caption:entry.description) (remote raw)
  | Some raw, thumbnail ->
    Option.iter (fun url ->
      once t ("link:" ^ url) (fun () ->
        let image = Option.bind thumbnail remote in
        queue t (Embed { entry with url = Some url; image })))
      (remote raw)
  | None, None -> queue t (Embed entry)

let upload (item : Media.item) =
  let description =
    Option.map (fun title -> fst (Discord.split_at_codepoint title ~limit:Discord.upload_description_limit))
      item.title
  in
  Discord.upload ~filename:item.filename ~media_type:item.content_type ?description item.bytes
  |> Result.map (fun upload -> { upload; description })

type pending = { embeds : int; uploads : int }

(* Count the contents without opening the store, computing filenames or
   preparing an upload after the turn has failed. *)
let pending t =
  let count (embeds, uploads) = function
    | Embed _ -> embeds + 1, uploads
    | Refused _ -> embeds, uploads + 1
    | Upload (_, _, rest) -> embeds, uploads + 1 + List.length rest
  in
  let files = Media.count t.files + List.length (snd t.figures) in
  match List.fold_left count (0, files) t.writes_rev with
  | 0, 0 -> None
  | embeds, uploads -> Some { embeds; uploads }
;;

let has_files t =
  match pending t with
  | Some { uploads; _ } -> uploads > 0
  | None -> false
;;

let project t text =
  let items = Media.items t.files in
  let filenames = List.map (fun (file : Media.item) -> file.filename) items in
  let available_bytes =
    List.fold_left (fun n (file : Media.item) -> n - String.length file.bytes)
      (Attachment_store.max_video_bytes ()) items
  in
  let answer = Keeper_chat_discord_visuals.project ~filenames ~available_bytes
    (Observability_redact.redact_text text) in
  t.figures <- (answer.coverage, answer.files);
  answer.content

let finish t =
  let uploads, errors =
    List.partition_map (fun item ->
      match upload item with
      | Ok file -> Either.Left file
      | Error detail -> Either.Right (refuse detail))
      (Media.items t.files)
  in
  let coverage, figures = t.figures in
  let figures = List.map (fun upload -> { upload; description = None }) figures in
  let files = match uploads @ figures with
    | [] -> []
    | first :: rest -> [ Upload (coverage, first, rest) ]
  in
  List.rev_append t.writes_rev (files @ errors)
