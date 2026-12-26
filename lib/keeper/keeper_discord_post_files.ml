(* The stored attachments a Discord post carries, checked and made ready to
   send. The Keeper's post tool and the operator's reply both use it. *)

let attachment_error sha256 detail =
  Printf.sprintf "attachment %s: %s" (Attachment_store.id_of_sha256 sha256) detail

let attachment_store_error sha256 error =
  attachment_error sha256 (Attachment_store.get_error_to_string error)

let discord_upload_of_attachment ~approved ~index store sha256 =
  let open Result.Syntax in
  let* file = Keeper_post_uploads.load approved ~index store ~sha256 in
  Discord_rest_client.upload ~filename:file.filename ~media_type:file.mime_type file.bytes
  |> Result.map_error (attachment_error sha256)

let map_files f (first, rest) =
  let open Result.Syntax in
  let* first = f ~index:1 first in
  let rec loop index acc = function
    | [] -> Ok (first, List.rev acc)
    | sha256 :: files ->
      let* upload = f ~index sha256 in
      loop (index + 1) (upload :: acc) files
  in
  loop 2 [] rest
;;

let stored_bytes store sha256 =
  match Attachment_store.get_bytes_by_sha256 store ~sha256 with
  | Ok (Some bytes) -> Ok bytes
  | Ok None ->
    Error
      (Printf.sprintf
         "attachment %s is not in the attachment store"
         (Attachment_store.id_of_sha256 sha256))
  | Error error -> Error (attachment_store_error sha256 error)

(* A voice message is sound, so its source is read by what its bytes are,
   not by the name or type it was stored under. *)
let voice_source_format sha256 bytes =
  let id = Attachment_store.id_of_sha256 sha256 in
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
let prepare ~approved ~base_path files =
  let store = Attachment_store.create ~base_path in
  let open Result.Syntax in
  match files with
  | Keeper_surface_post.Text_only -> Ok None
  | Keeper_surface_post.Files (first, rest) ->
    let* first, rest = map_files (discord_upload_of_attachment ~approved store) (first, rest) in
    Ok (Some (Channel_gate_discord_state.Uploads (first, rest)))
  | Keeper_surface_post.Voice_message sha256 ->
    let* bytes = stored_bytes store sha256 in
    let* format = voice_source_format sha256 bytes in
    let* clip =
      Discord_voice_clip.of_audio format bytes |> Result.map_error (attachment_error sha256)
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

let sent_files = function
  | Channel_gate_discord_state.Uploads (first, rest) -> first :: rest
  | Channel_gate_discord_state.Voice clip -> [ Discord_rest_client.voice_clip_upload clip ]

let attachment_not_held sha256 =
  Printf.sprintf
    "attachment %s is not in this keeper's attachments (absent, or another \
     keeper's ephemeral file)"
    (Attachment_store.id_of_sha256 sha256)

(* A Keeper's unposted attachments share one temporary budget, and the store
   drops the oldest when a newer file overfills it, leaving a marker. Naming
   that tells the Keeper to make the file again rather than look for an
   ownership problem. *)
let attachment_evicted sha256 =
  Printf.sprintf
    "attachment %s was dropped from temporary attachments because newer \
     files filled the %d-byte budget; make or attach it again right before \
     posting"
    (Attachment_store.id_of_sha256 sha256)
    Attachment_store.default_ephemeral_max_bytes

let attachment_readable store ~keeper sha256 =
  match Attachment_store.can_keeper_read store ~keeper ~sha256 with
  | Error error -> Error (attachment_store_error sha256 error)
  | Ok false ->
    if Attachment_store.evicted_marker_exists store ~sha256
    then Error (attachment_evicted sha256)
    else Error (attachment_not_held sha256)
  | Ok true -> Ok ()

let each_attachment check files =
  List.fold_left (fun acc sha256 -> Result.bind acc (fun () -> check sha256)) (Ok ()) files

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
  | Keeper_surface_post.Voice_message sha256 ->
    let* () = attachment_readable store ~keeper sha256 in
    let* bytes = stored_bytes store sha256 in
    let* (_ : Discord_voice_clip.source_format) = voice_source_format sha256 bytes in
    Ok ()

(* The last step before the post goes to the gate. An ephemeral attachment
   can be evicted by the Keeper's own later files while the post waits for an
   operator, and the approved replay would find nothing to send, so the files
   become durable here. A post refused by any earlier check never gets here
   and leaves its files as they were. Durable bytes stay alive while the
   pending gate record names them; attachment GC reads canonical ids anywhere
   in that tree. *)
let promoted ~base_path ~keeper files =
  let digests =
    match files with
    | Keeper_surface_post.Text_only -> []
    | Keeper_surface_post.Files (first, rest) -> first :: rest
    | Keeper_surface_post.Voice_message sha256 -> [ sha256 ]
  in
  Attachment_store.promote_to_durable
    (Attachment_store.create ~base_path)
    ~readers:[ keeper ]
    digests
  |> Result.map_error (function
    | Attachment_store.Not_readable sha256 -> attachment_not_held sha256
    | Attachment_store.Promote_failed { sha256; error } ->
      attachment_store_error sha256 error)

let validate_uploads ~approved ~base_path ~content ?reply_to_message_id ~mention_user_ids files =
  let open Result.Syntax in
  match files with
  | Keeper_surface_post.Text_only | Voice_message _ ->
    if String.is_valid_utf_8 content then Ok ()
    else Error "Discord content must be valid UTF-8"
  | Files (first, rest) ->
    let store = Attachment_store.create ~base_path in
    let metadata ~index sha256 =
      match Attachment_store.get_meta_by_sha256 store ~sha256 with
      | Error detail -> Error (attachment_store_error sha256 detail)
      | Ok None -> Error (attachment_not_held sha256)
      | Ok (Some meta) ->
        let* filename = Keeper_post_uploads.filename approved ~index meta in
        Discord_rest_client.upload_metadata ~filename
          ~media_type:(Attachment_store.mime_type_of_content meta.content) meta.bytes
    in
    let* first, rest = map_files metadata (first, rest) in
    Channel_gate_discord_state.preflight_files ~content ?reply_to_message_id
      ~mention_user_ids ~files:(first, rest) ()
;;

(* A component references a filename. Only the approved ID's position and
   format determine the wire name. The stored filename can change after
   approval and must not appear in the name or description. *)
let document_uploads ~base_path files f =
  let store = Attachment_store.create ~base_path in
  let open Result.Syntax in
  let rec loop index acc = function
    | [] -> Ok (List.rev acc)
    | sha256 :: rest ->
      let* meta = match Attachment_store.get_meta_by_sha256 store ~sha256 with
        | Error detail -> Error (attachment_store_error sha256 detail)
        | Ok None -> Error (attachment_not_held sha256)
        | Ok (Some meta) -> Ok meta
      in
      let* filename = Keeper_post_uploads.filename Keeper_post_uploads.positional ~index meta in
      let media_type = Attachment_store.mime_type_of_content meta.content in
      let* item = f ~store ~sha256 ~filename ~media_type ~byte_size:meta.bytes in
      loop (index + 1) ((sha256, item) :: acc) rest
  in
  loop 1 [] (Keeper_post_uploads.discord_ids files)
;;

(* The layout is JSON that names its files by id, so its uploads go by id. *)
let uploads_by_id uploads =
  List.map (fun (sha256, item) -> Attachment_store.id_of_sha256 sha256, item) uploads

let validate_document ~base_path ~channel_id ?reply_to_message_id ~files document =
  let open Result.Syntax in
  let* uploads = document_uploads ~base_path files
    (fun ~store:_ ~sha256:_ ~filename ~media_type ~byte_size ->
      Discord_rest_client.upload_metadata ~filename ~media_type byte_size) in
  Discord_rest_client.preflight_document ~channel_id ?reply_to_message_id
    ~uploads:(uploads_by_id uploads) document
;;

let prepare_document ~base_path ~channel_id ?reply_to_message_id ~files document =
  let open Result.Syntax in
  let* uploads = document_uploads ~base_path files
    (fun ~store ~sha256 ~filename ~media_type ~byte_size:_ ->
      let* bytes = stored_bytes store sha256 in
      Discord_rest_client.upload ~filename ~media_type bytes) in
  let* request =
    Discord_rest_client.prepare_document ~channel_id ?reply_to_message_id
      ~uploads:(uploads_by_id uploads) document in
  Ok (request, uploads)
;;
