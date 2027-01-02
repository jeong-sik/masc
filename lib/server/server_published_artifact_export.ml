open Result.Syntax

type page = Published_page_input.page =
  { html : string
  ; media_refs : Agent_core_sha256.t list
  }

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

let input_tar ~may_read ~base_path page () =
  let* page = page () in
  Published_page_input.tar ~may_read ~base_path page
  |> Result.map_error (function
    | Published_page_input.Too_large -> Input_too_large
    | Published_page_input.Unreadable -> Input_unavailable)
;;

let has_table page =
  Markup_document.(first_element_named "table" (parse_html_text ~context:Document page)) |> Option.is_some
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
