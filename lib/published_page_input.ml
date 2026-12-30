open Result.Syntax

type page =
  { html : string
  ; media_refs : Agent_core_sha256.t list
  }

type may_read =
  Attachment_store.t
  -> Attachment_store.meta
  -> (bool, Attachment_store.get_error) result

type error =
  | Too_large
  | Unreadable

let unreadable detail =
  Log.Misc.error "published page input unreadable: %s" detail;
  Unreadable
;;

let store_unreadable error = unreadable (Attachment_store.get_error_to_string error)

let in_store read =
  Systhread_host.run ~label:__FUNCTION__ read |> Result.map_error store_unreadable
;;

let picture_extension = function
  | Attachment_store.Known
      (( Attachment_store.Image_png
       | Attachment_store.Image_jpeg
       | Attachment_store.Image_webp
       | Attachment_store.Image_gif ) as mime) ->
    Some (Attachment_store.extension_of_mime mime)
  (* A page names other files only to link or play them. *)
  | Attachment_store.Known
      ( Attachment_store.Document _
      | Attachment_store.Text _
      | Attachment_store.Audio_mpeg
      | Attachment_store.Audio_wav
      | Attachment_store.Audio_ogg
      | Attachment_store.Audio_midi
      | Attachment_store.Audio_mp4
      | Attachment_store.Audio_webm
      | Attachment_store.Video_mp4
      | Attachment_store.Video_webm
      | Attachment_store.Video_quicktime )
  | Attachment_store.Opaque_binary -> None
;;

let picture_entry ~(may_read : may_read) store ~room sha256 =
  let* meta = in_store (fun () -> Attachment_store.get_meta_by_sha256 store ~sha256) in
  let picture =
    Option.bind meta (fun (meta : Attachment_store.meta) ->
      Option.map (fun extension -> meta, extension) (picture_extension meta.content))
  in
  match picture with
  | None -> Ok None
  | Some (meta, extension) ->
    let* allowed = may_read store meta |> Result.map_error store_unreadable in
    if not allowed
    then Ok None
    else if meta.Attachment_store.bytes > room
    then Error Too_large
    else
      let+ bytes = in_store (fun () -> Attachment_store.get_bytes_by_sha256 store ~sha256) in
      Option.map
        (fun bytes -> "media/" ^ Agent_core_sha256.to_hex sha256 ^ extension, bytes)
        bytes
;;

let tar ~may_read ~base_path { html; media_refs } =
  let room = Document_renderer.page_input_max_bytes - String.length html in
  if room < 0
  then Error Too_large
  else
    let store = Attachment_store.create ~base_path in
    let* _, pictures =
      List.fold_left
        (fun read sha256 ->
           let* room, pictures = read in
           let+ entry = picture_entry ~may_read store ~room sha256 in
           match entry with
           | None -> room, pictures
           | Some ((_, bytes) as entry) -> room - String.length bytes, entry :: pictures)
        (Ok (room, []))
        (List.sort_uniq Agent_core_sha256.compare media_refs)
    in
    Systhread_host.run ~label:__FUNCTION__ (fun () ->
      Document_renderer_tar.create_export_tar (("page.html", html) :: pictures))
    |> Result.map_error unreadable
;;
