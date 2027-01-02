open Result.Syntax

let ( >>= ) = Result.bind

let render_wall_clock_bound = 300.0
let render_output_max_bytes = 128 * 1024 * 1024
let page_input_max_bytes = render_output_max_bytes
let container_memory_bytes = Int64.mul 2L (Int64.mul 1024L (Int64.mul 1024L 1024L))
let container_cpus = 2.0
let container_pids = Some 256

(* Both engines hand these to the kernel's mount. *)
let tmpfs_spec = "/tmp:rw,noexec,nosuid,nodev,size=512m"

let control_timeout_sec = 30.0

(* Removing an Apple container that still runs shuts a VM down. *)
let removal_timeout_sec = function
  | Lane_addon_types.Docker -> control_timeout_sec
  | Lane_addon_types.Apple_container ->
    Env_config_sandbox.Runtime.microvm_remove_timeout_sec ()
;;

let control_output_max_bytes = Common.max_process_capture_head_bytes
let stderr_evidence_max_bytes = 4096

let container_scope ~base_path =
  "document-renderer:" ^ Agent_core_sha256.hex base_path
;;

type renderer =
  { runtime : Lane_addon_types.runtime
  ; image_digest : string
  ; revision : string
  }

let renderer_equal a b =
  a.runtime = b.runtime
  && String.equal a.image_digest b.image_digest
  && String.equal a.revision b.revision
;;

let renderer_key r =
  Agent_core_sha256.digest_string
    (Printf.sprintf
       "%s:%s:%s"
       (Lane_addon_types.runtime_to_string r.runtime)
       r.image_digest
       r.revision)
;;

let format_token = function
  | Document_format.Pdf -> "pdf"
  | Document_format.Hwp -> "hwp"
  | Document_format.Hwpx -> "hwpx"
  | Document_format.Doc -> "doc"
  | Document_format.Docx -> "docx"
  | Document_format.Xls -> "xls"
  | Document_format.Xlsx -> "xlsx"
  | Document_format.Ppt -> "ppt"
  | Document_format.Pptx -> "pptx"
;;

let format_of_token raw =
  List.find_opt (fun fmt -> String.equal (format_token fmt) raw) Document_format.all
;;

type page_box =
  { index : int
  ; width_pt : float
  ; height_pt : float
  }

type page_image =
  { index : int
  ; png_sha256 : Agent_core_sha256.t
  ; width_px : int
  ; height_px : int
  }

type text_source =
  | Extracted of { sha256 : Agent_core_sha256.t }
  | Builtin_pdf_reader

type pages =
  | From_pdf of
      { boxes : page_box list
      ; first : page_image
      }
  | Prerendered of { images : page_image list }

type pdf =
  | Pdf_ready of { sha256 : Agent_core_sha256.t }
  | Pdf_on_request

type rendition =
  { source_sha256 : Agent_core_sha256.t
  ; renderer : renderer
  ; format : Document_format.t
  ; pages : pages
  ; pdf : pdf
  ; text : text_source
  }

type refusal =
  | Corrupt of { evidence : string }
  | Empty_document
  | Output_too_large of { bytes : int }

type unavailable =
  | Engine_unreachable of Lane_addon_lifecycle.engine_fault
  | Image_missing
  | Spawn_failed of string
  | Timed_out
  | Output_invalid of string
  | Cancelled

type outcome =
  | Rendered of rendition
  | Refused of refusal
  | Unavailable of unavailable

let is_positive_finite x = Float.is_finite x && x > 0.0

let check_contiguous_indices indices =
  if indices = []
  then Error "page list must not be empty"
  else (
    let rec loop expected = function
      | [] -> Ok ()
      | idx :: rest ->
        if idx <> expected
        then Error (Printf.sprintf "expected page index %d, got %d" expected idx)
        else loop (expected + 1) rest
    in
    loop 1 indices)
;;

let validate_page_box (box : page_box) =
  if box.index <= 0
  then Error "page box index must be positive"
  else if (not (is_positive_finite box.width_pt)) || not (is_positive_finite box.height_pt)
  then Error "page box dimensions must be finite and positive"
  else Ok ()
;;

let validate_page_image (img : page_image) =
  if img.index <= 0
  then Error "page image index must be positive"
  else if img.width_px <= 0 || img.height_px <= 0
  then Error "page image pixel dimensions must be positive"
  else Ok ()
;;

let make_rendition ~source_sha256 ~renderer ~format ~pages ~pdf ~text =
  if String.equal (String.trim renderer.image_digest) ""
     || String.equal (String.trim renderer.revision) ""
  then Error "renderer image_digest and revision must be non-empty"
  else (
    let* () =
      match pages with
      | From_pdf { boxes; first } ->
        let* () = check_contiguous_indices (List.map (fun (b : page_box) -> b.index) boxes) in
        let* () =
          List.fold_left
            (fun acc b ->
               let* () = acc in
               validate_page_box b)
            (Ok ())
            boxes
        in
        let* () = validate_page_image first in
        if first.index <> 1
        then Error "first page image must have index 1"
        else Ok ()
      | Prerendered { images } ->
        let* () = check_contiguous_indices (List.map (fun (i : page_image) -> i.index) images) in
        List.fold_left
          (fun acc img ->
             let* () = acc in
             validate_page_image img)
          (Ok ())
          images
    in
    let shape_ok =
      match format, pages, pdf, text with
      | (Document_format.Hwp | Document_format.Hwpx), Prerendered _, Pdf_on_request, Extracted _ ->
        true
      | Document_format.Pdf, From_pdf _, Pdf_ready _, Builtin_pdf_reader -> true
      | ( ( Document_format.Doc
          | Document_format.Docx
          | Document_format.Xls
          | Document_format.Xlsx
          | Document_format.Ppt
          | Document_format.Pptx )
        , From_pdf _
        , Pdf_ready _
        , Extracted _ ) -> true
      | ( ( Document_format.Hwp
          | Document_format.Hwpx
          | Document_format.Pdf
          | Document_format.Doc
          | Document_format.Docx
          | Document_format.Xls
          | Document_format.Xlsx
          | Document_format.Ppt
          | Document_format.Pptx )
        , (From_pdf _ | Prerendered _)
        , (Pdf_ready _ | Pdf_on_request)
        , (Extracted _ | Builtin_pdf_reader) ) -> false
    in
    if not shape_ok
    then Error ("rendition shape does not match format " ^ format_token format)
    else Ok { source_sha256; renderer; format; pages; pdf; text })
;;

let page_count (r : rendition) =
  match r.pages with
  | From_pdf { boxes; _ } -> List.length boxes
  | Prerendered { images } -> List.length images
;;

(* --- Strict JSON codecs -------------------------------------------------- *)

let assoc_field fields name =
  match List.assoc_opt name fields with
  | Some v -> Ok v
  | None -> Error ("missing field " ^ name)
;;

let expect_object = function
  | `Assoc fields -> Ok fields
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    Error "expected JSON object"
;;

let expect_string name = function
  | `String s -> Ok s
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _ ->
    Error ("field " ^ name ^ " must be a string")
;;

let expect_int name = function
  | `Int n -> Ok n
  | `Null | `Bool _ | `Intlit _ | `Float _ | `String _ | `Assoc _ | `List _ ->
    Error ("field " ^ name ^ " must be an int")
;;

let expect_float name = function
  | `Float f -> Ok f
  | `Int n -> Ok (float_of_int n)
  | `Null | `Bool _ | `Intlit _ | `String _ | `Assoc _ | `List _ ->
    Error ("field " ^ name ^ " must be a number")
;;

let expect_list name = function
  | `List xs -> Ok xs
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ ->
    Error ("field " ^ name ^ " must be a list")
;;

let sha256_field fields name ~invalid =
  let* hex = assoc_field fields name >>= expect_string name in
  Agent_core_sha256.of_hex hex
  |> Result.map_error (fun (_ : Agent_core_sha256.hex_error) -> invalid)
;;

let sha256_to_json sha256 = `String (Agent_core_sha256.to_hex sha256)

let renderer_to_json r =
  `Assoc
    [ "runtime", `String (Lane_addon_types.runtime_to_string r.runtime)
    ; "image_digest", `String r.image_digest
    ; "revision", `String r.revision
    ]
;;

let renderer_of_json json =
  let* fields = expect_object json in
  let* rt_raw = assoc_field fields "runtime" >>= expect_string "runtime" in
  let* runtime =
    match Lane_addon_types.runtime_of_string rt_raw with
    | Some rt -> Ok rt
    | None -> Error ("unknown runtime: " ^ rt_raw)
  in
  let* image_digest = assoc_field fields "image_digest" >>= expect_string "image_digest" in
  let* revision = assoc_field fields "revision" >>= expect_string "revision" in
  if String.equal (String.trim image_digest) "" || String.equal (String.trim revision) ""
  then Error "renderer fields must be non-empty"
  else Ok { runtime; image_digest; revision }
;;

let page_box_to_json (b : page_box) =
  `Assoc
    [ "index", `Int b.index
    ; "width_pt", `Float b.width_pt
    ; "height_pt", `Float b.height_pt
    ]
;;

let page_box_of_json json =
  let* fields = expect_object json in
  let* index = assoc_field fields "index" >>= expect_int "index" in
  let* width_pt = assoc_field fields "width_pt" >>= expect_float "width_pt" in
  let* height_pt = assoc_field fields "height_pt" >>= expect_float "height_pt" in
  let box = { index; width_pt; height_pt } in
  let* () = validate_page_box box in
  Ok box
;;

let page_image_to_json (img : page_image) =
  `Assoc
    [ "index", `Int img.index
    ; "png_sha256", sha256_to_json img.png_sha256
    ; "width_px", `Int img.width_px
    ; "height_px", `Int img.height_px
    ]
;;

let page_image_of_json json =
  let* fields = expect_object json in
  let* index = assoc_field fields "index" >>= expect_int "index" in
  let* png_sha256 =
    sha256_field fields "png_sha256" ~invalid:"page image sha256 is invalid"
  in
  let* width_px = assoc_field fields "width_px" >>= expect_int "width_px" in
  let* height_px = assoc_field fields "height_px" >>= expect_int "height_px" in
  let img = { index; png_sha256; width_px; height_px } in
  let* () = validate_page_image img in
  Ok img
;;

let pages_to_json = function
  | From_pdf { boxes; first } ->
    `Assoc
      [ "kind", `String "from_pdf"
      ; "boxes", `List (List.map page_box_to_json boxes)
      ; "first", page_image_to_json first
      ]
  | Prerendered { images } ->
    `Assoc
      [ "kind", `String "prerendered"
      ; "images", `List (List.map page_image_to_json images)
      ]
;;

;;

let pages_of_json json =
  let* fields = expect_object json in
  let* kind = assoc_field fields "kind" >>= expect_string "kind" in
  match kind with
  | "from_pdf" ->
    let* raw_boxes = assoc_field fields "boxes" >>= expect_list "boxes" in
    let* boxes = Masc_result_list.map page_box_of_json raw_boxes in
    let* first = assoc_field fields "first" >>= page_image_of_json in
    Ok (From_pdf { boxes; first })
  | "prerendered" ->
    let* raw_images = assoc_field fields "images" >>= expect_list "images" in
    let* images = Masc_result_list.map page_image_of_json raw_images in
    Ok (Prerendered { images })
  | other -> Error ("unknown pages kind: " ^ other)
;;

let pdf_to_json = function
  | Pdf_ready { sha256 } ->
    `Assoc [ "kind", `String "ready"; "sha256", sha256_to_json sha256 ]
  | Pdf_on_request -> `Assoc [ "kind", `String "on_request" ]
;;

let pdf_of_json json =
  let* fields = expect_object json in
  let* kind = assoc_field fields "kind" >>= expect_string "kind" in
  match kind with
  | "ready" ->
    let* sha256 = sha256_field fields "sha256" ~invalid:"invalid pdf sha256" in
    Ok (Pdf_ready { sha256 })
  | "on_request" -> Ok Pdf_on_request
  | other -> Error ("unknown pdf kind: " ^ other)
;;

let text_source_to_json = function
  | Extracted { sha256 } ->
    `Assoc [ "kind", `String "extracted"; "sha256", sha256_to_json sha256 ]
  | Builtin_pdf_reader -> `Assoc [ "kind", `String "builtin_pdf_reader" ]
;;

let text_source_of_json json =
  let* fields = expect_object json in
  let* kind = assoc_field fields "kind" >>= expect_string "kind" in
  match kind with
  | "extracted" ->
    let* sha256 = sha256_field fields "sha256" ~invalid:"invalid text sha256" in
    Ok (Extracted { sha256 })
  | "builtin_pdf_reader" -> Ok Builtin_pdf_reader
  | other -> Error ("unknown text_source kind: " ^ other)
;;

let rendition_to_json (r : rendition) =
  `Assoc
    [ "source_sha256", sha256_to_json r.source_sha256
    ; "renderer", renderer_to_json r.renderer
    ; "format", `String (format_token r.format)
    ; "page_count", `Int (page_count r)
    ; "pages", pages_to_json r.pages
    ; "pdf", pdf_to_json r.pdf
    ; "text", text_source_to_json r.text
    ]
;;

let rendition_of_json json =
  let* fields = expect_object json in
  let* source_sha256 =
    sha256_field fields "source_sha256" ~invalid:"invalid source_sha256"
  in
  let* renderer = assoc_field fields "renderer" >>= renderer_of_json in
  let* fmt_raw = assoc_field fields "format" >>= expect_string "format" in
  let* format =
    match format_of_token fmt_raw with
    | Some fmt -> Ok fmt
    | None -> Error ("unknown document format: " ^ fmt_raw)
  in
  let* pages = assoc_field fields "pages" >>= pages_of_json in
  let* pdf = assoc_field fields "pdf" >>= pdf_of_json in
  let* text = assoc_field fields "text" >>= text_source_of_json in
  make_rendition ~source_sha256 ~renderer ~format ~pages ~pdf ~text
;;

let refusal_to_json = function
  | Corrupt { evidence } ->
    `Assoc [ "kind", `String "corrupt"; "evidence", `String evidence ]
  | Empty_document -> `Assoc [ "kind", `String "empty_document" ]
  | Output_too_large { bytes } ->
    `Assoc [ "kind", `String "output_too_large"; "bytes", `Int bytes ]
;;

let refusal_of_json json =
  let* fields = expect_object json in
  let* kind = assoc_field fields "kind" >>= expect_string "kind" in
  match kind with
  | "corrupt" ->
    let* evidence = assoc_field fields "evidence" >>= expect_string "evidence" in
    Ok (Corrupt { evidence })
  | "empty_document" -> Ok Empty_document
  | "output_too_large" ->
    let* bytes = assoc_field fields "bytes" >>= expect_int "bytes" in
    if bytes < 0 then Error "output_too_large bytes must be non-negative"
    else Ok (Output_too_large { bytes })
  | other -> Error ("unknown refusal kind: " ^ other)
;;

let unavailable_to_json = function
  | Engine_unreachable (Lane_addon_lifecycle.Unreachable detail) ->
    `Assoc
      [ "kind", `String "engine_unreachable"
      ; "fault", `String "unreachable"
      ; "detail", `String detail
      ]
  | Engine_unreachable (Lane_addon_lifecycle.Identity_unreadable detail) ->
    `Assoc
      [ "kind", `String "engine_unreachable"
      ; "fault", `String "identity_unreadable"
      ; "detail", `String detail
      ]
  | Image_missing ->
    `Assoc
      [ "kind", `String "image_missing"
      ; "setup_command", `String "masc document-renderer-setup"
      ]
  | Spawn_failed detail ->
    `Assoc [ "kind", `String "spawn_failed"; "detail", `String detail ]
  | Timed_out -> `Assoc [ "kind", `String "timed_out" ]
  | Output_invalid detail ->
    `Assoc [ "kind", `String "output_invalid"; "detail", `String detail ]
  | Cancelled -> `Assoc [ "kind", `String "cancelled" ]
;;

let outcome_to_json = function
  | Rendered r ->
    `Assoc [ "status", `String "rendered"; "rendition", rendition_to_json r ]
  | Refused reason ->
    `Assoc [ "status", `String "refused"; "refusal", refusal_to_json reason ]
  | Unavailable reason ->
    `Assoc [ "status", `String "unavailable"; "unavailable", unavailable_to_json reason ]
;;

let outcome_of_json json =
  let* fields = expect_object json in
  let* status = assoc_field fields "status" >>= expect_string "status" in
  match status with
  | "rendered" ->
    let* r = assoc_field fields "rendition" >>= rendition_of_json in
    Ok (Rendered r)
  | "refused" ->
    let* reason = assoc_field fields "refusal" >>= refusal_of_json in
    Ok (Refused reason)
  | other -> Error ("cannot decode persisted outcome status: " ^ other)
;;

let rendition_etag ~renderer ~content_digest =
  let rkey = Agent_core_sha256.to_hex (renderer_key renderer) in
  let short_rkey = String.sub rkey 0 16 in
  Printf.sprintf "r-%s-%s" short_rkey (Agent_core_sha256.to_hex content_digest)
;;

(* --- Worker operations & container arguments ----------------------------- *)

type screen =
  | Phone
  | Laptop
  | Desktop

let screen_to_string = function
  | Phone -> "phone"
  | Laptop -> "laptop"
  | Desktop -> "desktop"
;;

let screen_of_string = function
  | "phone" -> Some Phone
  | "laptop" -> Some Laptop
  | "desktop" -> Some Desktop
  | _ -> None
;;

type operation =
  | Render of Document_format.t
  | Page of int
  | Pdf of Document_format.t
  | Export of Export_format.t
  | Export_page of Page_export_format.t
  | Look of
      { screen : screen
      ; first : int
      }
  | Workbook_losses

let worker_command = function
  | Render fmt -> [ "render"; format_token fmt ]
  | Page n -> [ "page"; string_of_int n ]
  | Pdf fmt -> [ "pdf"; format_token fmt ]
  | Export fmt -> [ "export"; Export_format.to_string fmt ]
  | Export_page fmt -> [ "export-page"; Page_export_format.to_string fmt ]
  | Look { screen; first } -> [ "look"; screen_to_string screen; string_of_int first ]
  | Workbook_losses -> [ "losses"; format_token Document_format.Xlsx ]
;;

let container_resources runtime =
  { Lane_addon_types.cpus = container_cpus
  ; memory_bytes = container_memory_bytes
  ; pids =
      (match runtime with
       | Lane_addon_types.Docker -> container_pids
       | Lane_addon_types.Apple_container -> None)
  ; max_reply_bytes = render_output_max_bytes
  }
;;

let container_create_arguments ~runtime ~name ~instance_id ~scope ~image op =
  let base =
    Lane_addon_engine.isolated_container_arguments
      ~runtime
      ~resources:(container_resources runtime)
      ~name
      ~instance_id
      ~state_owner:None
      ~scope:(Some scope)
      ()
  in
  base
  @ [ "--tmpfs"; tmpfs_spec; "--interactive"; "--"; image ]
  @ worker_command op
;;

let container_name runtime ~instance_id =
  match runtime with
  | Lane_addon_types.Docker ->
    "masc-doc-" ^ String.sub (Agent_core_sha256.hex instance_id) 0 24
  | Lane_addon_types.Apple_container -> Lane_addon_engine.apple_container_name instance_id
;;

(* --- Host-side output verification --------------------------------------- *)

let is_valid_utf8 s =
  let len = String.length s in
  let rec loop i =
    if i >= len
    then true
    else (
      let d = String.get_utf_8_uchar s i in
      if not (Uchar.utf_decode_is_valid d)
      then false
      else loop (i + Uchar.utf_decode_length d))
  in
  loop 0
;;

let parse_numbered_png ~prefix name =
  let suffix = ".png" in
  let around = String.length prefix + String.length suffix in
  if String.length name > around
     && String.starts_with ~prefix name
     && String.ends_with ~suffix name
  then (
    let body = String.sub name (String.length prefix) (String.length name - around) in
    if String.length body > 0
       && body.[0] <> '0'
       && String.for_all (fun c -> c >= '0' && c <= '9') body
    then int_of_string_opt body
    else None)
  else None
;;

let parse_page_png_name = parse_numbered_png ~prefix:"page-"

let allowed_render_entry format name =
  match name with
  | "manifest.json" -> true
  | "document.pdf" ->
    (match format with
     | Document_format.Hwp | Document_format.Hwpx -> false
     | Document_format.Pdf
     | Document_format.Doc
     | Document_format.Docx
     | Document_format.Xls
     | Document_format.Xlsx
     | Document_format.Ppt
     | Document_format.Pptx -> true)
  | "text.md" ->
    (match format with
     | Document_format.Pdf -> false
     | Document_format.Hwp
     | Document_format.Hwpx
     | Document_format.Doc
     | Document_format.Docx
     | Document_format.Xls
     | Document_format.Xlsx
     | Document_format.Ppt
     | Document_format.Pptx -> true)
  | other ->
    (match parse_page_png_name other, format with
     | Some 1, ( Document_format.Pdf
               | Document_format.Doc
               | Document_format.Docx
               | Document_format.Xls
               | Document_format.Xlsx
               | Document_format.Ppt
               | Document_format.Pptx ) -> true
     | Some n, (Document_format.Hwp | Document_format.Hwpx) when n >= 1 -> true
     | ( (Some _ | None)
       , ( Document_format.Pdf
         | Document_format.Hwp
         | Document_format.Hwpx
         | Document_format.Doc
         | Document_format.Docx
         | Document_format.Xls
         | Document_format.Xlsx
         | Document_format.Ppt
         | Document_format.Pptx ) ) -> false)
;;

let is_png_mime = function
  | Some Attachment_store.Image_png -> true
  | Some
      ( Attachment_store.Image_jpeg
      | Attachment_store.Image_webp
      | Attachment_store.Image_gif
      | Attachment_store.Document _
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
  | None -> false
;;

let verify_png_bytes ~index bytes =
  if not (is_png_mime (Attachment_store.sniff_mime bytes))
  then Error (Output_invalid (Printf.sprintf "page-%d.png is not a valid PNG" index))
  else (
    match Attachment_store.detect_image_dimensions bytes with
    | Some (width_px, height_px) ->
      Ok { index; png_sha256 = Agent_core_sha256.digest_string bytes; width_px; height_px }
    | None ->
      Error (Output_invalid (Printf.sprintf "page-%d.png has invalid PNG dimensions" index)))
;;

let verify_pdf_bytes bytes =
  match Media_format.detect bytes with
  | Media_format.Document Document_format.Pdf -> Ok (Agent_core_sha256.digest_string bytes)
  | Media_format.Document
      ( Document_format.Hwp
      | Document_format.Hwpx
      | Document_format.Doc
      | Document_format.Docx
      | Document_format.Xls
      | Document_format.Xlsx
      | Document_format.Ppt
      | Document_format.Pptx )
  | Media_format.Encrypted _
  | Media_format.Unknown _ ->
    Error (Output_invalid "document.pdf failed PDF format verification")
;;

type validated_render =
  { rendition : rendition
  ; pdf_bytes : string option
  ; page_pngs : (int * string) list
  ; text_md : string option
  }

let validate_render_tar ~source_sha256 ~renderer ~format archive =
  match
    Document_renderer_tar.extract_closed
      ~allowed:(allowed_render_entry format)
      ~max_bytes:render_output_max_bytes
      archive
  with
  | Error err -> Error (Output_invalid (Document_renderer_tar.error_to_string err))
  | Ok entries ->
    let find name = List.assoc_opt name entries in
    let* manifest_raw =
      match find "manifest.json" with
      | Some s -> Ok s
      | None -> Error (Output_invalid "missing manifest.json")
    in
    let* manifest_json =
      match Yojson.Safe.from_string manifest_raw with
      | j -> Ok j
      | exception Yojson.Json_error msg ->
        Error (Output_invalid ("invalid manifest.json: " ^ msg))
    in
    let* fields =
      expect_object manifest_json |> Result.map_error (fun m -> Output_invalid m)
    in
    let* declared_fmt =
      (assoc_field fields "format" >>= expect_string "format")
      |> Result.map_error (fun m -> Output_invalid m)
    in
    let* () =
      if String.equal declared_fmt (format_token format)
      then Ok ()
      else Error (Output_invalid ("manifest format mismatch: " ^ declared_fmt))
    in
    let* pages_kind =
      (assoc_field fields "pages_kind" >>= expect_string "pages_kind")
      |> Result.map_error (fun m -> Output_invalid m)
    in
    let* text, text_md =
      match format with
      | Document_format.Pdf ->
        (match find "text.md" with
         | None -> Ok (Builtin_pdf_reader, None)
         | Some _ -> Error (Output_invalid "unexpected text.md for PDF"))
      | Document_format.Hwp
      | Document_format.Hwpx
      | Document_format.Doc
      | Document_format.Docx
      | Document_format.Xls
      | Document_format.Xlsx
      | Document_format.Ppt
      | Document_format.Pptx ->
        (match find "text.md" with
         | None -> Error (Output_invalid "missing text.md")
         | Some raw when not (is_valid_utf8 raw) ->
           Error (Output_invalid "text.md is not valid UTF-8")
         | Some raw ->
           Ok (Extracted { sha256 = Agent_core_sha256.digest_string raw }, Some raw))
    in
    let* pdf, pdf_bytes =
      match format with
      | Document_format.Hwp | Document_format.Hwpx ->
        (match find "document.pdf" with
         | None -> Ok (Pdf_on_request, None)
         | Some _ -> Error (Output_invalid "unexpected document.pdf for HWP/HWPX render"))
      | Document_format.Pdf
      | Document_format.Doc
      | Document_format.Docx
      | Document_format.Xls
      | Document_format.Xlsx
      | Document_format.Ppt
      | Document_format.Pptx ->
        (match find "document.pdf" with
         | None -> Error (Output_invalid "missing document.pdf")
         | Some raw ->
           let* pdf_sha = verify_pdf_bytes raw in
           Ok (Pdf_ready { sha256 = pdf_sha }, Some raw))
    in
    let* pages, page_pngs =
      match format, pages_kind with
      | (Document_format.Hwp | Document_format.Hwpx), "prerendered" ->
        let* declared_pages =
          (assoc_field fields "pages" >>= expect_list "pages")
          |> Result.map_error (fun m -> Output_invalid m)
        in
        let expected_count = List.length declared_pages in
        if expected_count <= 0
        then Error (Output_invalid "manifest pages list is empty")
        else (
          let png_entries =
            List.filter_map
              (fun (name, payload) ->
                 Option.map (fun idx -> idx, payload) (parse_page_png_name name))
              entries
            |> List.sort (fun (a, _) (b, _) -> Int.compare a b)
          in
          if List.length png_entries <> expected_count
          then Error (Output_invalid "PNG count does not match manifest pages")
          else (
            let* images_rev =
              List.fold_left
                (fun acc (idx, bytes) ->
                   let* acc = acc in
                   let* img = verify_png_bytes ~index:idx bytes in
                   Ok (img :: acc))
                (Ok [])
                png_entries
            in
            Ok (Prerendered { images = List.rev images_rev }, png_entries)))
      | ( ( Document_format.Pdf
          | Document_format.Doc
          | Document_format.Docx
          | Document_format.Xls
          | Document_format.Xlsx
          | Document_format.Ppt
          | Document_format.Pptx )
        , "from_pdf" ) ->
        let* raw_boxes =
          (assoc_field fields "boxes" >>= expect_list "boxes")
          |> Result.map_error (fun m -> Output_invalid m)
        in
        let* boxes =
          Masc_result_list.map page_box_of_json raw_boxes
          |> Result.map_error (fun m -> Output_invalid m)
        in
        let* first_bytes =
          match find "page-1.png" with
          | Some b -> Ok b
          | None -> Error (Output_invalid "missing page-1.png")
        in
        let* first = verify_png_bytes ~index:1 first_bytes in
        Ok (From_pdf { boxes; first }, [ 1, first_bytes ])
      | ( ( Document_format.Pdf
          | Document_format.Hwp
          | Document_format.Hwpx
          | Document_format.Doc
          | Document_format.Docx
          | Document_format.Xls
          | Document_format.Xlsx
          | Document_format.Ppt
          | Document_format.Pptx )
        , other ) -> Error (Output_invalid ("unexpected pages_kind: " ^ other))
    in
    let* rendition =
      make_rendition ~source_sha256 ~renderer ~format ~pages ~pdf ~text
      |> Result.map_error (fun m -> Output_invalid m)
    in
    Ok { rendition; pdf_bytes; page_pngs; text_md }
;;

let validate_page_tar ~page archive =
  if page <= 0
  then Error (Output_invalid "page index must be positive")
  else (
    let expected = Printf.sprintf "page-%d.png" page in
    match
      Document_renderer_tar.extract_closed
        ~allowed:(String.equal expected)
        ~max_bytes:render_output_max_bytes
        archive
    with
    | Error err -> Error (Output_invalid (Document_renderer_tar.error_to_string err))
    | Ok [ (_, bytes) ] ->
      let* img = verify_png_bytes ~index:page bytes in
      Ok (bytes, img)
    | Ok [] -> Error (Output_invalid ("missing " ^ expected))
    | Ok (_ :: _ :: _) -> Error (Output_invalid "unexpected extra tar entries"))
;;

let validate_pdf_tar archive =
  match
    Document_renderer_tar.extract_closed
      ~allowed:(String.equal "document.pdf")
      ~max_bytes:render_output_max_bytes
      archive
  with
  | Error err -> Error (Output_invalid (Document_renderer_tar.error_to_string err))
  | Ok [ (_, bytes) ] ->
    let* sha = verify_pdf_bytes bytes in
    Ok (bytes, sha)
  | Ok [] -> Error (Output_invalid "missing document.pdf")
  | Ok (_ :: _ :: _) -> Error (Output_invalid "unexpected extra tar entries")
;;

let document_format_equal a b = String.equal (format_token a) (format_token b)

let verify_document_bytes ~name ~expected bytes =
  match Media_format.detect bytes with
  | Media_format.Document detected when document_format_equal detected expected -> Ok ()
  | Media_format.Document detected ->
    Error
      (Output_invalid
         (Printf.sprintf
            "%s detected as %s, expected %s"
            name
            (format_token detected)
            (format_token expected)))
  | Media_format.Encrypted _ -> Error (Output_invalid (name ^ " is encrypted"))
  | Media_format.Unknown _ ->
    Error
      (Output_invalid
         (Printf.sprintf "%s failed %s format verification" name (format_token expected)))
;;

let verify_text_bytes ~name bytes =
  if is_valid_utf8 bytes
  then Ok ()
  else Error (Output_invalid (name ^ " is not valid UTF-8"))
;;

let validate_exported_tar ~expected_name ~expected_token ~verify archive =
  let allowed name =
    String.equal name "manifest.json" || String.equal name expected_name
  in
  match
    Document_renderer_tar.extract_closed
      ~allowed
      ~max_bytes:render_output_max_bytes
      archive
  with
  | Error err -> Error (Output_invalid (Document_renderer_tar.error_to_string err))
  | Ok entries ->
    let find name = List.assoc_opt name entries in
    let* manifest_raw =
      match find "manifest.json" with
      | Some s -> Ok s
      | None -> Error (Output_invalid "missing manifest.json")
    in
    let* manifest_json =
      match Yojson.Safe.from_string manifest_raw with
      | j -> Ok j
      | exception Yojson.Json_error msg ->
        Error (Output_invalid ("invalid manifest.json: " ^ msg))
    in
    let* fields =
      expect_object manifest_json |> Result.map_error (fun m -> Output_invalid m)
    in
    let* declared_fmt =
      (assoc_field fields "format" >>= expect_string "format")
      |> Result.map_error (fun m -> Output_invalid m)
    in
    let* () =
      if String.equal declared_fmt expected_token
      then Ok ()
      else
        Error
          (Output_invalid
             (Printf.sprintf
                "export manifest format mismatch: expected %s, got %s"
                expected_token
                declared_fmt))
    in
    let* declared_filename =
      (assoc_field fields "filename" >>= expect_string "filename")
      |> Result.map_error (fun m -> Output_invalid m)
    in
    let* () =
      if String.equal declared_filename expected_name
      then Ok ()
      else
        Error
          (Output_invalid
             (Printf.sprintf
                "export manifest filename mismatch: expected %s, got %s"
                expected_name
                declared_filename))
    in
    let* bytes =
      match find expected_name with
      | Some b -> Ok b
      | None -> Error (Output_invalid ("missing " ^ expected_name))
    in
    if String.length bytes = 0
    then Error (Output_invalid (expected_name ^ " is empty"))
    else
      let* () = verify ~name:expected_name bytes in
      Ok (bytes, Agent_core_sha256.digest_string bytes)
;;

let validate_export_tar ~format =
  validate_exported_tar
    ~expected_name:(Export_format.output_filename format)
    ~expected_token:(Export_format.to_string format)
    ~verify:(verify_document_bytes ~expected:(Export_format.to_document_format format))
;;

let validate_page_export_tar ~format =
  validate_exported_tar
    ~expected_name:(Page_export_format.output_filename format)
    ~expected_token:(Page_export_format.to_string format)
    ~verify:
      (match format with
       | Page_export_format.Html | Page_export_format.Markdown -> verify_text_bytes
       | Page_export_format.Document format ->
         verify_document_bytes ~expected:(Export_format.to_document_format format))
;;

type formula_problem =
  { table : string
  ; cell : string
  ; written : string option
  ; why : string
  ; gives : string option
  }

type formulas =
  { kept : int
  ; problem_count : int
  ; problems : formula_problem list
  ; unread : int
  }

type reader_colors =
  | Light
  | Dark

type faint_group =
  { reader_colors : reader_colors list
  ; letters : string
  ; behind : string
  ; contrast : float
  ; needs : float
  ; screen : int option
  ; texts : int
  ; examples : string list
  }

type faint_letters =
  { count : int
  ; listed : faint_group list
  ; stopped : string option
  }

type open_question =
  { label : string
  ; pattern : string
  }

type open_questions =
  { open_count : int
  ; first_open : open_question list
  }

type look =
  { pictures : (int * string) list
  ; screens : int
  ; wider_by : int
  ; faint_letters : faint_letters
  ; open_questions : open_questions
  ; formulas : formulas option
  }

let expect_natural name json =
  let* n = expect_int name json in
  if n >= 0 then Ok n else Error (name ^ " must not be negative")
;;

let expect_count fields name = assoc_field fields name >>= expect_natural name

let optional_field fields name expect =
  match List.assoc_opt name fields with
  | None -> Ok None
  | Some value -> expect name value |> Result.map Option.some
;;

let formula_problem_of_json json =
  let* fields = expect_object json in
  let text name = assoc_field fields name >>= expect_string name in
  let text_if_any name = optional_field fields name expect_string in
  let* table = text "table" in
  let* cell = text "cell" in
  let* why = text "why" in
  let* written = text_if_any "formula" in
  let+ gives = text_if_any "gives" in
  { table; cell; written; why; gives }
;;

let formulas_of_json json =
  let* fields = expect_object json in
  let* kept = expect_count fields "kept" in
  let* problem_count = expect_count fields "problem_count" in
  let* listed = assoc_field fields "problems" >>= expect_list "problems" in
  let* problems = Masc_result_list.map formula_problem_of_json listed in
  let* unread = expect_count fields "unread" in
  if List.length problems > problem_count
  then Error "more problems than problem_count"
  else Ok { kept; problem_count; problems; unread }
;;

let reader_colors_to_string = function
  | Light -> "light"
  | Dark -> "dark"
;;

let reader_colors_of_json json =
  expect_string "colors" json
  >>= function
  | "light" -> Ok Light
  | "dark" -> Ok Dark
  | other -> Error ("unknown colors " ^ other)
;;

let faint_group_of_json json =
  let* fields = expect_object json in
  let field name expect = assoc_field fields name >>= expect name in
  let* listed = field "colors" expect_list in
  let* reader_colors = Masc_result_list.map reader_colors_of_json listed in
  let* letters = field "letters" expect_string in
  let* behind = field "behind" expect_string in
  let* contrast = field "contrast" expect_float in
  let* needs = field "needs" expect_float in
  let* screen = optional_field fields "screen" expect_natural in
  let* texts = expect_count fields "texts" in
  let* shown = field "examples" expect_list in
  let* examples = Masc_result_list.map (expect_string "examples") shown in
  if List.is_empty reader_colors
  then Error "faint letters without the colors that show them"
  else if List.length examples > texts
  then Error "more examples than texts"
  else Ok { reader_colors; letters; behind; contrast; needs; screen; texts; examples }
;;

let faint_letters_of_json json =
  let* fields = expect_object json in
  let* count = expect_count fields "count" in
  let* listed = assoc_field fields "listed" >>= expect_list "listed" in
  let* listed = Masc_result_list.map faint_group_of_json listed in
  let* stopped = optional_field fields "stopped" expect_string in
  if List.length listed > count
  then Error "more faint letters than count"
  else Ok { count; listed; stopped }
;;

let open_question_of_json json =
  let* fields = expect_object json in
  let* label = assoc_field fields "label" >>= expect_string "label" in
  let+ pattern = assoc_field fields "pattern" >>= expect_string "pattern" in
  { label; pattern }
;;

let open_questions_of_json json =
  let* fields = expect_object json in
  let* open_count = expect_count fields "count" in
  let* listed = assoc_field fields "listed" >>= expect_list "listed" in
  let* first_open = Masc_result_list.map open_question_of_json listed in
  if List.length first_open > open_count
  then Error "more questions than count"
  else Ok { open_count; first_open }
;;

let validate_look_tar ~first archive =
  let picture_number = parse_numbered_png ~prefix:"screen-" in
  let* entries =
    Document_renderer_tar.extract_closed
      ~allowed:(fun name ->
        String.equal name "manifest.json" || Option.is_some (picture_number name))
      ~max_bytes:render_output_max_bytes
      archive
    |> Result.map_error (fun err ->
      Output_invalid (Document_renderer_tar.error_to_string err))
  in
  let count name fields =
    expect_count fields name |> Result.map_error (fun m -> Output_invalid m)
  in
  let* manifest_raw =
    List.assoc_opt "manifest.json" entries
    |> Option.to_result ~none:(Output_invalid "missing manifest.json")
  in
  let* fields =
    match Yojson.Safe.from_string manifest_raw with
    | json -> expect_object json |> Result.map_error (fun m -> Output_invalid m)
    | exception Yojson.Json_error msg ->
      Error (Output_invalid ("invalid manifest.json: " ^ msg))
  in
  let* screens = count "screens" fields in
  let* wider_by = count "wider_by" fields in
  let* faint_letters =
    assoc_field fields "faint_letters"
    >>= faint_letters_of_json
    |> Result.map_error (fun m -> Output_invalid m)
  in
  let* open_questions =
    assoc_field fields "takes_any_answer"
    >>= open_questions_of_json
    |> Result.map_error (fun m -> Output_invalid m)
  in
  let* formulas =
    match List.assoc_opt "formulas" fields with
    | None -> Ok None
    | Some json ->
      formulas_of_json json
      |> Result.map Option.some
      |> Result.map_error (fun m -> Output_invalid m)
  in
  let pictures =
    List.filter_map
      (fun (name, bytes) -> Option.map (fun n -> n, bytes) (picture_number name))
      entries
    |> List.sort (fun (a, _) (b, _) -> Int.compare a b)
  in
  let in_order =
    List.equal Int.equal
      (List.map fst pictures)
      (List.init (List.length pictures) (fun i -> first + i))
  in
  let last = first + List.length pictures - 1 in
  if not in_order
  then Error (Output_invalid "the pictures do not start at the screen that was asked for")
  else if last > max screens (first - 1)
  then Error (Output_invalid "more pictures than the page has screens")
  else if List.is_empty pictures && first <= screens
  then Error (Output_invalid "no picture of a screen the page has")
  else
    let+ _ =
      Masc_result_list.map (fun (index, bytes) -> verify_png_bytes ~index bytes) pictures
    in
    { pictures; screens; wider_by; faint_letters; open_questions; formulas }
;;

type workbook_loss =
  { feature : Workbook_feature.t
  ; had : int
  ; lost : int
  ; examples : string list list
  }

type workbook_losses =
  { features : workbook_loss list
  ; gone : string list
  }

let validate_losses_tar archive =
  let* entries =
    Document_renderer_tar.extract_closed
      ~allowed:(String.equal "manifest.json")
      ~max_bytes:render_output_max_bytes
      archive
    |> Result.map_error (fun err -> Output_invalid (Document_renderer_tar.error_to_string err))
  in
  let* manifest_raw =
    List.assoc_opt "manifest.json" entries
    |> Option.to_result ~none:(Output_invalid "missing manifest.json")
  in
  let texts name json =
    let* items = expect_list name json in
    Masc_result_list.map (expect_string name) items
  in
  let loss json =
    let* fields = expect_object json in
    let* named = assoc_field fields "feature" >>= expect_string "feature" in
    let* feature =
      Workbook_feature.of_string named
      |> Option.to_result ~none:("unknown workbook feature: " ^ named)
    in
    let* had = assoc_field fields "had" >>= expect_int "had" in
    let* lost = assoc_field fields "lost" >>= expect_int "lost" in
    let* examples = assoc_field fields "examples" >>= expect_list "examples" in
    let* examples = Masc_result_list.map (texts "examples") examples in
    if lost < 1 || lost > had || List.is_empty examples || List.length examples > lost
    then Error ("the counts of " ^ named ^ " do not fit together")
    else Ok { feature; had; lost; examples }
  in
  let manifest json =
    let* fields = expect_object json in
    let* features = assoc_field fields "features" >>= expect_list "features" in
    let* features = Masc_result_list.map loss features in
    let+ gone = assoc_field fields "gone" >>= texts "gone" in
    { features; gone }
  in
  match Yojson.Safe.from_string manifest_raw with
  | json -> manifest json |> Result.map_error (fun m -> Output_invalid m)
  | exception Yojson.Json_error msg -> Error (Output_invalid ("invalid manifest.json: " ^ msg))
;;

(* --- Container execution runner ------------------------------------------ *)

type runner_reply =
  | Reply_tar of
      { stdout : string
      ; stderr : string
      }
  | Reply_refused of refusal
  | Reply_unavailable of unavailable

type runner =
  { resolve_renderer : unit -> (renderer, unavailable) result
  ; run :
      renderer:renderer ->
      base_path:string ->
      op:operation ->
      stdin:string ->
      runner_reply
  ; sweep_orphans : base_path:string -> (int, string) result
  }

exception Stream_limit_exceeded of int

let read_bounded_stream ~max_bytes flow =
  let buf = Buffer.create 4096 in
  let chunk = Cstruct.create 16384 in
  let rec loop () =
    match Eio.Flow.single_read flow chunk with
    | count ->
      let next_len = Buffer.length buf + count in
      if next_len > max_bytes
      then raise (Stream_limit_exceeded next_len);
      Buffer.add_string buf (Cstruct.to_string (Cstruct.sub chunk 0 count));
      loop ()
    | exception End_of_file -> Buffer.contents buf
  in
  loop ()
;;

let parse_refusal_line raw =
  let line = String.trim raw in
  let prefix = "MASC_DOC_REFUSAL:" in
  let plen = String.length prefix in
  if String.starts_with ~prefix line
  then (
    let rest = String.sub line plen (String.length line - plen) in
    match String.index_opt rest ':' with
    | None -> None
    | Some idx ->
      let kind = String.sub rest 0 idx in
      let detail = String.sub rest (idx + 1) (String.length rest - idx - 1) in
      (match kind with
       | "empty_document" -> Some Empty_document
       | "corrupt" -> Some (Corrupt { evidence = String.trim detail })
       | _ -> None))
  else None
;;

let parse_structured_refusal stderr =
  List.find_map parse_refusal_line (String.split_on_char '\n' stderr)
;;

type stderr_capture =
  { preview : Buffer.t
  ; line_buf : Buffer.t
  ; mutable line_overflow : bool
  ; mutable refusal : refusal option
  }

let create_stderr_capture () =
  { preview = Buffer.create 512
  ; line_buf = Buffer.create 256
  ; line_overflow = false
  ; refusal = None
  }
;;

let feed_stderr_line cap =
  (if Option.is_none cap.refusal && not cap.line_overflow
   then (
     match parse_refusal_line (Buffer.contents cap.line_buf) with
     | Some r -> cap.refusal <- Some r
     | None -> ()));
  Buffer.clear cap.line_buf;
  cap.line_overflow <- false
;;

let feed_stderr_chunk cap data =
  let len = String.length data in
  let remaining = stderr_evidence_max_bytes - Buffer.length cap.preview in
  if remaining > 0
  then Buffer.add_substring cap.preview data 0 (Int.min len remaining);
  let rec scan i =
    if i >= len
    then ()
    else (
      let nl =
        match String.index_from_opt data i '\n' with
        | Some idx -> idx
        | None -> len
      in
      let seg_len = nl - i in
      if Option.is_none cap.refusal && not cap.line_overflow && seg_len > 0
      then (
        let avail = stderr_evidence_max_bytes - Buffer.length cap.line_buf in
        if seg_len <= avail
        then Buffer.add_substring cap.line_buf data i seg_len
        else cap.line_overflow <- true);
      if nl < len
      then (
        feed_stderr_line cap;
        scan (nl + 1)))
  in
  scan 0
;;

let finish_stderr_capture cap =
  if Buffer.length cap.line_buf > 0 then feed_stderr_line cap;
  Buffer.contents cap.preview, cap.refusal
;;

let capture_stderr_chunks chunks =
  let cap = create_stderr_capture () in
  List.iter (feed_stderr_chunk cap) chunks;
  finish_stderr_capture cap
;;

let read_stderr_with_refusal flow =
  let cap = create_stderr_capture () in
  let chunk = Cstruct.create 4096 in
  let rec loop () =
    match Eio.Flow.single_read flow chunk with
    | count ->
      feed_stderr_chunk cap (Cstruct.to_string (Cstruct.sub chunk 0 count));
      loop ()
    | exception End_of_file -> finish_stderr_capture cap
  in
  loop ()
;;

let read_stderr_preview flow = fst (read_stderr_with_refusal flow)

let run_control ~command ~timeout_sec args =
  match Process_eio.get_proc_mgr (), Process_eio.get_clock () with
  | Ok mgr, Ok clock ->
    let run () =
      try
        Eio.Switch.run (fun sw ->
          let stdout_r, stdout_w = Eio.Process.pipe ~sw mgr in
          let stderr_r, stderr_w = Eio.Process.pipe ~sw mgr in
          let child =
            Eio.Process.spawn
              ~sw
              mgr
              ~stdin:(Eio.Flow.string_source "")
              ~stdout:stdout_w
              ~stderr:stderr_w
              (command :: args)
          in
          Eio.Flow.close stdout_w;
          Eio.Flow.close stderr_w;
          let stdout, stderr =
            Eio.Fiber.pair
              (fun () -> read_bounded_stream ~max_bytes:control_output_max_bytes stdout_r)
              (fun () -> read_stderr_preview stderr_r)
          in
          match Eio.Process.await child with
          | `Exited 0 -> Ok stdout
          | `Exited code -> Error (Printf.sprintf "exit %d: %s" code (String.trim stderr))
          | `Signaled signal -> Error (Printf.sprintf "signal %d" signal))
      with
      | Stream_limit_exceeded n ->
        Error (Printf.sprintf "%s control output exceeded limit (%d bytes)" command n)
      | (Eio.Io _ | Unix.Unix_error _ | Sys_error _) as exn -> Error (Printexc.to_string exn)
    in
    (match Eio.Time.with_timeout clock timeout_sec (fun () -> Ok (run ())) with
     | Ok res -> res
     | Error `Timeout ->
       Error (Printf.sprintf "%s command timed out after %.1fs" command timeout_sec))
  | Error _, (Ok _ | Error _) | Ok _, Error _ ->
    (match
       With_process.with_process_args_in
         command
         (Array.of_list (command :: args))
         In_channel.input_all
     with
     | out, Unix.WEXITED 0 -> Ok out
     | _, ((Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _) as status) ->
       Error (command ^ " " ^ With_process.status_to_string status)
     | exception (Unix.Unix_error _ | Sys_error _ as exn) -> Error (Printexc.to_string exn))
;;

let remove_container ~command runtime container_id =
  run_control
    ~command
    ~timeout_sec:(removal_timeout_sec runtime)
    (Lane_addon_engine.remove_arguments runtime container_id)
;;

(* The next server start removes what this could not. *)
let remove_finished_container ~command runtime container_id =
  Eio.Cancel.protect (fun () ->
    match remove_container ~command runtime container_id with
    | Ok (_ : string) -> ()
    | Error detail ->
      Log.Misc.warn "Document container %s was not removed: %s" container_id detail)
;;

(* The engine can go on creating after its command failed or was stopped, so
   the container may or may not be there. The name was chosen before create. *)
let remove_unfinished_container ~command runtime name =
  Eio.Cancel.protect (fun () -> ignore (remove_container ~command runtime name))
;;

(* Docker creates by the resolved image's immutable ID. Apple container creates
   by the tag, so nothing is started before the VM is seen to hold the resolved
   image and the isolation that was asked for. *)
let verify_created ~command ~runtime ~name ~image container_id =
  match runtime with
  | Lane_addon_types.Docker -> Ok ()
  | Lane_addon_types.Apple_container ->
    let* raw =
      run_control
        ~command
        ~timeout_sec:control_timeout_sec
        (Lane_addon_engine.inspect_arguments runtime container_id)
    in
    let* inspected_id =
      Lane_addon_engine.verify_container
        runtime
        ~name
        ~resources:(container_resources runtime)
        ~image
        raw
    in
    if String.equal inspected_id container_id
    then Ok ()
    else Error "container id changed after create"
;;

let container_runner ~runtime:configured_runtime ~command:command_of =
  let resolve_renderer () =
    match configured_runtime () with
    | Error detail -> Error (Spawn_failed detail)
    | Ok runtime ->
      let run = run_control ~command:(command_of runtime) ~timeout_sec:control_timeout_sec in
      (match run (Lane_addon_engine.info_arguments runtime) with
       | Error detail -> Error (Engine_unreachable (Lane_addon_lifecycle.Unreachable detail))
       | Ok info_raw ->
         (match Lane_addon_engine.engine_of_info runtime info_raw with
          | Error fault -> Error (Engine_unreachable fault)
          | Ok _engine ->
            (match Document_renderer_image.installed ~run runtime with
             | Error _ -> Error Image_missing
             | Ok image ->
               Ok
                 { runtime
                 ; image_digest = Lane_addon_engine.image_digest image
                 ; revision = Document_renderer_image.contract_revision
                 })))
  in
  let run ~renderer ~base_path ~op ~stdin =
    let runtime = renderer.runtime in
    let command = command_of runtime in
    match
      ( Process_eio.get_proc_mgr ()
      , Process_eio.get_clock ()
      , Lane_addon_engine.image_identity runtime renderer.image_digest )
    with
    | Error detail, _, _ | _, Error detail, _ | _, _, Error detail ->
      Reply_unavailable (Spawn_failed detail)
    | Ok mgr, Ok clock, Ok image ->
      let instance_id = Random_id.uuid_v7 () in
      let name = container_name runtime ~instance_id in
      let scope = container_scope ~base_path in
      let create_args =
        container_create_arguments
          ~runtime
          ~name
          ~instance_id
          ~scope
          ~image:
            (Lane_addon_engine.image_create_reference
               image
               ~requested:Document_renderer_image.image_name)
          op
      in
      let created =
        match run_control ~command ~timeout_sec:control_timeout_sec create_args with
        | Error detail -> Error detail
        | Ok raw ->
          let container_id = String.trim raw in
          if Lane_addon_engine.valid_id runtime container_id
          then Ok container_id
          else Error (Printf.sprintf "invalid container id from %s create" command)
        | exception (Eio.Cancel.Cancelled _ as exn) ->
          remove_unfinished_container ~command runtime name;
          raise exn
      in
      (match created with
       | Error detail ->
         remove_unfinished_container ~command runtime name;
         Reply_unavailable (Spawn_failed detail)
       | Ok container_id ->
         let start_args = Lane_addon_engine.start_arguments runtime container_id in
         let execute () =
           Eio.Switch.run (fun sw ->
             let stdin_r, stdin_w = Eio.Process.pipe ~sw mgr in
             let stdout_r, stdout_w = Eio.Process.pipe ~sw mgr in
             let stderr_r, stderr_w = Eio.Process.pipe ~sw mgr in
             let child =
               Eio.Process.spawn
                 ~sw
                 mgr
                 ~stdin:stdin_r
                 ~stdout:stdout_w
                 ~stderr:stderr_w
                 (command :: start_args)
             in
             Eio.Flow.close stdin_r;
             Eio.Flow.close stdout_w;
             Eio.Flow.close stderr_w;
             let write_stdin () =
               Fun.protect
                 ~finally:(fun () ->
                   try Eio.Flow.close stdin_w with
                   | Eio.Io _ | Unix.Unix_error _ -> ())
                 (fun () ->
                   try Eio.Flow.copy_string stdin stdin_w with
                   | Eio.Io _ | Unix.Unix_error (Unix.EPIPE, _, _) -> ())
             in
             let (), (stdout, (stderr, structured_refusal)) =
               Eio.Fiber.pair
                 write_stdin
                 (fun () ->
                    Eio.Fiber.pair
                      (fun () ->
                         read_bounded_stream ~max_bytes:render_output_max_bytes stdout_r)
                      (fun () -> read_stderr_with_refusal stderr_r))
             in
             match Eio.Process.await child with
             | `Exited 0 -> Reply_tar { stdout; stderr }
             | `Exited code ->
               (match structured_refusal with
                | Some refusal when code = 2 -> Reply_refused refusal
                | Some _ | None ->
                  Reply_unavailable
                    (Output_invalid
                       (Printf.sprintf "worker exited non-zero: %s" (String.trim stderr))))
             | `Signaled signal ->
               Reply_unavailable
                 (Spawn_failed (Printf.sprintf "worker killed by signal %d" signal)))
         in
         try
           Eio.Switch.run (fun sw ->
             Eio.Switch.on_release sw (fun () ->
               remove_finished_container ~command runtime container_id);
             match verify_created ~command ~runtime ~name ~image container_id with
             | Error detail -> Reply_unavailable (Spawn_failed detail)
             | Ok () ->
               (match
                  Eio.Time.with_timeout clock render_wall_clock_bound (fun () ->
                    Ok (execute ()))
                with
                | Ok reply -> reply
                | Error `Timeout -> Reply_unavailable Timed_out))
         with
         | Stream_limit_exceeded bytes -> Reply_refused (Output_too_large { bytes })
         | (Eio.Io _ | Unix.Unix_error _ | Sys_error _) as exn ->
           Reply_unavailable (Spawn_failed (Printexc.to_string exn)))
  in
  let sweep_orphans ~base_path =
    let scope = container_scope ~base_path in
    let* runtime = configured_runtime () in
    let command = command_of runtime in
    let* raw =
      run_control
        ~command
        ~timeout_sec:control_timeout_sec
        (Lane_addon_engine.scoped_list_arguments runtime scope)
    in
    let* ids = Lane_addon_engine.listed_scoped_ids runtime ~scope raw in
    let removed =
      List.fold_left
        (fun count id ->
           match remove_container ~command runtime id with
           | Ok _ -> count + 1
           | Error _ -> count)
        0
        ids
    in
    Ok removed
  in
  { resolve_renderer; run; sweep_orphans }
;;

let default_runner () =
  container_runner
    ~runtime:Document_renderer_image.configured_runtime
    ~command:Document_renderer_image.command
;;

let sweep_orphan_containers ?(runner = default_runner ()) ~base_path () =
  runner.sweep_orphans ~base_path
;;

(* --- Single-flight + FIFO serial queue ----------------------------------- *)

type 'a sync_waiter =
  { cond : Stdlib.Condition.t
  ; mutable result : 'a option
  }

type 'a waiter =
  | Eio_waiter of 'a Eio.Promise.u
  | Sync_waiter of 'a sync_waiter

type eio_serial_slot =
  { eio_resolver : unit Eio.Promise.u
  ; mutable eio_cancelled : bool
  ; mutable eio_granted : bool
  }

type sync_serial_slot =
  { sync_cond : Stdlib.Condition.t
  ; mutable sync_granted : bool
  }

type serial_slot =
  | Serial_eio of eio_serial_slot
  | Serial_sync of sync_serial_slot

let coordinator_mu = Stdlib.Mutex.create ()
let serial_busy = ref false
let serial_queue : serial_slot Queue.t = Queue.create ()
let in_flight : (string, outcome waiter list ref) Hashtbl.t = Hashtbl.create 16

let rec release_serial_turn_unlocked () =
  if Queue.is_empty serial_queue
  then serial_busy := false
  else (
    match Queue.take serial_queue with
    | Serial_eio s ->
      if s.eio_cancelled
      then release_serial_turn_unlocked ()
      else (
        s.eio_granted <- true;
        Eio.Promise.resolve s.eio_resolver ())
    | Serial_sync s ->
      s.sync_granted <- true;
      Stdlib.Condition.signal s.sync_cond)
;;

let acquire_serial_turn () =
  let slot_opt =
    Stdlib.Mutex.protect coordinator_mu (fun () ->
      if not !serial_busy
      then (
        serial_busy := true;
        None)
      else (
        match Fs_compat.execution_context () with
        | Fs_compat.Eio_fiber ->
          let p, eio_resolver = Eio.Promise.create () in
          let entry = { eio_resolver; eio_cancelled = false; eio_granted = false } in
          Queue.add (Serial_eio entry) serial_queue;
          Some (`Eio (p, entry))
        | Fs_compat.Non_eio ->
          let sync_cond = Stdlib.Condition.create () in
          let entry = { sync_cond; sync_granted = false } in
          Queue.add (Serial_sync entry) serial_queue;
          Some (`Sync entry)))
  in
  match slot_opt with
  | None -> ()
  | Some (`Eio (p, s)) ->
    (try Eio.Promise.await p with
     | Eio.Cancel.Cancelled _ as exn ->
       Stdlib.Mutex.protect coordinator_mu (fun () ->
         if s.eio_granted then release_serial_turn_unlocked () else s.eio_cancelled <- true);
       raise exn
     | exn ->
       Stdlib.Mutex.protect coordinator_mu (fun () ->
         if s.eio_granted then release_serial_turn_unlocked () else s.eio_cancelled <- true);
       raise exn)
  | Some (`Sync s) ->
    Stdlib.Mutex.protect coordinator_mu (fun () ->
      while not s.sync_granted do
        Stdlib.Condition.wait s.sync_cond coordinator_mu
      done)
;;

let release_serial_turn () =
  Stdlib.Mutex.protect coordinator_mu release_serial_turn_unlocked
;;

let with_serial_turn fn =
  acquire_serial_turn ();
  Fun.protect ~finally:release_serial_turn fn
;;

let with_single_flight ~key compute =
  let join_state =
    Stdlib.Mutex.protect coordinator_mu (fun () ->
      match Hashtbl.find_opt in_flight key with
      | None ->
        Hashtbl.add in_flight key (ref []);
        `Leader
      | Some waiters ->
        (match Fs_compat.execution_context () with
         | Fs_compat.Eio_fiber ->
           let p, u = Eio.Promise.create () in
           waiters := Eio_waiter u :: !waiters;
           `Follow_eio p
         | Fs_compat.Non_eio ->
           let cond = Stdlib.Condition.create () in
           let w = { cond; result = None } in
           waiters := Sync_waiter w :: !waiters;
           `Follow_sync w))
  in
  match join_state with
  | `Follow_eio p -> Eio.Promise.await p
  | `Follow_sync w ->
    Stdlib.Mutex.protect coordinator_mu (fun () ->
      let rec wait () =
        match w.result with
        | Some res -> res
        | None ->
          Stdlib.Condition.wait w.cond coordinator_mu;
          wait ()
      in
      wait ())
  | `Leader ->
    let settled = ref None in
    let finish () =
      let outcome =
        match !settled with
        | Some value -> value
        | None -> Unavailable Cancelled
      in
      let waiters =
        Stdlib.Mutex.protect coordinator_mu (fun () ->
          let ws =
            match Hashtbl.find_opt in_flight key with
            | Some r -> List.rev !r
            | None -> []
          in
          Hashtbl.remove in_flight key;
          ws)
      in
      List.iter
        (function
          | Eio_waiter u -> Eio.Promise.resolve u outcome
          | Sync_waiter w ->
            Stdlib.Mutex.protect coordinator_mu (fun () ->
              w.result <- Some outcome;
              Stdlib.Condition.broadcast w.cond))
        waiters
    in
    Fun.protect ~finally:finish (fun () ->
      let res = with_serial_turn compute in
      settled := Some res;
      res)
;;

(* --- On-disk rendition cache --------------------------------------------- *)

let rendition_cache_dir ~base_path ~source_sha256 ~renderer =
  let store = Attachment_store.create ~base_path in
  Filename.concat
    (Attachment_store.renditions_dir store ~sha256:source_sha256)
    (Agent_core_sha256.to_hex (renderer_key renderer))
;;

let ensure_dir ~base_path dir =
  match Fs_compat.inspect_owned_directory_chain ~ownership_root:base_path dir with
  | Ok (Fs_compat.Owned_directory _) -> Ok ()
  | Error rej -> Error (Fs_compat.owned_directory_chain_rejection_to_string rej)
  | Ok Fs_compat.Owned_directory_missing ->
    (try
       Fs_compat.mkdir_p dir;
       Ok ()
     with
     | Unix.Unix_error (code, fn, arg) ->
       Error (Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message code))
     | Sys_error msg -> Error msg)
;;

let read_verified_file ~base_path ~path ~expected_sha256 =
  match Fs_compat.load_owned_regular_file ~ownership_root:base_path path with
  | Ok (Some bytes)
    when Agent_core_sha256.equal (Agent_core_sha256.digest_string bytes) expected_sha256 ->
    Some bytes
  | Ok (Some _ | None) | Error _ -> None
;;

let verify_cached_rendition ~base_path ~dir (r : rendition) =
  let pdf_ok =
    match r.pdf with
    | Pdf_on_request -> true
    | Pdf_ready { sha256 } ->
      Option.is_some
        (read_verified_file
           ~base_path
           ~path:(Filename.concat dir "document.pdf")
           ~expected_sha256:sha256)
  in
  let text_ok =
    match r.text with
    | Builtin_pdf_reader -> true
    | Extracted { sha256 } ->
      Option.is_some
        (read_verified_file
           ~base_path
           ~path:(Filename.concat dir "text.md")
           ~expected_sha256:sha256)
  in
  let pages_ok =
    match r.pages with
    | From_pdf { first; _ } ->
      Option.is_some
        (read_verified_file
           ~base_path
           ~path:(Filename.concat dir (Printf.sprintf "page-%d.png" first.index))
           ~expected_sha256:first.png_sha256)
    | Prerendered { images } ->
      List.for_all
        (fun (img : page_image) ->
           Option.is_some
             (read_verified_file
                ~base_path
                ~path:(Filename.concat dir (Printf.sprintf "page-%d.png" img.index))
                ~expected_sha256:img.png_sha256))
        images
  in
  pdf_ok && text_ok && pages_ok
;;

let load_cached_outcome ~base_path ~source_sha256 ~renderer =
  let dir = rendition_cache_dir ~base_path ~source_sha256 ~renderer in
  let outcome_path = Filename.concat dir "outcome.json" in
  match Fs_compat.load_owned_regular_file ~ownership_root:base_path outcome_path with
  | Ok (Some raw) ->
    (match Yojson.Safe.from_string raw with
     | json ->
       (match outcome_of_json json with
        | Ok (Rendered r) when renderer_equal r.renderer renderer && verify_cached_rendition ~base_path ~dir r ->
          Some (Rendered r)
        | Ok (Refused reason) -> Some (Refused reason)
        | Ok (Rendered _ | Unavailable _) | Error _ -> None)
     | exception Yojson.Json_error _ -> None)
  | Ok None | Error _ -> None
;;

let write_file_strict ~base_path ~dir ~name bytes =
  let* () = ensure_dir ~base_path dir in
  Fs_compat.save_file_atomic (Filename.concat dir name) bytes
;;

let persist_rendered ~base_path ~source_sha256 (validated : validated_render) =
  let dir =
    rendition_cache_dir ~base_path ~source_sha256 ~renderer:validated.rendition.renderer
  in
  let* () =
    match validated.pdf_bytes with
    | None -> Ok ()
    | Some bytes -> write_file_strict ~base_path ~dir ~name:"document.pdf" bytes
  in
  let* () =
    match validated.text_md with
    | None -> Ok ()
    | Some bytes -> write_file_strict ~base_path ~dir ~name:"text.md" bytes
  in
  let* () =
    List.fold_left
      (fun acc (idx, bytes) ->
         let* () = acc in
         write_file_strict ~base_path ~dir ~name:(Printf.sprintf "page-%d.png" idx) bytes)
      (Ok ())
      validated.page_pngs
  in
  let outcome_raw = Yojson.Safe.to_string (outcome_to_json (Rendered validated.rendition)) in
  write_file_strict ~base_path ~dir ~name:"outcome.json" outcome_raw
;;

let persist_refused ~base_path ~source_sha256 ~renderer refusal =
  let dir = rendition_cache_dir ~base_path ~source_sha256 ~renderer in
  let outcome_raw = Yojson.Safe.to_string (outcome_to_json (Refused refusal)) in
  write_file_strict ~base_path ~dir ~name:"outcome.json" outcome_raw
;;

let ensure_rendition
      ?(runner = default_runner ())
      ~base_path
      ~source_sha256
      ~format
      ~source_bytes
      ()
  =
  match runner.resolve_renderer () with
  | Error reason -> Unavailable reason
  | Ok renderer ->
    (match load_cached_outcome ~base_path ~source_sha256 ~renderer with
     | Some cached -> cached
     | None ->
       let key =
         Printf.sprintf
           "render:%s:%s:%s"
           base_path
           (Agent_core_sha256.to_hex source_sha256)
           (Agent_core_sha256.to_hex (renderer_key renderer))
       in
       with_single_flight ~key (fun () ->
         match load_cached_outcome ~base_path ~source_sha256 ~renderer with
         | Some cached -> cached
         | None ->
           (match runner.run ~renderer ~base_path ~op:(Render format) ~stdin:source_bytes with
            | Reply_unavailable reason -> Unavailable reason
            | Reply_refused reason ->
              ignore (persist_refused ~base_path ~source_sha256 ~renderer reason);
              Refused reason
            | Reply_tar { stdout; stderr = _ } ->
              (match validate_render_tar ~source_sha256 ~renderer ~format stdout with
               | Error reason -> Unavailable reason
               | Ok validated ->
                 (match persist_rendered ~base_path ~source_sha256 validated with
                  | Ok () -> Rendered validated.rendition
                  | Error msg -> Unavailable (Output_invalid ("cache persist failed: " ^ msg)))))))
;;

type page_error =
  | Page_out_of_range of
      { page : int
      ; page_count : int
      }
  | Page_refused of refusal
  | Page_unavailable of unavailable

let get_page_png
      ?(runner = default_runner ())
      ~base_path
      ~source_sha256
      ~format
      ~source_bytes
      ~page
      ()
  =
  match ensure_rendition ~runner ~base_path ~source_sha256 ~format ~source_bytes () with
  | Refused reason -> Error (Page_refused reason)
  | Unavailable reason -> Error (Page_unavailable reason)
  | Rendered r ->
    let count = page_count r in
    if page < 1 || page > count
    then Error (Page_out_of_range { page; page_count = count })
    else (
      let dir = rendition_cache_dir ~base_path ~source_sha256 ~renderer:r.renderer in
      let page_name = Printf.sprintf "page-%d.png" page in
      let page_path = Filename.concat dir page_name in
      let load_cached () =
        match Fs_compat.load_owned_regular_file ~ownership_root:base_path page_path with
        | Ok (Some bytes) when is_png_mime (Attachment_store.sniff_mime bytes) ->
          Some (bytes, Agent_core_sha256.digest_string bytes)
        | Ok (Some _ | None) | Error _ -> None
      in
      match load_cached () with
      | Some (bytes, sha) -> Ok (bytes, sha, r.renderer)
      | None ->
        (match r.pages with
         | Prerendered _ ->
           Error (Page_unavailable (Output_invalid "prerendered page missing from cache"))
         | From_pdf _ ->
           let pdf_bytes_opt =
             match format with
             | Document_format.Pdf -> Some source_bytes
             | Document_format.Hwp
             | Document_format.Hwpx
             | Document_format.Doc
             | Document_format.Docx
             | Document_format.Xls
             | Document_format.Xlsx
             | Document_format.Ppt
             | Document_format.Pptx ->
               (match r.pdf with
                | Pdf_ready { sha256 } ->
                  read_verified_file
                    ~base_path
                    ~path:(Filename.concat dir "document.pdf")
                    ~expected_sha256:sha256
                | Pdf_on_request -> None)
           in
           (match pdf_bytes_opt with
            | None ->
              Error (Page_unavailable (Output_invalid "cached document.pdf missing"))
            | Some pdf_bytes ->
              with_serial_turn (fun () ->
                match load_cached () with
                | Some (bytes, sha) -> Ok (bytes, sha, r.renderer)
                | None ->
                  (match
                     runner.run
                       ~renderer:r.renderer
                       ~base_path
                       ~op:(Page page)
                       ~stdin:pdf_bytes
                   with
                   | Reply_unavailable reason -> Error (Page_unavailable reason)
                   | Reply_refused reason -> Error (Page_refused reason)
                   | Reply_tar { stdout; stderr = _ } ->
                     (match validate_page_tar ~page stdout with
                      | Error reason -> Error (Page_unavailable reason)
                      | Ok (png_bytes, img) ->
                        ignore (write_file_strict ~base_path ~dir ~name:page_name png_bytes);
                        Ok (png_bytes, img.png_sha256, r.renderer)))))))
;;

let page_scaled_cache_path ~base_path ~source_sha256 ~renderer ~page ~max_px =
  if page < 1
  then Error (Printf.sprintf "invalid page index: %d" page)
  else if max_px <= 0
  then Error (Printf.sprintf "invalid max_px: %d" max_px)
  else (
    let quantized = Attachment_store.quantize_thumb_px max_px in
    let dir = rendition_cache_dir ~base_path ~source_sha256 ~renderer in
    Ok (Filename.concat dir (Printf.sprintf "page-%d_%d.png" page quantized)))
;;

type pdf_error =
  | Pdf_refused of refusal
  | Pdf_unavailable of unavailable

let get_rendition_pdf
      ?(runner = default_runner ())
      ~base_path
      ~source_sha256
      ~format
      ~source_bytes
      ()
  =
  match ensure_rendition ~runner ~base_path ~source_sha256 ~format ~source_bytes () with
  | Refused reason -> Error (Pdf_refused reason)
  | Unavailable reason -> Error (Pdf_unavailable reason)
  | Rendered r ->
    (match format with
     | Document_format.Pdf -> Ok (source_bytes, source_sha256, r.renderer)
     | Document_format.Hwp
     | Document_format.Hwpx
     | Document_format.Doc
     | Document_format.Docx
     | Document_format.Xls
     | Document_format.Xlsx
     | Document_format.Ppt
     | Document_format.Pptx ->
       let dir = rendition_cache_dir ~base_path ~source_sha256 ~renderer:r.renderer in
       let pdf_path = Filename.concat dir "document.pdf" in
       let read_pdf () =
         match Fs_compat.load_owned_regular_file ~ownership_root:base_path pdf_path with
         | Ok (Some bytes) ->
           (match Media_format.detect bytes with
            | Media_format.Document Document_format.Pdf ->
              Some (bytes, Agent_core_sha256.digest_string bytes)
            | Media_format.Document
                ( Document_format.Hwp
                | Document_format.Hwpx
                | Document_format.Doc
                | Document_format.Docx
                | Document_format.Xls
                | Document_format.Xlsx
                | Document_format.Ppt
                | Document_format.Pptx )
            | Media_format.Encrypted _
            | Media_format.Unknown _ ->
              None)
         | Ok None | Error _ -> None
       in
       (match read_pdf () with
        | Some (bytes, sha) -> Ok (bytes, sha, r.renderer)
        | None ->
          (match r.pdf with
           | Pdf_ready _ ->
             Error (Pdf_unavailable (Output_invalid "cached document.pdf missing"))
           | Pdf_on_request ->
             with_serial_turn (fun () ->
               match read_pdf () with
               | Some (bytes, sha) -> Ok (bytes, sha, r.renderer)
               | None ->
                 (match
                    runner.run
                      ~renderer:r.renderer
                      ~base_path
                      ~op:(Pdf format)
                      ~stdin:source_bytes
                  with
                  | Reply_unavailable reason -> Error (Pdf_unavailable reason)
                  | Reply_refused reason -> Error (Pdf_refused reason)
                  | Reply_tar { stdout; stderr = _ } ->
                    (match validate_pdf_tar stdout with
                     | Error reason -> Error (Pdf_unavailable reason)
                     | Ok (pdf_bytes, pdf_sha) ->
                       ignore
                         (write_file_strict ~base_path ~dir ~name:"document.pdf" pdf_bytes);
                       Ok (pdf_bytes, pdf_sha, r.renderer)))))))
;;

type text_error =
  | Pdf_uses_builtin_reader
  | Text_refused of refusal
  | Text_unavailable of unavailable

let get_extracted_text
      ?(runner = default_runner ())
      ~base_path
      ~source_sha256
      ~format
      ~source_bytes
      ()
  =
  match format with
  | Document_format.Pdf -> Error Pdf_uses_builtin_reader
  | Document_format.Hwp
  | Document_format.Hwpx
  | Document_format.Doc
  | Document_format.Docx
  | Document_format.Xls
  | Document_format.Xlsx
  | Document_format.Ppt
  | Document_format.Pptx ->
    (match ensure_rendition ~runner ~base_path ~source_sha256 ~format ~source_bytes () with
     | Refused reason -> Error (Text_refused reason)
     | Unavailable reason -> Error (Text_unavailable reason)
     | Rendered r ->
       (match r.text with
        | Builtin_pdf_reader -> Error Pdf_uses_builtin_reader
        | Extracted { sha256 } ->
          let dir = rendition_cache_dir ~base_path ~source_sha256 ~renderer:r.renderer in
          (match
             read_verified_file
               ~base_path
               ~path:(Filename.concat dir "text.md")
               ~expected_sha256:sha256
           with
           | Some text_md -> Ok (text_md, sha256, r.renderer)
           | None -> Error (Text_unavailable (Output_invalid "cached text.md missing")))))
;;

type export_error =
  | Export_refused of refusal
  | Export_unavailable of unavailable

let run_validated ~runner ~renderer ~base_path ~op ~validate input_tar =
  match runner.run ~renderer ~base_path ~op ~stdin:input_tar with
  | Reply_unavailable reason -> Error (Export_unavailable reason)
  | Reply_refused reason -> Error (Export_refused reason)
  | Reply_tar { stdout; stderr = _ } ->
    validate stdout |> Result.map_error (fun reason -> Export_unavailable reason)
;;

let export_document ?(runner = default_runner ()) ~base_path ~format ~input_tar () =
  match runner.resolve_renderer () with
  | Error reason -> Error (Export_unavailable reason)
  | Ok renderer ->
    with_serial_turn (fun () ->
      let+ bytes, sha =
        run_validated
          ~runner
          ~renderer
          ~base_path
          ~op:(Export format)
          ~validate:(validate_export_tar ~format)
          input_tar
      in
      bytes, sha, renderer)
;;

type 'input page_export_error =
  | Page_input of 'input
  | Page_export of export_error

let with_page ~runner ~base_path ~op ~validate ~input_tar =
  match runner.resolve_renderer () with
  | Error reason -> Error (Page_export (Export_unavailable reason))
  | Ok renderer ->
    with_serial_turn (fun () ->
      let* input_tar = input_tar () |> Result.map_error (fun error -> Page_input error) in
      let+ answer =
        run_validated ~runner ~renderer ~base_path ~op ~validate input_tar
        |> Result.map_error (fun error -> Page_export error)
      in
      answer, renderer)
;;

let export_page ?(runner = default_runner ()) ~base_path ~format ~input_tar () =
  let+ (bytes, sha), renderer =
    with_page ~runner ~base_path ~op:(Export_page format)
      ~validate:(validate_page_export_tar ~format) ~input_tar
  in
  bytes, sha, renderer
;;

let workbook_losses ?(runner = default_runner ()) ~base_path ~before ~after () =
  let* renderer =
    runner.resolve_renderer () |> Result.map_error (fun reason -> Export_unavailable reason)
  in
  let* input_tar =
    Document_renderer_tar.create_export_tar [ "before.xlsx", before; "after.xlsx", after ]
    |> Result.map_error (fun detail -> Export_unavailable (Spawn_failed detail))
  in
  with_serial_turn (fun () ->
    run_validated
      ~runner
      ~renderer
      ~base_path
      ~op:Workbook_losses
      ~validate:validate_losses_tar
      input_tar)
;;

let look_at_page ?(runner = default_runner ()) ~base_path ~screen ~first ~input_tar () =
  let+ look, _ =
    with_page ~runner ~base_path ~op:(Look { screen; first })
      ~validate:(validate_look_tar ~first) ~input_tar
  in
  look
;;
