open Json_decode_fields
open Wire_common

let ( let* ) = Result.bind

type kind =
  | Kind_image
  | Kind_audio
  | Kind_video
  | Kind_document

type t = {
  id : string;
  attachment_id : string;
  sha256 : string option;
  url : string;
  mime_type : string;
  kind : kind;
  bytes : int;
  width : int option;
  height : int option;
  filename : string option;
  origin : string option;
  retention : string option;
}

let equal_kind a b =
  match a, b with
  | Kind_image, Kind_image
  | Kind_audio, Kind_audio
  | Kind_video, Kind_video
  | Kind_document, Kind_document ->
      true
  | Kind_image, (Kind_audio | Kind_video | Kind_document)
  | Kind_audio, (Kind_image | Kind_video | Kind_document)
  | Kind_video, (Kind_image | Kind_audio | Kind_document)
  | Kind_document, (Kind_image | Kind_audio | Kind_video) ->
      false

let equal a b =
  String.equal a.id b.id
  && String.equal a.attachment_id b.attachment_id
  && Option.equal String.equal a.sha256 b.sha256
  && String.equal a.url b.url
  && String.equal a.mime_type b.mime_type
  && equal_kind a.kind b.kind
  && Int.equal a.bytes b.bytes
  && Option.equal Int.equal a.width b.width
  && Option.equal Int.equal a.height b.height
  && Option.equal String.equal a.filename b.filename
  && Option.equal String.equal a.origin b.origin
  && Option.equal String.equal a.retention b.retention

let kind_to_string = function
  | Kind_image -> "image"
  | Kind_audio -> "audio"
  | Kind_video -> "video"
  | Kind_document -> "document"

let kind_of_string raw =
  match String.lowercase_ascii (String.trim raw) with
  | "image" -> Some Kind_image
  | "audio" -> Some Kind_audio
  | "video" -> Some Kind_video
  | "document" | "pdf" | "file" -> Some Kind_document
  | _ -> None

let kind_of_mime mime =
  let low = String.lowercase_ascii (String.trim mime) in
  if String.starts_with ~prefix:"image/" low then Kind_image
  else if String.starts_with ~prefix:"audio/" low then Kind_audio
  else if String.starts_with ~prefix:"video/" low then Kind_video
  else Kind_document

let attachments_upload_path = "/api/v1/attachments"
let attachment_path_prefix = "/api/v1/attachments/"
let media_path_prefix = "/api/v1/media/"

type served_path = Attachment_id of string | Media_token of string

let served_path path =
  let rest prefix =
    String.sub path (String.length prefix) (String.length path - String.length prefix)
  in
  if String.starts_with ~prefix:attachment_path_prefix path then
    Some (Attachment_id (rest attachment_path_prefix))
  else if String.starts_with ~prefix:media_path_prefix path then
    Some (Media_token (rest media_path_prefix))
  else None

let strip_query path =
  match String.index_opt path '?' with
  | Some idx -> String.sub path 0 idx
  | None -> path

let is_attachment_path path = Option.is_some (served_path path)

let is_attachment_store_path path =
  let base = strip_query (String.trim path) in
  match served_path base with
  | Some (Attachment_id rest) ->
      let id_seg =
        match String.index_opt rest '/' with
        | Some idx -> String.sub rest 0 idx
        | None -> rest
      in
      not (String.equal id_seg "")
  | Some (Media_token _) | None -> false

let attachment_path id = attachment_path_prefix ^ percent_encode (String.trim id)

let attachment_meta_path id = attachment_path id ^ "/meta"

let canonical_attachment_base_path raw =
  let base = strip_query (String.trim raw) in
  if String.starts_with ~prefix:attachment_path_prefix base then
    let plen = String.length attachment_path_prefix in
    let rest = String.sub base plen (String.length base - plen) in
    let id_seg =
      match String.index_opt rest '/' with
      | Some idx -> String.sub rest 0 idx
      | None -> rest
    in
    attachment_path_prefix ^ id_seg
  else if String.starts_with ~prefix:media_path_prefix base then base
  else if String.length base > 0 && Char.equal base.[0] '/' then base
  else if String.equal base "" then ""
  else attachment_path base

let attachment_rendition_path raw =
  canonical_attachment_base_path raw ^ "/rendition"

let attachment_page_path ?max_px ~page raw =
  let p = Int.max 1 page in
  let base =
    Printf.sprintf "%s/pages/%d" (canonical_attachment_base_path raw) p
  in
  match max_px with
  | Some px when px > 0 -> Printf.sprintf "%s?max_px=%d" base px
  | Some _ | None -> base

let attachment_rendition_pdf_path ?(download = false) raw =
  let base = canonical_attachment_base_path raw ^ "/rendition.pdf" in
  if download then base ^ "?download=1" else base

let attachment_text_path raw = canonical_attachment_base_path raw ^ "/text"

let is_document_page_path path =
  let base = strip_query (String.trim path) in
  if not (String.starts_with ~prefix:attachment_path_prefix base) then false
  else
    let plen = String.length attachment_path_prefix in
    let rest = String.sub base plen (String.length base - plen) in
    match String.split_on_char '/' rest with
    | [ id; "pages"; page_str ] ->
        (not (String.equal id ""))
        &&
        (match int_of_string_opt page_str with
        | Some n -> n >= 1 && String.equal (Int.to_string n) page_str
        | None -> false)
    | [ _; _; _ ] | [] | [ _ ] | [ _; _ ] | _ :: _ :: _ :: _ :: _ -> false

let encode_filename_header raw =
  let trimmed = String.trim raw in
  if String.equal trimmed "" then ""
  else
    let base = Filename.basename trimmed in
    let clean = Buffer.create (String.length base) in
    String.iter
      (fun c ->
        let code = Char.code c in
        if code >= 0x20 && code <> 0x7F then Buffer.add_char clean c)
      base;
    percent_encode (String.trim (Buffer.contents clean))

let attachment_render_path ?format ?max_px ?(download = false) path =
  if not (is_attachment_path path) then path
  else
    let base = strip_query path in
    let params =
      (match format with
       | Some f when not (String.equal (String.trim f) "") ->
           [ "format=" ^ percent_encode (String.trim f) ]
       | Some _ | None -> [])
      @ (match max_px with
         | Some n when n > 0 -> [ Printf.sprintf "max_px=%d" n ]
         | Some _ | None -> [])
      @ if download then [ "download=1" ] else []
    in
    match params with
    | [] -> path
    | _ -> base ^ "?" ^ String.concat "&" params

let normalize_mime mime =
  match String.lowercase_ascii (String.trim mime) with
  | "image/jpg" -> "image/jpeg"
  | "audio/x-midi" | "audio/mid" -> "audio/midi"
  | "audio/x-wav" | "audio/wave" -> "audio/wav"
  | "audio/x-m4a" -> "audio/mp4"
  | "video/x-m4v" -> "video/mp4"
  | "application/haansofthwp"
  | "application/vnd.hancom.hwp"
  | "application/vnd.haansoft-hwp"
  | "application/x-hwp-v5" ->
      Document_format.wire_mime Document_format.Hwp
  | "application/hwpx"
  | "application/x-hwpx"
  | "application/vnd.hancom.hwpx"
  | "application/vnd.hancom.hwpx+zip" ->
      Document_format.wire_mime Document_format.Hwpx
  | other -> other

type document_format =
  | Doc_pdf
  | Doc_hwp
  | Doc_hwpx
  | Doc_doc
  | Doc_docx
  | Doc_xls
  | Doc_xlsx
  | Doc_ppt
  | Doc_pptx

let document_format_of_media = function
  | Document_format.Pdf -> Doc_pdf
  | Document_format.Hwp -> Doc_hwp
  | Document_format.Hwpx -> Doc_hwpx
  | Document_format.Doc -> Doc_doc
  | Document_format.Docx -> Doc_docx
  | Document_format.Xls -> Doc_xls
  | Document_format.Xlsx -> Doc_xlsx
  | Document_format.Ppt -> Doc_ppt
  | Document_format.Pptx -> Doc_pptx

let document_format_of_mime mime =
  Option.map document_format_of_media
    (Document_format.of_wire_mime (normalize_mime mime))

let is_document_mime mime = Option.is_some (document_format_of_mime mime)

let format_token_of_document_format = function
  | Doc_pdf -> "pdf"
  | Doc_hwp -> "hwp"
  | Doc_hwpx -> "hwpx"
  | Doc_doc -> "doc"
  | Doc_docx -> "docx"
  | Doc_xls -> "xls"
  | Doc_xlsx -> "xlsx"
  | Doc_ppt -> "ppt"
  | Doc_pptx -> "pptx"

let equal_document_format a b =
  String.equal
    (format_token_of_document_format a)
    (format_token_of_document_format b)

let document_format_of_token raw =
  match String.lowercase_ascii (String.trim raw) with
  | "pdf" -> Some Doc_pdf
  | "hwp" -> Some Doc_hwp
  | "hwpx" -> Some Doc_hwpx
  | "doc" -> Some Doc_doc
  | "docx" -> Some Doc_docx
  | "xls" -> Some Doc_xls
  | "xlsx" -> Some Doc_xlsx
  | "ppt" -> Some Doc_ppt
  | "pptx" -> Some Doc_pptx
  | _ -> None

let document_format_badge mime =
  match document_format_of_mime mime with
  | Some fmt -> String.uppercase_ascii (format_token_of_document_format fmt)
  | None -> "DOC"

let is_raster_image_mime mime =
  match normalize_mime mime with
  | "image/png" | "image/jpeg" | "image/webp" | "image/gif" -> true
  | _ -> false

let is_video_mime mime =
  match normalize_mime mime with
  | "video/mp4" | "video/webm" | "video/quicktime" -> true
  | _ -> false

let is_playable_media_mime mime =
  let norm = normalize_mime mime in
  is_video_mime norm || String.starts_with ~prefix:"audio/" norm

let max_non_video_upload_bytes = 20 * 1024 * 1024
let max_video_upload_bytes = 50 * 1024 * 1024

let max_upload_bytes_for_mime mime =
  if is_video_mime mime then max_video_upload_bytes
  else max_non_video_upload_bytes

let extension_of_mime mime =
  let mime = normalize_mime mime in
  match Document_format.of_wire_mime mime with
  | Some format -> Document_format.extension format
  | None ->
    (match mime with
     | "image/png" -> ".png"
     | "image/jpeg" -> ".jpg"
     | "image/webp" -> ".webp"
     | "image/gif" -> ".gif"
     | "audio/mpeg" -> ".mp3"
     | "audio/wav" -> ".wav"
     | "audio/ogg" -> ".ogg"
     | "audio/midi" -> ".mid"
     | "audio/mp4" -> ".m4a"
     | "audio/webm" -> ".webm"
     | "video/mp4" -> ".mp4"
     | "video/webm" -> ".webm"
     | "video/quicktime" -> ".mov"
     | _ -> ".bin")

let non_document_extension_mime_opt filename =
  let ext = String.lowercase_ascii (Filename.extension filename) in
  match ext with
  | ".png" -> Some "image/png"
  | ".jpg" | ".jpeg" -> Some "image/jpeg"
  | ".webp" -> Some "image/webp"
  | ".gif" -> Some "image/gif"
  | ".mp3" -> Some "audio/mpeg"
  | ".wav" -> Some "audio/wav"
  | ".ogg" | ".oga" -> Some "audio/ogg"
  | ".mid" | ".midi" -> Some "audio/midi"
  | ".m4a" -> Some "audio/mp4"
  | ".weba" -> Some "audio/webm"
  | ".mp4" | ".m4v" -> Some "video/mp4"
  | ".mov" -> Some "video/quicktime"
  | ".webm" -> Some "video/webm"
  | _ -> None

let supported_document_extensions =
  List.map Document_format.extension Document_format.all

let has_supported_media_extension path =
  let ext = String.lowercase_ascii (Filename.extension path) in
  Option.is_some (non_document_extension_mime_opt path)
  || List.exists (String.equal ext) supported_document_extensions

let starts_with_at ~offset ~prefix s =
  let plen = String.length prefix in
  offset >= 0 && offset + plen <= String.length s
  && String.sub s offset plen = prefix

let contains_sub_in_range ~needle ~haystack ~start ~stop =
  let nlen = String.length needle in
  let limit = Int.min stop (String.length haystack) in
  if nlen = 0 || start < 0 || start + nlen > limit then false
  else
    let rec loop i =
      if i + nlen > limit then false
      else
        let rec eq j =
          if j >= nlen then true
          else if Char.equal haystack.[i + j] needle.[j] then eq (j + 1)
          else false
        in
        if eq 0 then true else loop (i + 1)
    in
    loop start

let mp4_has_video_handler_in_range bytes ~start ~stop =
  let limit = Int.min stop (String.length bytes) in
  let rec loop i =
    if i + 16 > limit then false
    else if
      bytes.[i] = 'h'
      && bytes.[i + 1] = 'd'
      && bytes.[i + 2] = 'l'
      && bytes.[i + 3] = 'r'
      && bytes.[i + 12] = 'v'
      && bytes.[i + 13] = 'i'
      && bytes.[i + 14] = 'd'
      && bytes.[i + 15] = 'e'
    then true
    else loop (i + 1)
  in
  loop (Int.max 0 start)

let is_ftyp_container bytes =
  String.length bytes >= 12 && starts_with_at ~offset:4 ~prefix:"ftyp" bytes

let sniff_ftyp_mime bytes =
  let len = String.length bytes in
  if not (is_ftyp_container bytes) then None
  else
    let box_size =
      (Char.code bytes.[0] lsl 24)
      lor (Char.code bytes.[1] lsl 16)
      lor (Char.code bytes.[2] lsl 8)
      lor Char.code bytes.[3]
    in
    if box_size < 12 || box_size > len || box_size mod 4 <> 0 then None
    else
      let is_qt_brand b = String.equal b "qt  " in
      let is_audio_brand = function
        | "M4A " | "M4B " | "mp42" | "isom" | "dash" -> true
        | _ -> false
      in
      let is_iso_mp4_brand = function
        | "M4A " | "M4B " | "mp41" | "mp42" | "isom" | "iso2" | "dash" -> true
        | _ -> false
      in
      let is_video_brand = function
        | "M4V " | "m4v " | "3gp4" | "3gp5" | "3gp6" | "3g2a"
        | "avc1" | "hev1" | "hvc1" ->
            true
        | _ -> false
      in
      let major = String.sub bytes 8 4 in
      let compat_limit = Int.min box_size 128 in
      let rec scan_brands off has_qt has_audio has_iso has_video =
        if off + 4 > compat_limit then (has_qt, has_audio, has_iso, has_video)
        else
          let brand = String.sub bytes off 4 in
          scan_brands (off + 4)
            (has_qt || is_qt_brand brand)
            (has_audio || is_audio_brand brand)
            (has_iso || is_iso_mp4_brand brand)
            (has_video || is_video_brand brand)
      in
      let has_qt, has_audio, has_iso, has_video =
        scan_brands 16 (is_qt_brand major) (is_audio_brand major)
          (is_iso_mp4_brand major) (is_video_brand major)
      in
      if has_qt then Some "video/quicktime"
      else if has_video then Some "video/mp4"
      else if not has_iso then None
      else
        let has_vide_track =
          if len <= 512 * 1024 then
            mp4_has_video_handler_in_range bytes ~start:0 ~stop:len
          else
            mp4_has_video_handler_in_range bytes ~start:0 ~stop:(256 * 1024)
            || mp4_has_video_handler_in_range bytes
                 ~start:(len - (256 * 1024))
                 ~stop:len
        in
        if has_vide_track then Some "video/mp4"
        else if has_audio then Some "audio/mp4"
        else None

let is_ebml_webm_container bytes =
  let len = String.length bytes in
  len >= 16
  && starts_with_at ~offset:0 ~prefix:"\x1a\x45\xdf\xa3" bytes
  && contains_sub_in_range ~needle:"\x42\x82\x84webm" ~haystack:bytes ~start:4
       ~stop:(Int.min len 128)

let sniff_webm_mime bytes =
  if not (is_ebml_webm_container bytes) then None
  else
    let scan_stop = Int.min (String.length bytes) 65536 in
    let has_video =
      contains_sub_in_range ~needle:"V_VP8" ~haystack:bytes ~start:4
        ~stop:scan_stop
      || contains_sub_in_range ~needle:"V_VP9" ~haystack:bytes ~start:4
           ~stop:scan_stop
      || contains_sub_in_range ~needle:"V_AV1" ~haystack:bytes ~start:4
           ~stop:scan_stop
      || contains_sub_in_range ~needle:"\x83\x81\x01" ~haystack:bytes ~start:4
           ~stop:scan_stop
    in
    if has_video then Some "video/webm" else Some "audio/webm"

let is_mpeg_audio_frame_sync bytes =
  if String.length bytes < 4 then false
  else
    let b0 = Char.code bytes.[0] in
    let b1 = Char.code bytes.[1] in
    let b2 = Char.code bytes.[2] in
    let version = (b1 lsr 3) land 0x03 in
    let layer = (b1 lsr 1) land 0x03 in
    let bitrate_idx = (b2 lsr 4) land 0x0F in
    let sample_rate_idx = (b2 lsr 2) land 0x03 in
    b0 = 0xFF
    && (b1 land 0xE0) = 0xE0
    && version <> 0x01
    && layer <> 0x00
    && bitrate_idx <> 0x0F
    && sample_rate_idx <> 0x03

let looks_like_forbidden_markup bytes =
  let len = Int.min 512 (String.length bytes) in
  let prefix = String.lowercase_ascii (String.trim (String.sub bytes 0 len)) in
  String.starts_with ~prefix:"<svg" prefix
  || String.starts_with ~prefix:"<?xml" prefix
  || String.starts_with ~prefix:"<!doctype html" prefix
  || String.starts_with ~prefix:"<html" prefix

type sniff_result =
  | Sniff_ok of string
  | Sniff_encrypted of document_format option
  | Sniff_forbidden_markup
  | Sniff_unsupported

let sniff_non_document_magic bytes =
  let len = String.length bytes in
  if len = 0 then None
  else if len >= 8 && starts_with_at ~offset:0 ~prefix:"\137PNG\r\n\026\n" bytes then
    Some "image/png"
  else if
    len >= 3
    && Char.code bytes.[0] = 0xFF
    && Char.code bytes.[1] = 0xD8
    && Char.code bytes.[2] = 0xFF
  then Some "image/jpeg"
  else if
    len >= 6
    && (starts_with_at ~offset:0 ~prefix:"GIF87a" bytes
       || starts_with_at ~offset:0 ~prefix:"GIF89a" bytes)
  then Some "image/gif"
  else if
    len >= 12
    && starts_with_at ~offset:0 ~prefix:"RIFF" bytes
    && starts_with_at ~offset:8 ~prefix:"WEBP" bytes
  then Some "image/webp"
  else if
    len >= 12
    && starts_with_at ~offset:0 ~prefix:"RIFF" bytes
    && starts_with_at ~offset:8 ~prefix:"WAVE" bytes
  then Some "audio/wav"
  else if len >= 4 && starts_with_at ~offset:0 ~prefix:"OggS" bytes then
    Some "audio/ogg"
  else if len >= 4 && starts_with_at ~offset:0 ~prefix:"MThd" bytes then
    Some "audio/midi"
  else
    match sniff_ftyp_mime bytes with
    | Some _ as m -> m
    | None -> (
        match sniff_webm_mime bytes with
        | Some _ as m -> m
        | None ->
            if
              (len >= 3 && starts_with_at ~offset:0 ~prefix:"ID3" bytes)
              || is_mpeg_audio_frame_sync bytes
            then Some "audio/mpeg"
            else None)

let sniff_attachment ?filename bytes =
  if String.length bytes = 0 then Sniff_unsupported
  else if looks_like_forbidden_markup bytes then Sniff_forbidden_markup
  else
    match Media_format.detect bytes with
    | Media_format.Document fmt -> Sniff_ok (Document_format.wire_mime fmt)
    | Media_format.Encrypted fmt_opt ->
        Sniff_encrypted (Option.map document_format_of_media fmt_opt)
    | Media_format.Unknown
        (Media_format.Zip_package _ | Media_format.Compound_file _) ->
        (* Unrecognized ZIP or OLE2 container: never misclassify via filename. *)
        Sniff_unsupported
    | Media_format.Unknown Media_format.No_document_signature -> (
        match sniff_non_document_magic bytes with
        | Some mime -> Sniff_ok mime
        | None -> (
            match Option.bind filename non_document_extension_mime_opt with
            | Some mime -> Sniff_ok mime
            | None -> Sniff_unsupported))

let sniff_mime ?filename bytes =
  match sniff_attachment ?filename bytes with
  | Sniff_ok mime -> Some mime
  | Sniff_encrypted _ | Sniff_forbidden_markup | Sniff_unsupported -> None

let hex_digit_val c =
  match c with
  | '0' .. '9' -> Some (Char.code c - Char.code '0')
  | 'a' .. 'f' -> Some (10 + Char.code c - Char.code 'a')
  | 'A' .. 'F' -> Some (10 + Char.code c - Char.code 'A')
  | _ -> None

let percent_decode s =
  let len = String.length s in
  let buf = Buffer.create len in
  let rec loop i =
    if i >= len then Buffer.contents buf
    else if s.[i] = '%' && i + 2 < len then
      match hex_digit_val s.[i + 1], hex_digit_val s.[i + 2] with
      | Some hi, Some lo ->
          Buffer.add_char buf (Char.chr ((hi lsl 4) lor lo));
          loop (i + 3)
      | _ ->
          Buffer.add_char buf s.[i];
          loop (i + 1)
    else begin
      Buffer.add_char buf s.[i];
      loop (i + 1)
    end
  in
  loop 0

let unescape_shell_path s =
  let len = String.length s in
  let buf = Buffer.create len in
  let rec loop i =
    if i >= len then Buffer.contents buf
    else if s.[i] = '\\' && i + 1 < len then begin
      let next = s.[i + 1] in
      match next with
      | ' ' | '\'' | '"' | '(' | ')' | '[' | ']' | '&' | ';' | '!' | '#' | '$'
      | '~' | '\\' ->
          Buffer.add_char buf next;
          loop (i + 2)
      | _ ->
          Buffer.add_char buf '\\';
          loop (i + 1)
    end
    else begin
      Buffer.add_char buf s.[i];
      loop (i + 1)
    end
  in
  loop 0

let expand_tilde path =
  if String.starts_with ~prefix:"~/" path then
    match Sys.getenv_opt "HOME" with
    | Some home when not (String.equal (String.trim home) "") ->
        Filename.concat home (String.sub path 2 (String.length path - 2))
    | Some _ | None -> path
  else path

let normalize_pasted_path raw =
  let trimmed = String.trim raw in
  if
    String.equal trimmed ""
    || String.contains trimmed '\n'
    || String.contains trimmed '\r'
  then None
  else
    let unquoted, was_quoted =
      let len = String.length trimmed in
      if
        len >= 2
        && ((trimmed.[0] = '\'' && trimmed.[len - 1] = '\'')
            || (trimmed.[0] = '"' && trimmed.[len - 1] = '"'))
      then (String.sub trimmed 1 (len - 2), true)
      else (trimmed, false)
    in
    let decoded =
      if String.starts_with ~prefix:"file://localhost/" unquoted then
        percent_decode
          (String.sub unquoted 16 (String.length unquoted - 16))
      else if String.starts_with ~prefix:"file:///" unquoted then
        percent_decode (String.sub unquoted 7 (String.length unquoted - 7))
      else if was_quoted then unquoted
      else unescape_shell_path unquoted
    in
    let cleaned = expand_tilde (String.trim decoded) in
    if String.equal cleaned "" then None
    else if
      String.starts_with ~prefix:"/" cleaned
      || String.starts_with ~prefix:"./" cleaned
      || String.starts_with ~prefix:"../" cleaned
    then Some cleaned
    else None

let looks_like_document_container_prefix bytes =
  let len = String.length bytes in
  (len >= 4 && starts_with_at ~offset:0 ~prefix:"PK\003\004" bytes)
  || (len >= 8
     && starts_with_at ~offset:0
          ~prefix:"\208\207\017\224\161\177\026\225" bytes)

let sniff_file_contents path ~file_size =
  match open_in_bin path with
  | exception Sys_error _ -> None
  | ch ->
      Fun.protect
        ~finally:(fun () -> close_in_noerr ch)
        (fun () ->
          let buf = Bytes.create 512 in
          let n =
            try input ch buf 0 512 with Sys_error _ -> 0
          in
          if n <= 0 then None
          else
            let head = Bytes.sub_string buf 0 n in
            if
              looks_like_document_container_prefix head
              && Int64.compare file_size (Int64.of_int max_non_video_upload_bytes) <= 0
            then
              let total = Int64.to_int file_size in
              if total <= n then sniff_mime head
              else
                let rest_len = total - n in
                let full = Bytes.create total in
                Bytes.blit_string head 0 full 0 n;
                match really_input ch full n rest_len with
                | () -> sniff_mime (Bytes.unsafe_to_string full)
                | exception (End_of_file | Sys_error _) -> None
            else sniff_mime head)

let resolve_local_media_file raw =
  match normalize_pasted_path raw with
  | None -> None
  | Some path -> (
      let file_size_opt =
        try
          if Sys.file_exists path && not (Sys.is_directory path) then
            In_channel.with_open_bin path (fun ch ->
                let len = In_channel.length ch in
                if Int64.compare len 0L > 0 then Some len else None)
          else None
        with Sys_error _ -> None
      in
      match file_size_opt with
      | None -> None
      | Some file_size ->
          if has_supported_media_extension path then Some path
          else
            match sniff_file_contents path ~file_size with
            | Some _ -> Some path
            | None -> None)

(* Splits a paste at line breaks and at the spaces a shell would split on: a
   space that is neither escaped nor inside quotes. Each word keeps its quotes
   and escapes, so [resolve_local_media_file] can read it as it reads one path. *)
let split_pasted_words raw =
  let len = String.length raw in
  let word = Buffer.create 64 in
  let words = ref [] in
  let flush () =
    if Buffer.length word > 0 then begin
      words := Buffer.contents word :: !words;
      Buffer.clear word
    end
  in
  let rec loop i quote =
    if i >= len then flush ()
    else
      let c = raw.[i] in
      match quote with
      | Some q ->
          Buffer.add_char word c;
          loop (i + 1) (if Char.equal c q then None else quote)
      | None ->
          if Char.equal c '\\' && i + 1 < len then begin
            Buffer.add_char word c;
            Buffer.add_char word raw.[i + 1];
            loop (i + 2) None
          end
          else if Char.equal c '\'' || Char.equal c '"' then begin
            Buffer.add_char word c;
            loop (i + 1) (Some c)
          end
          else if
            Char.equal c ' ' || Char.equal c '\t' || Char.equal c '\n'
            || Char.equal c '\r'
          then begin
            flush ();
            loop (i + 1) None
          end
          else begin
            Buffer.add_char word c;
            loop (i + 1) None
          end
  in
  loop 0 None;
  List.rev !words

(* The files of every word, or none at all when one word is not a file. It stops
   at the first word that is not one, so ordinary text costs one lookup a pass. *)
let every_media_file words =
  let rec resolve acc = function
    | [] -> List.rev acc
    | word :: rest -> (
        match resolve_local_media_file word with
        | Some path -> resolve (path :: acc) rest
        | None -> [])
  in
  resolve [] words

(* Finder copies several files as one path per line, spaces left as they are, so a
   line is tried whole before the line is cut into words. *)
let pasted_media_files raw =
  let lines =
    List.filter
      (fun line -> not (String.equal line ""))
      (List.map String.trim (String.split_on_char '\n' raw))
  in
  match every_media_file lines with
  | _ :: _ as files -> files
  | [] -> every_media_file (split_pasted_words raw)

let decode_attachment_ref json =
  let* id_opt = optional_nonblank_string json "id" in
  let* att_id_opt = optional_nonblank_string json "attachment_id" in
  let* id, attachment_id =
    match id_opt, att_id_opt with
    | Some i, Some a -> Ok (i, a)
    | Some i, None -> Ok (i, i)
    | None, Some a -> Ok (a, a)
    | None, None ->
        Error "attachment ref requires non-blank 'id' or 'attachment_id'"
  in
  let* sha256 = optional_nonblank_string json "sha256" in
  let* url_opt = optional_nonblank_string json "url" in
  let url =
    match url_opt with
    | Some u -> u
    | None -> attachment_path attachment_id
  in
  let* mime_opt =
    match optional_nonblank_string json "mime_type" with
    | Ok (Some _ as m) -> Ok m
    | Ok None -> optional_nonblank_string json "mimeType"
    | Error _ as err -> err
  in
  let mime_type = Option.value mime_opt ~default:"application/octet-stream" in
  let* kind_str = optional_nonblank_string json "kind" in
  let kind =
    match Option.bind kind_str kind_of_string with
    | Some k -> k
    | None -> kind_of_mime mime_type
  in
  let* bytes_opt =
    match optional_int_field json "bytes" with
    | Ok (Some _ as b) -> Ok b
    | Ok None -> optional_int_field json "size"
    | Error _ as err -> err
  in
  let bytes = Int.max 0 (Option.value bytes_opt ~default:0) in
  let* width = optional_int_field json "width" in
  let* height = optional_int_field json "height" in
  let* filename =
    match optional_nonblank_string json "filename" with
    | Ok (Some _ as f) -> Ok f
    | Ok None -> optional_nonblank_string json "name"
    | Error _ as err -> err
  in
  let* origin = optional_nonblank_string json "origin" in
  let* retention = optional_nonblank_string json "retention" in
  Ok
    {
      id;
      attachment_id;
      sha256;
      url;
      mime_type;
      kind;
      bytes;
      width;
      height;
      filename;
      origin;
      retention;
    }

let decode_upload_response json =
  let* _, body = unwrap_v2_or_raw json in
  match optional_object_field body "data" with
  | Ok (Some data_obj) -> decode_attachment_ref data_obj
  | Ok None -> decode_attachment_ref body
  | Error _ as err -> err

let encode_attachment_ref (a : t) =
  let opt_field k f = function None -> [] | Some v -> [ (k, f v) ] in
  `Assoc
    ([
       ("attachment_id", `String a.attachment_id);
       ("id", `String a.id);
       ("url", `String a.url);
       ("mime_type", `String a.mime_type);
       ("kind", `String (kind_to_string a.kind));
       ("bytes", `Int a.bytes);
     ]
    @ opt_field "width" (fun n -> `Int n) a.width
    @ opt_field "height" (fun n -> `Int n) a.height
    @ opt_field "filename" (fun s -> `String s) a.filename)

let encode_user_block (a : t) =
  `Assoc
    [
      ("type", `String "attachment");
      ("attachment_id", `String a.attachment_id);
    ]

let format_bytes_short n =
  if n <= 0 then ""
  else if n < 1024 then Printf.sprintf "%dB" n
  else if n < 1024 * 1024 then Printf.sprintf "%dKB" ((n + 511) / 1024)
  else Printf.sprintf "%.1fMB" (float_of_int n /. (1024.0 *. 1024.0))

let document_chip_label mime =
  match Document_format.of_wire_mime (normalize_mime mime) with
  | Some format ->
      (* [extension] always starts with its dot. *)
      let extension = Document_format.extension format in
      String.sub extension 1 (String.length extension - 1)
  | None -> "file"

let format_chip (a : t) =
  let prefix =
    match a.kind with
    | Kind_image -> "img"
    | Kind_audio -> "audio"
    | Kind_video -> "video"
    | Kind_document -> document_chip_label a.mime_type
  in
  let name =
    match a.filename with
    | Some f when not (String.equal (String.trim f) "") -> Filename.basename f
    | Some _ | None ->
        let short =
          if String.length a.attachment_id > 12 then
            String.sub a.attachment_id 0 12
          else a.attachment_id
        in
        short ^ extension_of_mime a.mime_type
  in
  let detail =
    match a.width, a.height with
    | Some w, Some h when w > 0 && h > 0 -> Printf.sprintf " %dx%d" w h
    | _ ->
        let sz = format_bytes_short a.bytes in
        if String.equal sz "" then "" else " " ^ sz
  in
  Printf.sprintf "[%s: %s%s]" prefix name detail

(* --- Document rendition wire decoders (RFC §3.3 / §3.4) ------------------ *)

type rendition_renderer = {
  runtime : string;
  image_digest : string;
  revision : string;
}

type page_box = {
  index : int;
  width_pt : float;
  height_pt : float;
}

type page_image = {
  index : int;
  png_sha256 : string;
  width_px : int;
  height_px : int;
}

type rendition_pages =
  | Pages_from_pdf of { boxes : page_box list; first : page_image }
  | Pages_prerendered of { images : page_image list }

type rendition_pdf =
  | Pdf_ready of { sha256 : string }
  | Pdf_on_request

type rendition_text =
  | Text_extracted of { sha256 : string }
  | Text_builtin_pdf_reader

type rendition = {
  source_sha256 : string;
  renderer : rendition_renderer;
  format : document_format;
  page_count : int;
  pages : rendition_pages;
  pdf : rendition_pdf;
  text : rendition_text;
}

type rendition_refusal =
  | Refusal_corrupt of { evidence : string }
  | Refusal_empty_document
  | Refusal_output_too_large of { bytes : int }

type rendition_unavailable =
  | Unavailable_engine_unreachable of { fault : string; detail : string }
  | Unavailable_image_missing of { setup_command : string }
  | Unavailable_spawn_failed of { detail : string }
  | Unavailable_timed_out
  | Unavailable_output_invalid of { detail : string }
  | Unavailable_cancelled

type rendition_outcome =
  | Rendition_rendered of rendition
  | Rendition_refused of rendition_refusal
  | Rendition_unavailable of rendition_unavailable

let equal_rendition_renderer (a : rendition_renderer) (b : rendition_renderer) =
  String.equal a.runtime b.runtime
  && String.equal a.image_digest b.image_digest
  && String.equal a.revision b.revision

let equal_page_box (a : page_box) (b : page_box) =
  Int.equal a.index b.index
  && Float.equal a.width_pt b.width_pt
  && Float.equal a.height_pt b.height_pt

let equal_page_image (a : page_image) (b : page_image) =
  Int.equal a.index b.index
  && String.equal a.png_sha256 b.png_sha256
  && Int.equal a.width_px b.width_px
  && Int.equal a.height_px b.height_px

let equal_rendition_pages a b =
  match a, b with
  | Pages_from_pdf a, Pages_from_pdf b ->
      List.equal equal_page_box a.boxes b.boxes
      && equal_page_image a.first b.first
  | Pages_prerendered a, Pages_prerendered b ->
      List.equal equal_page_image a.images b.images
  | Pages_from_pdf _, Pages_prerendered _
  | Pages_prerendered _, Pages_from_pdf _ ->
      false

let equal_rendition_pdf a b =
  match a, b with
  | Pdf_ready a, Pdf_ready b -> String.equal a.sha256 b.sha256
  | Pdf_on_request, Pdf_on_request -> true
  | Pdf_ready _, Pdf_on_request | Pdf_on_request, Pdf_ready _ -> false

let equal_rendition_text a b =
  match a, b with
  | Text_extracted a, Text_extracted b -> String.equal a.sha256 b.sha256
  | Text_builtin_pdf_reader, Text_builtin_pdf_reader -> true
  | Text_extracted _, Text_builtin_pdf_reader
  | Text_builtin_pdf_reader, Text_extracted _ ->
      false

let equal_rendition (a : rendition) (b : rendition) =
  String.equal a.source_sha256 b.source_sha256
  && equal_rendition_renderer a.renderer b.renderer
  && equal_document_format a.format b.format
  && Int.equal a.page_count b.page_count
  && equal_rendition_pages a.pages b.pages
  && equal_rendition_pdf a.pdf b.pdf
  && equal_rendition_text a.text b.text

let equal_rendition_refusal a b =
  match a, b with
  | Refusal_corrupt a, Refusal_corrupt b -> String.equal a.evidence b.evidence
  | Refusal_empty_document, Refusal_empty_document -> true
  | Refusal_output_too_large a, Refusal_output_too_large b ->
      Int.equal a.bytes b.bytes
  | Refusal_corrupt _, (Refusal_empty_document | Refusal_output_too_large _)
  | Refusal_empty_document, (Refusal_corrupt _ | Refusal_output_too_large _)
  | Refusal_output_too_large _, (Refusal_corrupt _ | Refusal_empty_document) ->
      false

let equal_rendition_unavailable a b =
  match a, b with
  | Unavailable_engine_unreachable a, Unavailable_engine_unreachable b ->
      String.equal a.fault b.fault && String.equal a.detail b.detail
  | Unavailable_image_missing a, Unavailable_image_missing b ->
      String.equal a.setup_command b.setup_command
  | Unavailable_spawn_failed a, Unavailable_spawn_failed b ->
      String.equal a.detail b.detail
  | Unavailable_timed_out, Unavailable_timed_out -> true
  | Unavailable_output_invalid a, Unavailable_output_invalid b ->
      String.equal a.detail b.detail
  | Unavailable_cancelled, Unavailable_cancelled -> true
  | ( Unavailable_engine_unreachable _
    , ( Unavailable_image_missing _
      | Unavailable_spawn_failed _
      | Unavailable_timed_out
      | Unavailable_output_invalid _
      | Unavailable_cancelled ) )
  | ( Unavailable_image_missing _
    , ( Unavailable_engine_unreachable _
      | Unavailable_spawn_failed _
      | Unavailable_timed_out
      | Unavailable_output_invalid _
      | Unavailable_cancelled ) )
  | ( Unavailable_spawn_failed _
    , ( Unavailable_engine_unreachable _
      | Unavailable_image_missing _
      | Unavailable_timed_out
      | Unavailable_output_invalid _
      | Unavailable_cancelled ) )
  | ( Unavailable_timed_out
    , ( Unavailable_engine_unreachable _
      | Unavailable_image_missing _
      | Unavailable_spawn_failed _
      | Unavailable_output_invalid _
      | Unavailable_cancelled ) )
  | ( Unavailable_output_invalid _
    , ( Unavailable_engine_unreachable _
      | Unavailable_image_missing _
      | Unavailable_spawn_failed _
      | Unavailable_timed_out
      | Unavailable_cancelled ) )
  | ( Unavailable_cancelled
    , ( Unavailable_engine_unreachable _
      | Unavailable_image_missing _
      | Unavailable_spawn_failed _
      | Unavailable_timed_out
      | Unavailable_output_invalid _ ) ) ->
      false

let equal_rendition_outcome a b =
  match a, b with
  | Rendition_rendered a, Rendition_rendered b -> equal_rendition a b
  | Rendition_refused a, Rendition_refused b -> equal_rendition_refusal a b
  | Rendition_unavailable a, Rendition_unavailable b ->
      equal_rendition_unavailable a b
  | Rendition_rendered _, (Rendition_refused _ | Rendition_unavailable _)
  | Rendition_refused _, (Rendition_rendered _ | Rendition_unavailable _)
  | Rendition_unavailable _, (Rendition_rendered _ | Rendition_refused _) ->
      false

let required_positive_int_field json key =
  let* n = required_int_field json key in
  if n >= 1 then Ok n
  else Error (Printf.sprintf "field '%s' must be a positive integer" key)

let required_positive_float_field json key =
  match required_member json key with
  | Error _ as err -> err
  | Ok (`Float f) when Float.is_finite f && f > 0.0 -> Ok f
  | Ok (`Int i) when i > 0 -> Ok (float_of_int i)
  | Ok other -> field_type_error key "positive number" other

let decode_rendition_renderer json =
  let* runtime = required_nonempty_string_field json "runtime" in
  let* image_digest = required_nonempty_string_field json "image_digest" in
  let* revision = required_nonempty_string_field json "revision" in
  Ok { runtime; image_digest; revision }

let decode_page_box json =
  let* index = required_positive_int_field json "index" in
  let* width_pt = required_positive_float_field json "width_pt" in
  let* height_pt = required_positive_float_field json "height_pt" in
  Ok ({ index; width_pt; height_pt } : page_box)

let decode_page_image json =
  let* index = required_positive_int_field json "index" in
  let* png_sha256 = required_nonempty_string_field json "png_sha256" in
  let* width_px = required_positive_int_field json "width_px" in
  let* height_px = required_positive_int_field json "height_px" in
  Ok ({ index; png_sha256; width_px; height_px } : page_image)

let decode_rendition_pages json =
  let* kind = required_nonempty_string_field json "kind" in
  match kind with
  | "from_pdf" ->
      let* raw_boxes = required_list_field json "boxes" in
      let* boxes = decode_list "boxes" decode_page_box raw_boxes in
      if boxes = [] then Error "rendition pages.boxes must not be empty"
      else
        let* first_obj = required_object_field json "first" in
        let* first = decode_page_image first_obj in
        Ok (Pages_from_pdf { boxes; first })
  | "prerendered" ->
      let* raw_images = required_list_field json "images" in
      let* images = decode_list "images" decode_page_image raw_images in
      if images = [] then Error "rendition pages.images must not be empty"
      else Ok (Pages_prerendered { images })
  | other -> Error ("unknown rendition pages kind: " ^ other)

let decode_rendition_pdf json =
  let* kind = required_nonempty_string_field json "kind" in
  match kind with
  | "ready" ->
      let* sha256 = required_nonempty_string_field json "sha256" in
      Ok (Pdf_ready { sha256 })
  | "on_request" -> Ok Pdf_on_request
  | other -> Error ("unknown rendition pdf kind: " ^ other)

let decode_rendition_text json =
  let* kind = required_nonempty_string_field json "kind" in
  match kind with
  | "extracted" ->
      let* sha256 = required_nonempty_string_field json "sha256" in
      Ok (Text_extracted { sha256 })
  | "builtin_pdf_reader" -> Ok Text_builtin_pdf_reader
  | other -> Error ("unknown rendition text kind: " ^ other)

let decode_rendition json =
  let* source_sha256 = required_nonempty_string_field json "source_sha256" in
  let* renderer_obj = required_object_field json "renderer" in
  let* renderer = decode_rendition_renderer renderer_obj in
  let* fmt_raw = required_nonempty_string_field json "format" in
  let* format =
    match document_format_of_token fmt_raw with
    | Some fmt -> Ok fmt
    | None -> Error ("unknown rendition document format: " ^ fmt_raw)
  in
  let* page_count = required_positive_int_field json "page_count" in
  let* pages_obj = required_object_field json "pages" in
  let* pages = decode_rendition_pages pages_obj in
  let actual_pages =
    match pages with
    | Pages_from_pdf { boxes; _ } -> List.length boxes
    | Pages_prerendered { images } -> List.length images
  in
  if actual_pages <> page_count then
    Error
      (Printf.sprintf "rendition page_count (%d) does not match pages length (%d)"
         page_count actual_pages)
  else
    let* pdf_obj = required_object_field json "pdf" in
    let* pdf = decode_rendition_pdf pdf_obj in
    let* text_obj = required_object_field json "text" in
    let* text = decode_rendition_text text_obj in
    Ok { source_sha256; renderer; format; page_count; pages; pdf; text }

let decode_rendition_refusal json =
  let* kind = required_nonempty_string_field json "kind" in
  match kind with
  | "corrupt" ->
      let* evidence = required_string_field json "evidence" in
      Ok (Refusal_corrupt { evidence })
  | "empty_document" -> Ok Refusal_empty_document
  | "output_too_large" ->
      let* bytes = required_nonnegative_int_field json "bytes" in
      Ok (Refusal_output_too_large { bytes })
  | other -> Error ("unknown rendition refusal kind: " ^ other)

let decode_rendition_unavailable json =
  let* kind = required_nonempty_string_field json "kind" in
  match kind with
  | "engine_unreachable" ->
      let* fault = required_nonempty_string_field json "fault" in
      let* detail = required_string_field json "detail" in
      Ok (Unavailable_engine_unreachable { fault; detail })
  | "image_missing" ->
      let* setup_command = required_nonempty_string_field json "setup_command" in
      Ok (Unavailable_image_missing { setup_command })
  | "spawn_failed" ->
      let* detail = required_string_field json "detail" in
      Ok (Unavailable_spawn_failed { detail })
  | "timed_out" -> Ok Unavailable_timed_out
  | "output_invalid" ->
      let* detail = required_string_field json "detail" in
      Ok (Unavailable_output_invalid { detail })
  | "cancelled" -> Ok Unavailable_cancelled
  | other -> Error ("unknown rendition unavailable kind: " ^ other)

let decode_rendition_outcome json =
  let* status = required_nonempty_string_field json "status" in
  match status with
  | "rendered" ->
      let* r_obj = required_object_field json "rendition" in
      let* r = decode_rendition r_obj in
      Ok (Rendition_rendered r)
  | "refused" ->
      let* r_obj = required_object_field json "refusal" in
      let* r = decode_rendition_refusal r_obj in
      Ok (Rendition_refused r)
  | "unavailable" ->
      let* u_obj = required_object_field json "unavailable" in
      let* u = decode_rendition_unavailable u_obj in
      Ok (Rendition_unavailable u)
  | other -> Error ("unknown rendition status: " ^ other)

let decode_rendition_response json =
  let* _, body = unwrap_v2_or_raw json in
  match optional_object_field body "data" with
  | Ok (Some data_obj) -> decode_rendition_outcome data_obj
  | Ok None -> decode_rendition_outcome body
  | Error _ as err -> err
