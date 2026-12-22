(* The stored attachments a Discord post carries, checked and made ready to
   send. The Keeper's post tool and the operator's reply both use it. *)

let format_extension media_type =
  Attachment_store.mime_of_string media_type
  |> Option.fold ~none:".bin" ~some:Attachment_store.extension_of_mime
;;

(* Both sizing and delivery must use exactly the same part headers. *)
let ordinary_filename (meta : Attachment_store.meta) =
  match meta.filename with
  | Some name -> name
  | None -> meta.sha256 ^ format_extension meta.mime_type
;;

let discord_upload_of_attachment store id =
  match
    Attachment_store.get_meta store ~id, Attachment_store.get_bytes store ~id
  with
  | Error error, _ | _, Error error ->
    Error
      (Printf.sprintf "attachment %s: %s" id
         (Attachment_store.get_error_to_string error))
  | Ok None, _ | _, Ok None ->
    Error (Printf.sprintf "attachment %s is not in the attachment store" id)
  | Ok (Some (meta : Attachment_store.meta)), Ok (Some bytes) ->
    let filename = ordinary_filename meta in
    Discord_rest_client.upload ~filename ~media_type:meta.mime_type bytes
    |> Result.map_error (Printf.sprintf "attachment %s: %s" id)

let discord_uploads store (first, rest) =
  let open Result.Syntax in
  let* first = discord_upload_of_attachment store first in
  let* rest =
    List.fold_right
      (fun id acc ->
         let* acc = acc in
         let* upload = discord_upload_of_attachment store id in
         Ok (upload :: acc))
      rest (Ok [])
  in
  Ok (first, rest)

let stored_bytes store id =
  match Attachment_store.get_bytes store ~id with
  | Ok (Some bytes) -> Ok bytes
  | Ok None -> Error (Printf.sprintf "attachment %s is not in the attachment store" id)
  | Error error ->
    Error
      (Printf.sprintf "attachment %s: %s" id (Attachment_store.get_error_to_string error))

(* A voice message is sound, so its source is read by what its bytes are,
   not by the name or type it was stored under. *)
let voice_source_format id bytes =
  match Attachment_store.sniff_mime bytes with
  | Some Attachment_store.Audio_mpeg -> Ok Discord_voice_clip.Mp3
  | Some Attachment_store.Audio_wav -> Ok Discord_voice_clip.Wav
  | Some Attachment_store.Audio_ogg -> Ok Discord_voice_clip.Ogg
  | Some Attachment_store.Audio_mp4 -> Ok Discord_voice_clip.Mp4
  | Some Attachment_store.Audio_webm -> Ok Discord_voice_clip.Webm
  | Some Attachment_store.Audio_midi ->
    Error
      (Printf.sprintf
         "attachment %s is MIDI: it holds notes, not sound, so it cannot be a \
          voice message; attach it as a file"
         id)
  | Some
      ( Attachment_store.Image_png | Attachment_store.Image_jpeg
      | Attachment_store.Image_webp | Attachment_store.Image_gif
      | Attachment_store.Document _ | Attachment_store.Text _ | Attachment_store.Video_mp4
      | Attachment_store.Video_webm | Attachment_store.Video_quicktime ) ->
    Error (Printf.sprintf "attachment %s is not audio, so it cannot be a voice message" id)
  | None ->
    Error (Printf.sprintf "attachment %s is not an audio format MASC reads" id)

(* What a post carries besides its text, read and made ready. Any failure here
   comes before anything is sent. *)
let prepare ~base_path files =
  let store = Attachment_store.create ~base_path in
  let open Result.Syntax in
  match files with
  | Keeper_surface_post.Text_only -> Ok None
  | Keeper_surface_post.Files (first, rest) ->
    let* first, rest = discord_uploads store (first, rest) in
    Ok (Some (Channel_gate_discord_state.Uploads (first, rest)))
  | Keeper_surface_post.Voice_message id ->
    let* bytes = stored_bytes store id in
    let* format = voice_source_format id bytes in
    let* clip =
      Discord_voice_clip.of_audio format bytes
      |> Result.map_error (Printf.sprintf "attachment %s: %s" id)
    in
    Ok (Some (Channel_gate_discord_state.Voice clip))

let with_figures ?reply_to_message_id ?(mention_user_ids = []) ~content attachments =
  let module Channel = Channel_gate_discord_state in
  let module Rest = Discord_rest_client in
  let combine uploads =
    let filenames = List.map Rest.upload_filename uploads in
    let available_bytes =
      List.fold_left (fun n file -> n - Rest.upload_byte_size file)
        (min Rest.max_message_request_bytes (Attachment_store.max_video_bytes ())) uploads
    in
    let answer = Keeper_chat_discord_visuals.project ~filenames ~available_bytes content in
    match uploads @ answer.files with
    | [] -> answer.content, None
    | first :: rest ->
      (* Padding an inline table can grow the multipart body even when the
         projection adds no files. Check the exact file-bearing part. *)
      let files = Rest.metadata_of_upload first, List.map Rest.metadata_of_upload rest in
      match Channel.preflight_files ~content:answer.content ?reply_to_message_id
              ~mention_user_ids ~files () with
      | Ok () -> answer.content, Some (Channel.Uploads (first, rest))
      | Error _ -> content, attachments
  in
  match attachments with
  | Some (Channel.Voice _) -> content, attachments
  | Some (Channel.Uploads (first, rest)) -> combine (first :: rest)
  | None -> combine []
;;

let attachment_ids = function
  | Keeper_surface_post.Files (first, rest) -> first :: rest
  | Text_only | Voice_message _ -> []

let sent_files = function
  | Channel_gate_discord_state.Uploads (first, rest) -> first :: rest
  | Channel_gate_discord_state.Voice clip -> [ Discord_rest_client.voice_clip_upload clip ]

let attachment_store_error id error =
  Printf.sprintf "attachment %s: %s" id (Attachment_store.get_error_to_string error)

let attachment_not_held id =
  Printf.sprintf
    "attachment %s is not in this keeper's attachments (absent, or another \
     keeper's ephemeral file)"
    id

(* A Keeper's unposted attachments share one temporary budget, and the store
   drops the oldest when a newer file overfills it, leaving a marker. Naming
   that tells the Keeper to make the file again rather than look for an
   ownership problem. *)
let attachment_evicted id =
  Printf.sprintf
    "attachment %s was dropped from temporary attachments because newer \
     files filled the %d-byte budget; make or attach it again right before \
     posting"
    id Attachment_store.default_ephemeral_max_bytes

let attachment_readable store ~keeper id =
  match Attachment_store.can_keeper_read store ~keeper ~id_or_sha256:id with
  | Error error -> Error (attachment_store_error id error)
  | Ok false ->
    (match Attachment_store.parse_id_or_sha256 id with
     | Ok sha256 when Attachment_store.evicted_marker_exists store ~sha256 ->
       Error (attachment_evicted id)
     | Ok _ | Error _ -> Error (attachment_not_held id))
  | Ok true -> Ok ()

let attachment_promoted store id =
  match Attachment_store.promote_to_durable store ~id with
  | Ok (Some _) -> Ok ()
  | Ok None -> Error (attachment_not_held id)
  | Error error -> Error (attachment_store_error id error)

let each_attachment check ids =
  List.fold_left (fun acc id -> Result.bind acc (fun () -> check id)) (Ok ()) ids

(* Before approval: every named attachment must be one this Keeper may read,
   and a voice message's must be sound MASC can transcode. Checking changes
   nothing; [promoted] does, once every check of the post has
   passed. A file post's bytes are read once, after approval. *)
let held ~base_path ~keeper files =
  let store = Attachment_store.create ~base_path in
  let open Result.Syntax in
  match files with
  | Keeper_surface_post.Text_only -> Ok ()
  | Keeper_surface_post.Files (first, rest) ->
    each_attachment (attachment_readable store ~keeper) (first :: rest)
  | Keeper_surface_post.Voice_message id ->
    let* () = attachment_readable store ~keeper id in
    let* bytes = stored_bytes store id in
    let* (_ : Discord_voice_clip.source_format) = voice_source_format id bytes in
    Ok ()

(* The last step before the post goes to the gate. An ephemeral attachment
   can be evicted by the Keeper's own later files while the post waits for an
   operator, and the approved replay would find nothing to send, so the files
   become durable here. A post refused by any earlier check never gets here
   and leaves its files as they were. Durable bytes stay alive while the
   pending gate record names them; attachment GC reads canonical ids anywhere
   in that tree. *)
let promoted ~base_path files =
  let store = Attachment_store.create ~base_path in
  match files with
  | Keeper_surface_post.Text_only -> Ok ()
  | Keeper_surface_post.Files (first, rest) ->
    each_attachment (attachment_promoted store) (first :: rest)
  | Keeper_surface_post.Voice_message id -> attachment_promoted store id

let validate_uploads ~base_path ~content ?reply_to_message_id ~mention_user_ids files =
  let open Result.Syntax in
  match files with
  | Keeper_surface_post.Text_only | Voice_message _ ->
    if String.is_valid_utf_8 content then Ok ()
    else Error "Discord content must be valid UTF-8"
  | Files (first, rest) ->
    let store = Attachment_store.create ~base_path in
    let metadata id =
      match Attachment_store.get_meta store ~id with
      | Error detail -> Error (attachment_store_error id detail)
      | Ok None -> Error (attachment_not_held id)
      | Ok (Some meta) ->
        Discord_rest_client.upload_metadata ~filename:(ordinary_filename meta)
          ~media_type:meta.mime_type meta.bytes
    in
    let* first = metadata first in
    let* rest = List.fold_right (fun id acc ->
      let* file = metadata id in
      let* files = acc in
      Ok (file :: files)) rest (Ok []) in
    Channel_gate_discord_state.preflight_files ~content ?reply_to_message_id
      ~mention_user_ids ~files:(first, rest) ()
;;

(* A component references a filename. Only the approved ID's position and
   format determine the wire name. The stored filename can change after
   approval and must not appear in the name or description. *)
let document_uploads ~base_path document f =
  let store = Attachment_store.create ~base_path in
  let open Result.Syntax in
  let rec loop index acc = function
    | [] -> Ok (List.rev acc)
    | id :: rest ->
      let* meta = match Attachment_store.get_meta store ~id with
        | Error detail -> Error (attachment_store_error id detail)
        | Ok None -> Error (attachment_not_held id)
        | Ok (Some meta) -> Ok meta
      in
      let extension = format_extension meta.mime_type in
      let filename = Printf.sprintf "file-%d%s" index extension in
      let* item = f ~store ~id ~filename ~media_type:meta.mime_type ~byte_size:meta.bytes in
      loop (index + 1) ((id, item) :: acc) rest
  in
  loop 1 [] (Discord_document.attachment_ids document)
;;

let validate_document ~base_path ~channel_id ?reply_to_message_id document =
  let open Result.Syntax in
  let* uploads = document_uploads ~base_path document
    (fun ~store:_ ~id:_ ~filename ~media_type ~byte_size ->
      Discord_rest_client.upload_metadata ~filename ~media_type byte_size) in
  Discord_rest_client.preflight_document ~channel_id ?reply_to_message_id ~uploads document
;;

let prepare_document ~base_path ~channel_id ?reply_to_message_id document =
  let open Result.Syntax in
  let* uploads = document_uploads ~base_path document
    (fun ~store ~id ~filename ~media_type ~byte_size:_ ->
      let* bytes = stored_bytes store id in
      Discord_rest_client.upload ~filename ~media_type bytes) in
  let* request =
    Discord_rest_client.prepare_document ~channel_id ?reply_to_message_id ~uploads document in
  Ok (request, Discord_document.visible_uploads document uploads)
;;
