open Result.Syntax

type error =
  | No_table
  | Input_unavailable
  | Refused of Document_renderer.refusal
  | Unavailable of Document_renderer.unavailable

(* The reader is told only that the store failed; the log says where. *)
let input_unavailable detail =
  Log.Misc.error "published artifact export input unavailable: %s" detail;
  Input_unavailable
;;

let picture_entry store sha256 =
  match Attachment_store.get_bytes_by_sha256 store ~sha256 with
  | Error error -> Error (input_unavailable (Attachment_store.get_error_to_string error))
  | Ok None -> Ok None
  | Ok (Some bytes) ->
    (match Attachment_store.sniff_mime bytes with
     | Some
         (( Attachment_store.Image_png
          | Attachment_store.Image_jpeg
          | Attachment_store.Image_webp
          | Attachment_store.Image_gif ) as mime) ->
       let name =
         Agent_core_sha256.to_hex sha256 ^ Attachment_store.extension_of_mime mime
       in
       Ok (Some ("media/" ^ name, bytes))
     (* A page names other files only to link or play them. *)
     | Some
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
     | None -> Ok None)
;;

let picture_entries ~base_path media_refs =
  let store = Attachment_store.create ~base_path in
  List.fold_left
    (fun entries sha256 ->
       let* entries = entries in
       let+ entry = picture_entry store sha256 in
       match entry with
       | None -> entries
       | Some entry -> entry :: entries)
    (Ok [])
    (List.sort_uniq Agent_core_sha256.compare media_refs)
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

let input_tar ~base_path ~format ~page ~media_refs =
  if is_workbook format && not (has_table page)
  then Error No_table
  else
    let* pictures = picture_entries ~base_path media_refs in
    Document_renderer_tar.create_export_tar (("page.html", page) :: pictures)
    |> Result.map_error input_unavailable
;;

let export ?runner ~base_path ~format ~page ~media_refs () =
  let* input_tar =
    Systhread_host.run ~label:__FUNCTION__ (fun () ->
      input_tar ~base_path ~format ~page ~media_refs)
  in
  match Document_renderer.export_page ?runner ~base_path ~format ~input_tar () with
  | Ok (bytes, _sha256, _renderer) -> Ok bytes
  | Error (Document_renderer.Export_refused refusal) -> Error (Refused refusal)
  | Error (Document_renderer.Export_unavailable reason) -> Error (Unavailable reason)
;;

let filename ~title ~id ~revision format =
  (* [sanitize_filename] reads a separator as a path and keeps what follows it. *)
  let title = String.map (function '/' | '\\' -> '-' | c -> c) title in
  let base = Option.value (Attachment_store.sanitize_filename title) ~default:id in
  Printf.sprintf "%s-r%d%s" base revision (Page_export_format.extension format)
;;
