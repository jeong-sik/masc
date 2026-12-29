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
  | No_table
  | Input_too_large
  | Input_unavailable
  | Refused of Document_renderer.refusal
  | Unavailable of Document_renderer.unavailable

(* The reader is told only that the store failed; the log says where. *)
let input_unavailable detail =
  Log.Misc.error "published artifact export input unavailable: %s" detail;
  Input_unavailable
;;

let in_store read =
  Systhread_host.run ~label:__FUNCTION__ read
  |> Result.map_error (fun error ->
    input_unavailable (Attachment_store.get_error_to_string error))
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
    let* allowed =
      may_read store meta
      |> Result.map_error (fun error ->
        input_unavailable (Attachment_store.get_error_to_string error))
    in
    if not allowed
    then Ok None
    else if meta.Attachment_store.bytes > room
    then Error Input_too_large
    else
      let+ bytes = in_store (fun () -> Attachment_store.get_bytes_by_sha256 store ~sha256) in
      Option.map
        (fun bytes -> "media/" ^ Agent_core_sha256.to_hex sha256 ^ extension, bytes)
        bytes
;;

let input_tar ~may_read ~base_path page () =
  let* { html; media_refs } = page () in
  let room = Document_renderer.page_input_max_bytes - String.length html in
  if room < 0
  then Error Input_too_large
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
    |> Result.map_error input_unavailable
;;

let has_table page =
  Markup_document.(first_element_named "table" (parse_html_text page)) |> Option.is_some
;;

let is_workbook = function
  | Page_export_format.Document Export_format.Xlsx -> true
  | Page_export_format.Html
  | Page_export_format.Markdown
  | Page_export_format.Document
      ( Export_format.Docx
      | Export_format.Pptx
      | Export_format.Pdf
      | Export_format.Hwpx
      | Export_format.Hwp ) -> false
;;

let export ?runner ~may_read ~base_path ~format ~page () =
  let* () =
    if is_workbook format
    then
      let* { html; media_refs = _ } = page () in
      if Systhread_host.run ~label:__FUNCTION__ (fun () -> has_table html)
      then Ok ()
      else Error No_table
    else Ok ()
  in
  match
    Document_renderer.export_page ?runner ~base_path ~format
      ~input_tar:(input_tar ~may_read ~base_path page) ()
  with
  | Ok (bytes, _sha256, _renderer) -> Ok bytes
  | Error (Document_renderer.Page_input error) -> Error error
  | Error (Document_renderer.Page_export (Document_renderer.Export_refused refusal)) ->
    Error (Refused refusal)
  | Error (Document_renderer.Page_export (Document_renderer.Export_unavailable reason)) ->
    Error (Unavailable reason)
;;

let filename ~title ~id ~revision format =
  (* [sanitize_filename] reads a separator as a path and keeps what follows it. *)
  let title = String.map (function '/' | '\\' -> '-' | c -> c) title in
  let base = Option.value (Attachment_store.sanitize_filename title) ~default:id in
  Printf.sprintf "%s-r%d%s" base revision (Page_export_format.extension format)
;;
