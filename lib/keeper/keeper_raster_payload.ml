let complete mime raw =
  match mime with
  | Attachment_store.Image_png -> Rgb_png.has_complete_chunks raw
  | Attachment_store.Image_jpeg -> String.ends_with ~suffix:"\xff\xd9" raw
  | Attachment_store.Image_gif -> String.ends_with ~suffix:"\x3b" raw
  | Attachment_store.Image_webp ->
    String.length raw >= 12 &&
    Int32.unsigned_to_int (String.get_int32_le raw 4) = Some (String.length raw - 8)
  | Attachment_store.Document _ | Attachment_store.Text _ | Attachment_store.Audio_mpeg
  | Attachment_store.Audio_wav | Attachment_store.Audio_ogg | Attachment_store.Audio_midi
  | Attachment_store.Audio_mp4 | Attachment_store.Audio_webm | Attachment_store.Video_mp4
  | Attachment_store.Video_webm | Attachment_store.Video_quicktime -> false

let detect raw =
  match Attachment_store.sniff_mime raw with
  | Some mime when complete mime raw && Option.is_some (Attachment_store.detect_image_dimensions raw) ->
    Some mime
  | Some _ | None -> None
