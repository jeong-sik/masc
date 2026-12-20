module String_set = Set_util.StringSet

let dirname = "attachments"
let renditions_dirname = "renditions"
let id_prefix = "att_"
let url_prefix = "/api/v1/attachments/"
let default_max_bytes = 20 * 1024 * 1024
let default_max_video_bytes = 50 * 1024 * 1024
let default_ephemeral_max_entries = 500
let default_ephemeral_max_bytes = 20 * 1024 * 1024
let thumb_px_buckets = [ 160; 320; 640; 1280 ]
let min_thumb_px = 160
let max_thumb_px = 1280
let default_poster_px = 640
let transform_timeout_sec = 10.0

(* Serialize metadata read-modify-write, durable promotions, ephemeral pin
   pruning, and unreferenced deletions across concurrent systhreads/domains.
   Never held across Process_eio subprocess calls.

   This must be a cooperative lock, not a [Stdlib.Mutex]: the critical
   sections read files through [Fs_compat], which under Eio hops to a
   systhread and suspends the fiber. A [Stdlib.Mutex] is owned by the OS
   thread, so the next fiber on that domain calling [lock] raises
   [Sys_error "Mutex.lock: Resource deadlock avoided"] (task-5042). *)
let store_mu = Cross_context_mutex.create ()
let with_store_lock f = Cross_context_mutex.with_lock store_mu f

let quantize_thumb_px px =
  let rec find = function
    | [] -> max_thumb_px
    | [ last ] -> last
    | bucket :: rest -> if px <= bucket then bucket else find rest
  in
  find thumb_px_buckets
;;

let positive_env_int_or ~default var_name =
  match Sys.getenv_opt var_name with
  | None -> default
  | Some raw ->
    (match int_of_string_opt (String.trim raw) with
     | Some n when n > 0 -> n
     | Some _ | None -> default)
;;

let max_bytes () = positive_env_int_or ~default:default_max_bytes "MASC_ATTACHMENT_MAX_BYTES"

let max_video_bytes () =
  positive_env_int_or ~default:default_max_video_bytes "MASC_ATTACHMENT_MAX_VIDEO_BYTES"
;;

type origin =
  | User_upload
  | Tool_capture
  | Model_generated
  | Connector_inbound

let origin_to_string = function
  | User_upload -> "user_upload"
  | Tool_capture -> "tool_capture"
  | Model_generated -> "model_generated"
  | Connector_inbound -> "connector_inbound"
;;

let origin_of_string raw =
  match String.lowercase_ascii (String.trim raw) with
  | "user_upload" -> Some User_upload
  | "tool_capture" -> Some Tool_capture
  | "model_generated" -> Some Model_generated
  | "connector_inbound" -> Some Connector_inbound
  | _ -> None
;;

type retention =
  | Durable
  | Ephemeral of { keeper : string }

let retention_to_wire_string = function
  | Durable -> "durable"
  | Ephemeral _ -> "ephemeral"
;;

type media_kind =
  | Image
  | Audio
  | Video
  | Document

let media_kind_to_string = function
  | Image -> "image"
  | Audio -> "audio"
  | Video -> "video"
  | Document -> "document"
;;

let media_kind_of_string raw =
  match String.lowercase_ascii (String.trim raw) with
  | "image" -> Some Image
  | "audio" -> Some Audio
  | "video" -> Some Video
  | "document" -> Some Document
  | _ -> None
;;

type supported_mime =
  | Image_png
  | Image_jpeg
  | Image_webp
  | Image_gif
  | Document of Document_format.t
  | Text of Text_format.t
  | Audio_mpeg
  | Audio_wav
  | Audio_ogg
  | Audio_midi
  | Audio_mp4
  | Audio_webm
  | Video_mp4
  | Video_webm
  | Video_quicktime

let mime_to_string = function
  | Image_png -> "image/png"
  | Image_jpeg -> "image/jpeg"
  | Image_webp -> "image/webp"
  | Image_gif -> "image/gif"
  | Document format -> Document_format.wire_mime format
  | Text format -> Text_format.wire_mime format
  | Audio_mpeg -> "audio/mpeg"
  | Audio_wav -> "audio/wav"
  | Audio_ogg -> "audio/ogg"
  | Audio_midi -> "audio/midi"
  | Audio_mp4 -> "audio/mp4"
  | Audio_webm -> "audio/webm"
  | Video_mp4 -> "video/mp4"
  | Video_webm -> "video/webm"
  | Video_quicktime -> "video/quicktime"
;;

let media_kind_of_mime = function
  | Image_png | Image_jpeg | Image_webp | Image_gif -> Image
  | Audio_mpeg | Audio_wav | Audio_ogg | Audio_midi | Audio_mp4 | Audio_webm -> Audio
  | Video_mp4 | Video_webm | Video_quicktime -> Video
  | Document _ | Text _ -> Document
;;

let extension_of_mime = function
  | Image_png -> ".png"
  | Image_jpeg -> ".jpg"
  | Image_webp -> ".webp"
  | Image_gif -> ".gif"
  | Document format -> Document_format.extension format
  | Text format -> Text_format.extension format
  | Audio_mpeg -> ".mp3"
  | Audio_wav -> ".wav"
  | Audio_ogg -> ".ogg"
  | Audio_midi -> ".mid"
  | Audio_mp4 -> ".m4a"
  | Audio_webm -> ".webm"
  | Video_mp4 -> ".mp4"
  | Video_webm -> ".webm"
  | Video_quicktime -> ".mov"
;;

let supported_mime_of_normalized = function
  | "image/png" -> Some Image_png
  | "image/jpeg" | "image/jpg" -> Some Image_jpeg
  | "image/webp" -> Some Image_webp
  | "image/gif" -> Some Image_gif
  | "audio/mpeg" | "audio/mp3" -> Some Audio_mpeg
  | "audio/wav" | "audio/x-wav" | "audio/wave" -> Some Audio_wav
  | "audio/ogg" -> Some Audio_ogg
  | "audio/midi" | "audio/x-midi" | "audio/mid" -> Some Audio_midi
  | "audio/mp4" | "audio/x-m4a" | "audio/m4a" -> Some Audio_mp4
  | "audio/webm" -> Some Audio_webm
  | "video/mp4" | "video/x-m4v" -> Some Video_mp4
  | "video/webm" -> Some Video_webm
  | "video/quicktime" -> Some Video_quicktime
  (* Other names for HWP and HWPX that clients declare: freedesktop
     shared-mime-info (7261213d200b), which a Linux browser reads, makes
     application/x-hwpx its HWPX type; Apache Tika (bc502d9c81ae) calls an
     HWP 5 file application/x-hwp-v5. IANA registers no HWP type. *)
  | "application/vnd.haansoft-hwp" | "application/x-hwp-v5" -> Some (Document Document_format.Hwp)
  | "application/x-hwpx" | "application/vnd.hancom.hwpx" | "application/x-hwp+zip" ->
    Some (Document Document_format.Hwpx)
  | other ->
    (match Document_format.of_wire_mime other with
     | Some format -> Some (Document format)
     | None -> Option.map (fun format -> Text format) (Text_format.of_mime other))
;;

let normalize_mime_header raw =
  let base =
    match String.index_opt raw ';' with
    | Some i -> String.sub raw 0 i
    | None -> raw
  in
  String.lowercase_ascii (String.trim base)
;;

let mime_of_string raw = supported_mime_of_normalized (normalize_mime_header raw)

let is_forbidden_declared_mime normalized =
  match normalized with
  | "image/svg+xml"
  | "text/html"
  | "application/xhtml+xml"
  | "text/javascript"
  | "application/javascript"
  | "application/x-javascript" -> true
  | _ -> false
;;

let looks_like_forbidden_active_content bytes =
  (* A text body may open with a UTF-8 byte order mark; markup behind it is
     still markup. *)
  let body = Text_format.strip_utf8_bom bytes in
  let len = String.length body in
  let prefix_len = min len 512 in
  let slice =
    String.sub body 0 prefix_len |> String.trim |> String.lowercase_ascii
  in
  if String.starts_with ~prefix:"<svg" slice
  then Some "image/svg+xml"
  else if String.starts_with ~prefix:"<!doctype html" slice
          || String.starts_with ~prefix:"<html" slice
          || String.starts_with ~prefix:"<script" slice
  then Some "text/html"
  else if String.starts_with ~prefix:"<?xml" slice
  then (
    let has_svg =
      let rec scan i =
        if i + 4 > String.length slice
        then false
        else if String.sub slice i 4 = "<svg"
        then true
        else scan (i + 1)
      in
      scan 0
    in
    if has_svg then Some "image/svg+xml" else None)
  else None
;;

let is_mpeg_audio_frame_sync bytes =
  let len = String.length bytes in
  if len < 4
  then false
  else (
    let b0 = Char.code bytes.[0] in
    let b1 = Char.code bytes.[1] in
    let b2 = Char.code bytes.[2] in
    let sync = b0 = 0xff && b1 land 0xe0 = 0xe0 in
    let version_bits = (b1 lsr 3) land 0x03 in
    let layer_bits = (b1 lsr 1) land 0x03 in
    let bitrate_idx = (b2 lsr 4) land 0x0f in
    let sample_rate_idx = (b2 lsr 2) land 0x03 in
    (* Require MPEG Layer III (layer_bits = 0x01, i.e. MP3) and a non-free,
       non-bad bitrate index. Rejecting Layer I/II also rejects UTF-16LE BOM
       (\xff\xfe, where layer_bits = 0x03) followed by ASCII spaces. *)
    sync
    && version_bits <> 0x01
    && layer_bits = 0x01
    && bitrate_idx <> 0x00
    && bitrate_idx <> 0x0f
    && sample_rate_idx <> 0x03)
;;

let contains_sub_in_range ~needle ~haystack ~start ~stop =
  let nlen = String.length needle in
  let limit = min stop (String.length haystack) in
  if nlen = 0 || start < 0 || start + nlen > limit
  then false
  else (
    let rec loop i =
      if i + nlen > limit
      then false
      else (
        let rec eq j =
          if j >= nlen
          then true
          else if haystack.[i + j] = needle.[j]
          then eq (j + 1)
          else false
        in
        if eq 0 then true else loop (i + 1))
    in
    loop start)
;;

let mp4_has_video_handler_in_range bytes ~start ~stop =
  let limit = min stop (String.length bytes) in
  let rec loop i =
    if i + 16 > limit
    then false
    else if bytes.[i] = 'h'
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
  loop (max 0 start)
;;

let sniff_iso_bmff bytes =
  let len = String.length bytes in
  if len < 12 || String.sub bytes 4 4 <> "ftyp"
  then None
  else (
    let box_size =
      (Char.code bytes.[0] lsl 24)
      lor (Char.code bytes.[1] lsl 16)
      lor (Char.code bytes.[2] lsl 8)
      lor Char.code bytes.[3]
    in
    if box_size < 12 || box_size > len || box_size mod 4 <> 0
    then None
    else (
      let is_quicktime_brand = function
        | "qt  " -> true
        | _ -> false
      in
      let is_mp4_video_brand = function
        | "M4V " | "m4v " | "3gp4" | "3gp5" | "3gp6" | "3g2a"
        | "avc1" | "hev1" | "hvc1" -> true
        | _ -> false
      in
      let is_mp4_generic_brand = function
        | "isom" | "mp41" | "mp42" | "iso2" | "dash" -> true
        | _ -> false
      in
      let is_m4a_audio_brand = function
        | "M4A " | "M4B " -> true
        | _ -> false
      in
      let major = String.sub bytes 8 4 in
      let compat_limit = min box_size 128 in
      let rec scan_brands off has_qt has_vid has_generic has_m4a =
        if off + 4 > compat_limit
        then has_qt, has_vid, has_generic, has_m4a
        else (
          let brand = String.sub bytes off 4 in
          scan_brands
            (off + 4)
            (has_qt || is_quicktime_brand brand)
            (has_vid || is_mp4_video_brand brand)
            (has_generic || is_mp4_generic_brand brand)
            (has_m4a || is_m4a_audio_brand brand))
      in
      let has_qt, has_vid, has_generic, has_m4a =
        scan_brands
          16
          (is_quicktime_brand major)
          (is_mp4_video_brand major)
          (is_mp4_generic_brand major)
          (is_m4a_audio_brand major)
      in
      if is_quicktime_brand major || (has_qt && not (has_vid || has_generic || has_m4a))
      then Some Video_quicktime
      else if has_vid
      then Some Video_mp4
      else if has_generic || has_m4a
      then (
        let has_vide_track =
          if len <= 512 * 1024
          then mp4_has_video_handler_in_range bytes ~start:0 ~stop:len
          else
            mp4_has_video_handler_in_range bytes ~start:0 ~stop:(256 * 1024)
            || mp4_has_video_handler_in_range
                 bytes
                 ~start:(len - (256 * 1024))
                 ~stop:len
        in
        if has_vide_track then Some Video_mp4 else Some Audio_mp4)
      else None))
;;

let sniff_webm bytes =
  let len = String.length bytes in
  if len < 16 || not (String.starts_with ~prefix:"\x1a\x45\xdf\xa3" bytes)
  then None
  else (
    let header_stop = min len 128 in
    let has_webm_doctype =
      contains_sub_in_range ~needle:"\x42\x82\x84webm" ~haystack:bytes ~start:4 ~stop:header_stop
    in
    if not has_webm_doctype
    then None
    else (
      let scan_stop = min len 65536 in
      let has_video =
        contains_sub_in_range ~needle:"V_VP8" ~haystack:bytes ~start:4 ~stop:scan_stop
        || contains_sub_in_range ~needle:"V_VP9" ~haystack:bytes ~start:4 ~stop:scan_stop
        || contains_sub_in_range ~needle:"V_AV1" ~haystack:bytes ~start:4 ~stop:scan_stop
        || contains_sub_in_range ~needle:"\x83\x81\x01" ~haystack:bytes ~start:4 ~stop:scan_stop
      in
      if has_video then Some Video_webm else Some Audio_webm))
;;

let sniff_media bytes =
  let len = String.length bytes in
  let starts prefix = String.starts_with ~prefix bytes in
  if len >= 8 && starts Rgb_png.signature
  then Some Image_png
  else if len >= 3 && starts "\xff\xd8\xff"
  then Some Image_jpeg
  else if len >= 6 && (starts "GIF87a" || starts "GIF89a")
  then Some Image_gif
  else if len >= 12 && starts "RIFF" && String.sub bytes 8 4 = "WEBP"
  then Some Image_webp
  else if len >= 12 && starts "RIFF" && String.sub bytes 8 4 = "WAVE"
  then Some Audio_wav
  else if len >= 4 && starts "OggS"
  then Some Audio_ogg
  else if len >= 4 && starts "MThd"
  then Some Audio_midi
  else
    match sniff_iso_bmff bytes with
    | Some _ as m -> m
    | None ->
      (match sniff_webm bytes with
       | Some _ as m -> m
       | None ->
         if (len >= 3 && starts "ID3") || is_mpeg_audio_frame_sync bytes
         then Some Audio_mpeg
         else None)
;;

type sniffed =
  | Supported of supported_mime
  | Password_protected of Document_format.t option
  | Unrecognized

(* Documents are read by structure (Media_format). Their signatures (%PDF-,
   ZIP, Compound File) start no image, audio or video format, so the order of
   the two checks does not change an answer. *)
let sniff bytes =
  match Media_format.detect bytes with
  | Media_format.Document format -> Supported (Document format)
  | Media_format.Encrypted format -> Password_protected format
  | Media_format.Unknown _ ->
    (match sniff_media bytes with
     | Some mime -> Supported mime
     | None -> Unrecognized)
;;

let sniff_mime bytes =
  match sniff bytes with
  | Supported mime -> Some mime
  | Password_protected _ | Unrecognized -> None
;;

let be16 bytes offset =
  (Char.code bytes.[offset] lsl 8) lor Char.code bytes.[offset + 1]
;;

let le16 bytes offset =
  Char.code bytes.[offset] lor (Char.code bytes.[offset + 1] lsl 8)
;;

let le24 bytes offset =
  Char.code bytes.[offset]
  lor (Char.code bytes.[offset + 1] lsl 8)
  lor (Char.code bytes.[offset + 2] lsl 16)
;;

let le32 bytes offset =
  Char.code bytes.[offset]
  lor (Char.code bytes.[offset + 1] lsl 8)
  lor (Char.code bytes.[offset + 2] lsl 16)
  lor (Char.code bytes.[offset + 3] lsl 24)
;;

let sof_marker code =
  code >= 0xc0 && code <= 0xcf && code <> 0xc4 && code <> 0xc8 && code <> 0xcc
;;

let rec jpeg_walk bytes offset =
  let length = String.length bytes in
  if offset + 4 > length || Char.code bytes.[offset] <> 0xff
  then None
  else (
    let code = Char.code bytes.[offset + 1] in
    if code = 0x01 || (code >= 0xd0 && code <= 0xd7)
    then jpeg_walk bytes (offset + 2)
    else if sof_marker code
    then
      if offset + 9 > length
      then None
      else (
        let w = be16 bytes (offset + 7) in
        let h = be16 bytes (offset + 5) in
        if w > 0 && h > 0 then Some (w, h) else None)
    else if code = 0xda
    then None
    else (
      let segment = be16 bytes (offset + 2) in
      if segment <= 1 then None else jpeg_walk bytes (offset + 2 + segment)))
;;

let gif_dimensions bytes =
  if String.length bytes >= 10
  then (
    let w = le16 bytes 6 in
    let h = le16 bytes 8 in
    if w > 0 && h > 0 then Some (w, h) else None)
  else None
;;

let webp_dimensions bytes =
  let len = String.length bytes in
  if len >= 20
     && String.sub bytes 0 4 = "RIFF"
     && String.sub bytes 8 4 = "WEBP"
  then (
    let fourcc = String.sub bytes 12 4 in
    if String.equal fourcc "VP8 "
    then
      if len >= 30
         && Char.code bytes.[23] = 0x9d
         && Char.code bytes.[24] = 0x01
         && Char.code bytes.[25] = 0x2a
      then (
        let w = le16 bytes 26 land 0x3fff in
        let h = le16 bytes 28 land 0x3fff in
        if w > 0 && h > 0 then Some (w, h) else None)
      else None
    else if String.equal fourcc "VP8L"
    then
      if len >= 25 && Char.code bytes.[20] = 0x2f
      then (
        let b = le32 bytes 21 in
        let w = 1 + (b land 0x3fff) in
        let h = 1 + ((b lsr 14) land 0x3fff) in
        if w > 0 && h > 0 then Some (w, h) else None)
      else None
    else if String.equal fourcc "VP8X"
    then
      if len >= 30
      then (
        let w = 1 + le24 bytes 24 in
        let h = 1 + le24 bytes 27 in
        if w > 0 && h > 0 then Some (w, h) else None)
      else None
    else None)
  else None
;;

(* [put] and [put_opaque] pass the format they already sniffed, so a document
   is not read a second time. *)
let image_dimensions_of_mime mime bytes =
  match mime with
  | Image_png -> Rgb_png.header_dimensions bytes
  | Image_jpeg -> jpeg_walk bytes 2
  | Image_gif -> gif_dimensions bytes
  | Image_webp -> webp_dimensions bytes
  | Document _
  | Text _
  | Audio_mpeg
  | Audio_wav
  | Audio_ogg
  | Audio_midi
  | Audio_mp4
  | Audio_webm
  | Video_mp4
  | Video_webm
  | Video_quicktime -> None
;;

let detect_image_dimensions bytes =
  match sniff_mime bytes with
  | Some mime -> image_dimensions_of_mime mime bytes
  | None -> None
;;

type meta =
  { id : string
  ; sha256 : string
  ; mime_type : string
  ; kind : media_kind
  ; bytes : int
  ; width : int option
  ; height : int option
  ; filename : string option
  ; origin : origin
  ; created_at_unix : float
  ; created_by : string
  ; retention : retention
  }

type put_error =
  | Empty_payload
  | Payload_too_large of
      { actual : int
      ; maximum : int
      }
  | Unsupported_or_unknown_format of { declared_mime : string option }
  | Forbidden_mime of string
  | Mime_mismatch of
      { declared : string
      ; sniffed : string
      }
  | Encrypted_document of Document_format.t option
  | Invalid_keeper_name of string
  | Store_io_failed of string

let put_error_to_string = function
  | Empty_payload -> "attachment payload is empty"
  | Payload_too_large { actual; maximum } ->
    Printf.sprintf "attachment payload too large (%d bytes > max %d bytes)" actual maximum
  | Unsupported_or_unknown_format { declared_mime = Some m } ->
    Printf.sprintf "unsupported or unrecognized attachment format (declared %S)" m
  | Unsupported_or_unknown_format { declared_mime = None } ->
    "unsupported or unrecognized attachment format"
  | Forbidden_mime m ->
    Printf.sprintf "forbidden active attachment MIME type: %s" m
  | Mime_mismatch { declared; sniffed } ->
    Printf.sprintf
      "declared Content-Type %S does not match sniffed format %S"
      declared
      sniffed
  | Encrypted_document (Some format) ->
    Printf.sprintf
      "the %s document is encrypted (a password, DRM or a certificate); save a copy without it and upload that"
      (Document_format.extension format)
  | Encrypted_document None ->
    "the Office document is encrypted with a password; save a copy without it and upload that"
  | Invalid_keeper_name name ->
    Printf.sprintf "invalid keeper name for ephemeral attachment: %S" name
  | Store_io_failed detail -> "attachment store I/O failed: " ^ detail
;;

type get_error =
  | Invalid_id of string
  | Integrity_mismatch of
      { id : string
      ; expected : string
      ; actual : string
      }
  | Corrupt_metadata of
      { id : string
      ; detail : string
      }
  | Read_failed of string

let get_error_to_string = function
  | Invalid_id raw -> Printf.sprintf "invalid attachment id: %S" raw
  | Integrity_mismatch { id; expected; actual } ->
    Printf.sprintf
      "attachment integrity mismatch for %s (expected %s, got %s)"
      id
      expected
      actual
  | Corrupt_metadata { id; detail } ->
    Printf.sprintf "corrupt attachment metadata for %s: %s" id detail
  | Read_failed detail -> "attachment read failed: " ^ detail
;;

type derivative_error =
  | Not_an_image of string
  | Invalid_max_px of int
  | Transform_failed of string

let derivative_error_to_string = function
  | Not_an_image mime ->
    Printf.sprintf "image transform requested for non-image attachment (%s)" mime
  | Invalid_max_px px ->
    Printf.sprintf "invalid max_px=%d (must be positive)" px
  | Transform_failed detail -> "image derivative transform failed: " ^ detail
;;

type target_format =
  | Native_format
  | Force_png

type t =
  { base_path : string
  ; root : string
  }

let create ~base_path =
  let root = Filename.concat (Common.masc_dir_from_base_path ~base_path) dirname in
  { base_path; root }
;;

let root_dir t = t.root
let base_path t = t.base_path

let is_lower_hex_char = function
  | '0' .. '9' | 'a' .. 'f' -> true
  | _ -> false
;;

let is_hex_char = function
  | '0' .. '9' | 'a' .. 'f' | 'A' .. 'F' -> true
  | _ -> false
;;

let is_valid_sha256 s =
  String.length s = 64 && String.for_all is_lower_hex_char s
;;

let id_of_sha256 sha256 =
  if is_valid_sha256 sha256
  then Ok (id_prefix ^ sha256)
  else Error (Printf.sprintf "expected 64-char lowercase hex sha256, got %S" sha256)
;;

let describe_sha256_shape raw =
  let len = String.length raw in
  let all_lower_hex = len > 0 && String.for_all is_lower_hex_char raw in
  let all_ci_hex = len > 0 && String.for_all is_hex_char raw in
  if all_lower_hex && len = 40
  then "got 40-char hex (not a 64-char SHA-256 handle; SHA-1/git OIDs are 40-char)"
  else if all_lower_hex && len <> 64
  then Printf.sprintf "got %d-char hex (expected 64-char SHA-256 handle)" len
  else if all_ci_hex && len = 64
  then "got 64-char hex with uppercase letters (use lowercase hex)"
  else if all_ci_hex
  then
    Printf.sprintf
      "got %d-char hex with uppercase letters (expected 64-char lowercase SHA-256)"
      len
  else Printf.sprintf "got %d chars (expected 64-char lowercase SHA-256 hex)" len
;;

let parse_id raw =
  let prefix_len = String.length id_prefix in
  if String.starts_with ~prefix:id_prefix raw
  then (
    let sha = String.sub raw prefix_len (String.length raw - prefix_len) in
    if is_valid_sha256 sha
    then Ok sha
    else
      Error
        (Printf.sprintf
           "attachment id must be att_<64 lowercase hex chars> (%s)"
           (describe_sha256_shape sha)))
  else Error "attachment id must start with att_"
;;

let parse_id_or_sha256 raw =
  if String.starts_with ~prefix:id_prefix raw
  then parse_id raw
  else if is_valid_sha256 raw
  then Ok raw
  else
    Error
      (Printf.sprintf
         "expected att_<64hex> or <64hex> (%s)"
         (describe_sha256_shape raw))
;;

let url_of_id id = url_prefix ^ id

let sanitize_filename raw =
  let trimmed = String.trim raw in
  if String.equal trimmed ""
  then None
  else (
    (* Take basename across both POSIX and Windows separators first. *)
    let last_sep =
      let len = String.length trimmed in
      let rec scan i found =
        if i >= len
        then found
        else (
          let c = trimmed.[i] in
          let found = if c = '/' || c = '\\' then i else found in
          scan (i + 1) found)
      in
      scan 0 (-1)
    in
    let base =
      if last_sep >= 0
      then String.sub trimmed (last_sep + 1) (String.length trimmed - last_sep - 1)
      else trimmed
    in
    let buf = Buffer.create (min 180 (String.length base)) in
    let base_len = String.length base in
    let rec copy_utf8 i =
      if i >= base_len
      then ()
      else (
        let dec = String.get_utf_8_uchar base i in
        let dlen = Uchar.utf_decode_length dec in
        if not (Uchar.utf_decode_is_valid dec)
        then copy_utf8 (i + max 1 dlen)
        else (
          let u = Uchar.utf_decode_uchar dec in
          let code = Uchar.to_int u in
          let allowed =
            if code < 0x80
            then (
              let c = Char.chr code in
              code >= 0x20
              && code <> 0x7f
              && c <> '"'
              && c <> '\''
              && c <> ';'
              && c <> '/'
              && c <> '\\')
            else true
          in
          if not allowed
          then copy_utf8 (i + dlen)
          else if Buffer.length buf + dlen <= 180
          then (
            Buffer.add_utf_8_uchar buf u;
            copy_utf8 (i + dlen))
          else ()))
    in
    copy_utf8 0;
    let cleaned = String.trim (Buffer.contents buf) in
    if String.equal cleaned "" || String.equal cleaned "." || String.equal cleaned ".."
    then None
    else Some cleaned)
;;

let is_valid_keeper_name name =
  let trimmed = String.trim name in
  String.equal trimmed name
  && not (String.equal trimmed "")
  && not (String.equal trimmed ".")
  && not (String.equal trimmed "..")
  && not (String.contains trimmed '/')
  && not (String.contains trimmed '\\')
  && not (String.contains trimmed '\000')
;;

let shard_of_sha256 sha256 = String.sub sha256 0 2
let blobs_root t = Filename.concat t.root "blobs"
let meta_root t = Filename.concat t.root "meta"
let ephemeral_root t = Filename.concat t.root "ephemeral"
let thumbs_root t = Filename.concat t.root "thumbs"
let renditions_root t = Filename.concat t.root renditions_dirname

let renditions_dir_unchecked t sha256 =
  Filename.concat (Filename.concat (renditions_root t) (shard_of_sha256 sha256)) sha256
;;

let renditions_dir t ~sha256 =
  if not (is_valid_sha256 sha256)
  then Error (Printf.sprintf "invalid sha256: %S" sha256)
  else Ok (renditions_dir_unchecked t sha256)
;;

let blob_path t sha256 =
  Filename.concat (Filename.concat (blobs_root t) (shard_of_sha256 sha256)) sha256
;;

let meta_path t sha256 =
  Filename.concat
    (Filename.concat (meta_root t) (shard_of_sha256 sha256))
    (sha256 ^ ".json")
;;

let ephemeral_keeper_dir t keeper = Filename.concat (ephemeral_root t) keeper

let ephemeral_pin_path t ~keeper sha256 =
  Filename.concat (ephemeral_keeper_dir t keeper) sha256
;;

let thumb_dir t sha256 = Filename.concat (thumbs_root t) (shard_of_sha256 sha256)

let thumb_path t ~sha256 ~variant_key ~ext =
  Filename.concat (thumb_dir t sha256) (Printf.sprintf "%s_%s%s" sha256 variant_key ext)
;;

(* Eviction trace: the ephemeral LRU prune writes this small marker next to the
   deleted metadata after it removes an attachment's pin, metadata and bytes,
   so a later lookup can tell "evicted" from "never stored". A purge via
   [delete_unreferenced] removes the marker with everything else. *)
let evicted_marker_path t sha256 = meta_path t sha256 ^ ".evicted"
;;

let ensure_owned_dir t dir =
  let inspect () =
    match Fs_compat.inspect_owned_directory_chain ~ownership_root:t.base_path dir with
    | Ok obs -> Ok obs
    | Error rej -> Error (Fs_compat.owned_directory_chain_rejection_to_string rej)
  in
  match inspect () with
  | Error _ as err -> err
  | Ok (Fs_compat.Owned_directory _) -> Ok ()
  | Ok Fs_compat.Owned_directory_missing ->
    (match Fs_compat.mkdir_p dir with
     | () ->
       (match inspect () with
        | Ok (Fs_compat.Owned_directory _) -> Ok ()
        | Ok Fs_compat.Owned_directory_missing -> Error ("directory not created: " ^ dir)
        | Error _ as err -> err)
     | exception Unix.Unix_error (code, fn, arg) ->
       Error (Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message code))
     | exception Sys_error msg -> Error msg)
;;

let int_opt_json = function
  | Some n -> `Int n
  | None -> `Null
;;

let string_opt_json = function
  | Some s -> `String s
  | None -> `Null
;;

let meta_to_wire_json (m : meta) : Yojson.Safe.t =
  `Assoc
    [ "id", `String m.id
    ; "attachment_id", `String m.id
    ; "sha256", `String m.sha256
    ; "url", `String (url_of_id m.id)
    ; "mime_type", `String m.mime_type
    ; "kind", `String (media_kind_to_string m.kind)
    ; "bytes", `Int m.bytes
    ; "width", int_opt_json m.width
    ; "height", int_opt_json m.height
    ; "filename", string_opt_json m.filename
    ; "origin", `String (origin_to_string m.origin)
    ; "created_at_unix", `Float m.created_at_unix
    ; "retention", `String (retention_to_wire_string m.retention)
    ]
;;

let meta_to_sidecar_json (m : meta) : Yojson.Safe.t =
  let keeper_field =
    match m.retention with
    | Durable -> []
    | Ephemeral { keeper } -> [ "ephemeral_keeper", `String keeper ]
  in
  match meta_to_wire_json m with
  | `Assoc fields ->
    `Assoc (fields @ [ "created_by", `String m.created_by ] @ keeper_field)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    (* unreachable: meta_to_wire_json always builds `Assoc *)
    `Assoc []
;;

let assoc_string fields key =
  match List.assoc_opt key fields with
  | Some (`String s) -> Ok s
  | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _) ->
    Error (Printf.sprintf "field %S must be a string" key)
  | None -> Error (Printf.sprintf "missing required field %S" key)
;;

let assoc_string_opt fields key =
  match List.assoc_opt key fields with
  | None | Some `Null -> Ok None
  | Some (`String s) -> Ok (Some s)
  | Some (`Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _) ->
    Error (Printf.sprintf "field %S must be a string or null" key)
;;

let assoc_int fields key =
  match List.assoc_opt key fields with
  | Some (`Int n) -> Ok n
  | Some (`Null | `Bool _ | `Intlit _ | `Float _ | `String _ | `Assoc _ | `List _) ->
    Error (Printf.sprintf "field %S must be an integer" key)
  | None -> Error (Printf.sprintf "missing required field %S" key)
;;

let assoc_int_opt fields key =
  match List.assoc_opt key fields with
  | None | Some `Null -> Ok None
  | Some (`Int n) -> Ok (Some n)
  | Some (`Bool _ | `Intlit _ | `Float _ | `String _ | `Assoc _ | `List _) ->
    Error (Printf.sprintf "field %S must be an integer or null" key)
;;

let assoc_float fields key =
  match List.assoc_opt key fields with
  | Some (`Float f) -> Ok f
  | Some (`Int n) -> Ok (float_of_int n)
  | Some (`Null | `Bool _ | `Intlit _ | `String _ | `Assoc _ | `List _) ->
    Error (Printf.sprintf "field %S must be a number" key)
  | None -> Error (Printf.sprintf "missing required field %S" key)
;;

let meta_of_sidecar_json ~expected_sha256 json =
  let open Result.Syntax in
  match json with
  | `Assoc fields ->
    let* id = assoc_string fields "id" in
    let* sha256 = assoc_string fields "sha256" in
    let* () =
      if String.equal sha256 expected_sha256 && String.equal id (id_prefix ^ expected_sha256)
      then Ok ()
      else Error "sidecar id/sha256 does not match digest path"
    in
    let* mime_type = assoc_string fields "mime_type" in
    let* kind_s = assoc_string fields "kind" in
    let* kind =
      match media_kind_of_string kind_s with
      | Some k -> Ok k
      | None -> Error (Printf.sprintf "unknown media kind %S" kind_s)
    in
    let* bytes = assoc_int fields "bytes" in
    let* width = assoc_int_opt fields "width" in
    let* height = assoc_int_opt fields "height" in
    let* filename = assoc_string_opt fields "filename" in
    let* origin_s = assoc_string fields "origin" in
    let* origin =
      match origin_of_string origin_s with
      | Some o -> Ok o
      | None -> Error (Printf.sprintf "unknown origin %S" origin_s)
    in
    let* created_at_unix = assoc_float fields "created_at_unix" in
    let* created_by_opt = assoc_string_opt fields "created_by" in
    let created_by = Option.value created_by_opt ~default:"unknown" in
    let* retention_s = assoc_string fields "retention" in
    let* retention =
      match retention_s with
      | "durable" -> Ok Durable
      | "ephemeral" ->
        let* keeper_opt = assoc_string_opt fields "ephemeral_keeper" in
        let keeper = Option.value keeper_opt ~default:"unknown" in
        Ok (Ephemeral { keeper })
      | other -> Error (Printf.sprintf "unknown retention %S" other)
    in
    Ok
      { id
      ; sha256
      ; mime_type
      ; kind
      ; bytes
      ; width
      ; height
      ; filename
      ; origin
      ; created_at_unix
      ; created_by
      ; retention
      }
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    Error "sidecar JSON must be an object"
;;

let read_meta_by_validated_sha256 t ~id sha256 =
  let path = meta_path t sha256 in
  match Fs_compat.load_owned_regular_file ~ownership_root:t.base_path path with
  | Ok None -> Ok None
  | Error err ->
    Error (Read_failed (Fs_compat.owned_regular_file_read_error_to_string err))
  | Ok (Some payload) ->
    (match Yojson.Safe.from_string payload with
     | exception Yojson.Json_error msg ->
       Error (Corrupt_metadata { id; detail = msg })
     | json ->
       (match meta_of_sidecar_json ~expected_sha256:sha256 json with
        | Ok m -> Ok (Some m)
        | Error detail -> Error (Corrupt_metadata { id; detail })))
;;

let get_meta_by_sha256 t ~sha256 =
  if not (is_valid_sha256 sha256)
  then Error (Invalid_id sha256)
  else read_meta_by_validated_sha256 t ~id:(id_prefix ^ sha256) sha256
;;

let get_meta t ~id =
  match parse_id id with
  | Error _ -> Error (Invalid_id id)
  | Ok sha256 -> read_meta_by_validated_sha256 t ~id sha256
;;

let read_bytes_by_validated_sha256 t ~id sha256 =
  let path = blob_path t sha256 in
  match Fs_compat.load_owned_regular_file ~ownership_root:t.base_path path with
  | Ok None -> Ok None
  | Error err ->
    Error (Read_failed (Fs_compat.owned_regular_file_read_error_to_string err))
  | Ok (Some raw) ->
    let actual = Agent_core_sha256.to_hex (Agent_core_sha256.digest_string raw) in
    if String.equal actual sha256
    then Ok (Some raw)
    else Error (Integrity_mismatch { id; expected = sha256; actual })
;;

let get_bytes_by_sha256 t ~sha256 =
  if not (is_valid_sha256 sha256)
  then Error (Invalid_id sha256)
  else read_bytes_by_validated_sha256 t ~id:(id_prefix ^ sha256) sha256
;;

let get_bytes t ~id =
  match parse_id id with
  | Error _ -> Error (Invalid_id id)
  | Ok sha256 -> read_bytes_by_validated_sha256 t ~id sha256
;;

let get_byte_range t ~id ~start ~length =
  let open Result.Syntax in
  match parse_id id with
  | Error _ -> Error (Invalid_id id)
  | Ok sha256 ->
    if start < 0 || length < 0
    then Error (Read_failed (Printf.sprintf "invalid byte range start=%d length=%d" start length))
    else (
      let* meta_opt = read_meta_by_validated_sha256 t ~id sha256 in
      match meta_opt with
      | None -> Ok None
      | Some meta ->
        if start > meta.bytes || length > meta.bytes - start
        then
          Error
            (Read_failed
               (Printf.sprintf
                  "byte range [%d, +%d) exceeds blob size %d"
                  start
                  length
                  meta.bytes))
        else (
          let path = blob_path t sha256 in
          match Unix.lstat path with
          | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok None
          | exception Unix.Unix_error (code, fn, arg) ->
            Error (Read_failed (Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message code)))
          | { Unix.st_kind =
                Unix.S_DIR | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK
            ; _
            } ->
            Error (Read_failed (Printf.sprintf "blob %s is not a regular file" path))
          | { Unix.st_kind = Unix.S_REG; st_size; _ } ->
            if st_size <> meta.bytes
            then
              Error
                (Integrity_mismatch
                   { id
                   ; expected = Printf.sprintf "size:%d" meta.bytes
                   ; actual = Printf.sprintf "size:%d" st_size
                   })
            else if length = 0
            then Ok (Some "")
            else (
              try
                let ic = open_in_bin path in
                Fun.protect
                  ~finally:(fun () -> close_in_noerr ic)
                  (fun () ->
                     seek_in ic start;
                     Ok (Some (really_input_string ic length)))
              with
              | End_of_file ->
                Error (Read_failed (Printf.sprintf "unexpected EOF reading range from %s" path))
              | Sys_error msg -> Error (Read_failed msg)
              | Unix.Unix_error (code, fn, arg) ->
                Error (Read_failed (Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message code))))))
;;

let remove_file_if_exists path =
  try Unix.unlink path with
  | Unix.Unix_error (Unix.ENOENT, _, _) -> ()
;;

let remove_thumbs_for_sha256 t sha256 =
  let dir = thumb_dir t sha256 in
  let prefix = sha256 ^ "_" in
  if Sys.file_exists dir && Sys.is_directory dir
  then (
    try
      Array.iter
        (fun entry ->
           if String.starts_with ~prefix entry
           then remove_file_if_exists (Filename.concat dir entry))
        (Sys.readdir dir)
    with
    | Sys_error _ | Unix.Unix_error _ -> ())
;;

let remove_renditions_for_sha256 t sha256 =
  let dir = renditions_dir_unchecked t sha256 in
  match Fs_compat.inspect_owned_directory_chain ~ownership_root:t.base_path dir with
  | Ok (Fs_compat.Owned_directory _) ->
    (try Fs_compat.remove_tree dir with
     | Sys_error _ | Unix.Unix_error _ -> ())
  | Ok Fs_compat.Owned_directory_missing | Error _ -> ()
;;

let delete_unreferenced_unlocked t ~sha256 =
  if not (is_valid_sha256 sha256)
  then Error (Printf.sprintf "invalid sha256: %S" sha256)
  else (
    let bpath = blob_path t sha256 in
    let mpath = meta_path t sha256 in
    let existed = Sys.file_exists bpath || Sys.file_exists mpath in
    try
      remove_thumbs_for_sha256 t sha256;
      remove_renditions_for_sha256 t sha256;
      remove_file_if_exists mpath;
      remove_file_if_exists bpath;
      remove_file_if_exists (evicted_marker_path t sha256);
      Ok existed
    with
    | Unix.Unix_error (code, fn, arg) ->
      Error (Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message code))
    | Sys_error msg -> Error msg)
;;

let delete_unreferenced t ~sha256 =
  with_store_lock (fun () -> delete_unreferenced_unlocked t ~sha256)
;;

let evicted_marker_exists t ~sha256 =
  if not (is_valid_sha256 sha256)
  then false
  else
    with_store_lock (fun () ->
      match
        Fs_compat.load_owned_regular_file ~ownership_root:t.base_path (evicted_marker_path t sha256)
      with
      | Ok (Some _) -> true
      | Ok None | Error _ -> false)
;;

(* Eviction markers are a bounded diagnostic trace: the newest markers name
   recent evictions, older ones would otherwise accumulate for the life of the
   store because a marker only disappears when the same bytes are stored again
   or purged. A marker whose mtime is older than this window is removed by the
   next sweep; after removal an absent lookup falls back to "most likely never
   stored" (the note says so) instead of naming an eviction that may be ancient. *)
let evicted_marker_retention_seconds = 14.0 *. 24.0 *. 3600.0

let evicted_marker_suffix = ".json.evicted"

let evicted_marker_sha256_of_name name =
  let suffix_len = String.length evicted_marker_suffix in
  let len = String.length name in
  if len > suffix_len
     && String.equal (String.sub name (len - suffix_len) suffix_len) evicted_marker_suffix
  then (
    let sha = String.sub name 0 (len - suffix_len) in
    if is_valid_sha256 sha then Some sha else None)
  else None
;;

let mark_ephemeral_evicted_unlocked t sha256 =
  let payload =
    Yojson.Safe.to_string
      (`Assoc
        [ ("evicted_at_unix", `Float (Unix.gettimeofday ()))
        ; ("reason", `String "ephemeral-lru-prune") ])
  in
  let path = evicted_marker_path t sha256 in
  match ensure_owned_dir t (Filename.dirname path) with
  | Error _ as err -> err
  | Ok () -> Fs_compat.save_file_atomic_strict path payload
;;

(* Remove eviction markers under one [meta/<shard>] directory whose mtime is
   older than [retention_seconds] before [now]. Fails closed on a directory
   read error, a stat error, or a real unlink error: the first such failure
   aborts the rest of this shard (and, from the full sweep, the rest of the
   shards) and returns [Error]. A marker that vanished between readdir and
   unlink ([ENOENT]) is not a failure. *)
let prune_evicted_markers_in_shard_unlocked t ~shard ~now ~retention_seconds =
  let shard_dir = Filename.concat (meta_root t) shard in
  match Fs_compat.exact_path_kind ~follow:false shard_dir with
  | Fs_compat.Exact_kind Unix.S_DIR ->
    (match Sys.readdir shard_dir with
     | entries ->
       let removed = ref 0 in
       let failure = ref None in
       Array.iter
         (fun name ->
            match !failure, evicted_marker_sha256_of_name name with
            | Some _, _ | None, None -> ()
            | None, Some _ ->
              let path = Filename.concat shard_dir name in
              (match Unix.lstat path with
               | st ->
                 if now -. st.Unix.st_mtime > retention_seconds
                 then (
                   try
                     Unix.unlink path;
                     incr removed
                   with
                   | Unix.Unix_error (Unix.ENOENT, _, _) -> ()
                   | Unix.Unix_error (code, fn, arg) ->
                     failure :=
                       Some (Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message code)))
               | exception Unix.Unix_error (code, fn, arg) ->
                 failure := Some (Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message code))))
         entries;
       (match !failure with
        | Some err -> Error err
        | None -> Ok !removed)
     | exception Sys_error msg -> Error msg
     | exception Unix.Unix_error (code, fn, arg) ->
       Error (Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message code)))
  | Fs_compat.Exact_missing
  | Fs_compat.Exact_unknown
  | Fs_compat.Exact_kind
      (Unix.S_REG | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK) ->
    Ok 0
;;

let is_hex_shard name =
  let is_hex c = (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') in
  String.length name = 2 && is_hex name.[0] && is_hex name.[1]
;;

let prune_evicted_markers ?(retention_seconds = evicted_marker_retention_seconds) t ~now =
  with_store_lock (fun () ->
    let root = meta_root t in
    match Fs_compat.inspect_owned_directory_chain ~ownership_root:t.base_path root with
    | Ok Fs_compat.Owned_directory_missing -> Ok 0
    | Error rej -> Error (Fs_compat.owned_directory_chain_rejection_to_string rej)
    | Ok (Fs_compat.Owned_directory _) ->
      (match Sys.readdir root with
       | shards ->
         let removed = ref 0 in
         let failure = ref None in
         Array.iter
           (fun shard ->
              match !failure with
              | Some _ -> ()
              | None ->
                if is_hex_shard shard
                then (
                  match
                    prune_evicted_markers_in_shard_unlocked
                      t
                      ~shard
                      ~now
                      ~retention_seconds
                  with
                  | Ok n -> removed := !removed + n
                  | Error err -> failure := Some err))
           shards;
         (match !failure with
          | Some err -> Error err
          | None -> Ok !removed)
       | exception Sys_error msg -> Error msg
       | exception Unix.Unix_error (code, fn, arg) ->
         Error (Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message code))))
;;

let is_safe_path_segment s =
  let len = String.length s in
  if len = 0 || String.equal s "." || String.equal s ".."
  then false
  else (
    let rec loop i =
      if i >= len
      then true
      else (
        match s.[i] with
        | '/' | '\\' | '\000' -> false
        | _ -> loop (i + 1))
    in
    loop 0)
;;

let prune_stale_renditions t ~current_renderer_key =
  if not (is_valid_sha256 current_renderer_key)
  then Error (Printf.sprintf "invalid renderer key: %S" current_renderer_key)
  else
    with_store_lock (fun () ->
      let root = renditions_root t in
      match Fs_compat.inspect_owned_directory_chain ~ownership_root:t.base_path root with
      | Ok Fs_compat.Owned_directory_missing -> Ok 0
      | Error rej -> Error (Fs_compat.owned_directory_chain_rejection_to_string rej)
      | Ok (Fs_compat.Owned_directory _) ->
        let removed = ref 0 in
        let list_dir dir =
          try Ok (Sys.readdir dir) with
          | Sys_error msg -> Error msg
          | Unix.Unix_error (code, fn, arg) ->
            Error (Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message code))
        in
        let open Result.Syntax in
        let* shards = list_dir root in
        let* () =
          Array.fold_left
            (fun acc shard ->
               let* () = acc in
               if not (is_safe_path_segment shard)
               then Ok ()
               else (
                 let shard_dir = Filename.concat root shard in
                 match Fs_compat.exact_path_kind ~follow:false shard_dir with
                 | Fs_compat.Exact_kind Unix.S_DIR ->
                   let* shas = list_dir shard_dir in
                   Array.fold_left
                     (fun acc sha ->
                        let* () = acc in
                        if not (is_valid_sha256 sha)
                        then Ok ()
                        else (
                          let sha_dir = Filename.concat shard_dir sha in
                          match Fs_compat.exact_path_kind ~follow:false sha_dir with
                          | Fs_compat.Exact_kind Unix.S_DIR ->
                            let* keys = list_dir sha_dir in
                            Array.fold_left
                              (fun acc key ->
                                 let* () = acc in
                                 if String.equal key current_renderer_key
                                    || not (is_safe_path_segment key)
                                 then Ok ()
                                 else (
                                   let key_dir = Filename.concat sha_dir key in
                                   match
                                     Fs_compat.inspect_owned_directory_chain
                                       ~ownership_root:t.base_path
                                       key_dir
                                   with
                                   | Ok (Fs_compat.Owned_directory _) ->
                                     (try
                                        Fs_compat.remove_tree key_dir;
                                        incr removed;
                                        Ok ()
                                      with
                                      | Sys_error msg -> Error msg
                                      | Unix.Unix_error (code, fn, arg) ->
                                        Error
                                          (Printf.sprintf
                                             "%s(%s): %s"
                                             fn
                                             arg
                                             (Unix.error_message code)))
                                   | Ok Fs_compat.Owned_directory_missing | Error _ -> Ok ()))
                              (Ok ())
                              keys
                          | Fs_compat.Exact_missing
                          | Fs_compat.Exact_unknown
                          | Fs_compat.Exact_kind
                              (Unix.S_REG | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK) ->
                            Ok ()))
                     (Ok ())
                     shas
                 | Fs_compat.Exact_missing
                 | Fs_compat.Exact_unknown
                 | Fs_compat.Exact_kind
                     (Unix.S_REG | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK) ->
                   Ok ()))
            (Ok ())
            shards
        in
        Ok !removed)
;;

let pin_payload ~bytes ~pinned_at =
  Yojson.Safe.to_string (`Assoc [ "bytes", `Int bytes; "pinned_at", `Float pinned_at ])
;;

let read_pin_info t path =
  match Fs_compat.load_owned_regular_file ~ownership_root:t.base_path path with
  | Ok (Some payload) ->
    (match Yojson.Safe.from_string payload with
     | `Assoc fields ->
       let bytes =
         match assoc_int fields "bytes" with
         | Ok n when n >= 0 -> n
         | Ok _ | Error _ -> 0
       in
       let pinned_at =
         match assoc_float fields "pinned_at" with
         | Ok f -> f
         | Error _ -> 0.0
       in
       Some (bytes, pinned_at)
     | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None
     | exception Yojson.Json_error _ -> None)
  | Ok None | Error _ -> None
;;

let check_ephemeral_pin_unlocked t ~keeper ~sha256 =
  if not (is_valid_keeper_name keeper && is_valid_sha256 sha256)
  then Ok false
  else (
    let keeper_dir = ephemeral_keeper_dir t keeper in
    match Unix.lstat keeper_dir with
    | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok false
    | exception Unix.Unix_error (code, fn, arg) ->
      Error (Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message code))
    | { Unix.st_kind = Unix.S_DIR; _ } ->
      let pin_path = ephemeral_pin_path t ~keeper sha256 in
      (match Fs_compat.load_owned_regular_file ~ownership_root:t.base_path pin_path with
       | Ok (Some _) -> Ok true
       | Ok None -> Ok false
       | Error err -> Error (Fs_compat.owned_regular_file_read_error_to_string err))
    | { Unix.st_kind =
          Unix.S_REG | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK
      ; _
      } ->
      Error (Printf.sprintf "ephemeral entry %s is not a directory" keeper_dir))
;;

let has_ephemeral_pin_unlocked t ~keeper ~sha256 =
  match check_ephemeral_pin_unlocked t ~keeper ~sha256 with
  | Ok present -> present
  | Error _ -> false
;;

let has_ephemeral_pin t ~keeper ~sha256 =
  with_store_lock (fun () -> has_ephemeral_pin_unlocked t ~keeper ~sha256)
;;

let check_ephemeral_pin t ~keeper ~sha256 =
  with_store_lock (fun () -> check_ephemeral_pin_unlocked t ~keeper ~sha256)
;;

let can_keeper_read t ~keeper ~id_or_sha256 =
  match parse_id_or_sha256 id_or_sha256 with
  | Error _ -> Error (Invalid_id id_or_sha256)
  | Ok sha256 ->
    with_store_lock (fun () ->
      match read_meta_by_validated_sha256 t ~id:(id_prefix ^ sha256) sha256 with
      | Error _ as err -> err
      | Ok None -> Ok false
      | Ok (Some { retention = Durable; _ }) -> Ok true
      | Ok (Some { retention = Ephemeral _; _ }) ->
        Ok (has_ephemeral_pin_unlocked t ~keeper ~sha256))
;;

let is_pinned_elsewhere_unlocked t ~excluding_keeper sha256 =
  let root = ephemeral_root t in
  match Unix.lstat root with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok false
  | exception Unix.Unix_error (code, fn, arg) ->
    Error (Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message code))
  | { Unix.st_kind =
        Unix.S_REG | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK
    ; _
    } ->
    Error (Printf.sprintf "ephemeral root %s is not a directory" root)
  | { Unix.st_kind = Unix.S_DIR; _ } ->
    (match Sys.readdir root with
     | exception Sys_error msg -> Error (Printf.sprintf "readdir(%s): %s" root msg)
     | exception Unix.Unix_error (code, fn, arg) ->
       Error (Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message code))
     | entries ->
       let len = Array.length entries in
       let rec scan i =
         if i >= len
         then Ok false
         else (
           let keeper = entries.(i) in
           if String.equal keeper excluding_keeper || not (is_valid_keeper_name keeper)
           then scan (i + 1)
           else (
             match check_ephemeral_pin_unlocked t ~keeper ~sha256 with
             | Ok true -> Ok true
             | Ok false -> scan (i + 1)
             | Error _ as err -> err))
       in
       scan 0)
;;

let prune_ephemeral_keeper_unlocked
      t
      ~keeper
      ~max_entries
      ~max_total_bytes
      ~just_pinned_sha256
  =
  let dir = ephemeral_keeper_dir t keeper in
  if not (Sys.file_exists dir)
  then ()
  else (
    let entries =
      try Sys.readdir dir |> Array.to_list with
      | Sys_error _ | Unix.Unix_error _ -> []
    in
    let pins =
      List.filter_map
        (fun name ->
           if not (is_valid_sha256 name)
           then None
           else (
             let path = Filename.concat dir name in
             match read_pin_info t path with
             | Some (bytes, pinned_at) -> Some (name, bytes, pinned_at, path)
             | None ->
               let mtime =
                 match Unix.lstat path with
                 | st -> st.Unix.st_mtime
                 | exception Unix.Unix_error _ -> 0.0
               in
               Some (name, 0, mtime, path)))
        entries
    in
    (* Sort oldest first so we evict LRU pins first. *)
    let sorted =
      List.sort
        (fun (sha_a, _, ts_a, _) (sha_b, _, ts_b, _) ->
           match Float.compare ts_a ts_b with
           | 0 -> String.compare sha_a sha_b
           | c -> c)
        pins
    in
    let total_count = ref (List.length sorted) in
    let total_bytes =
      ref (List.fold_left (fun acc (_, b, _, _) -> acc + b) 0 sorted)
    in
    List.iter
      (fun (sha256, bytes, _, path) ->
         let over_limit =
           !total_count > max_entries || !total_bytes > max_total_bytes
         in
         if over_limit && not (String.equal sha256 just_pinned_sha256)
         then (
           (try remove_file_if_exists path with Unix.Unix_error _ -> ());
           decr total_count;
           total_bytes := max 0 (!total_bytes - bytes);
           (* Fail closed: delete the underlying blob ONLY when metadata is
              readable as non-Durable (or absent) AND sibling ephemeral pin
              inspection succeeds with [Ok false]. Any metadata or sibling
              directory read failure preserves the blob intact. *)
           let safe_to_delete =
             match get_meta_by_sha256 t ~sha256 with
             | Ok (Some { retention = Durable; _ }) -> false
             | Error err ->
               Printf.eprintf
                 "masc.attachment_store: skipping ephemeral blob deletion for %s: meta unreadable (%s)\n%!"
                 sha256
                 (get_error_to_string err);
               false
             | Ok (Some { retention = Ephemeral _; _ }) | Ok None ->
               (match is_pinned_elsewhere_unlocked t ~excluding_keeper:keeper sha256 with
                | Ok true -> false
                | Ok false -> true
                | Error detail ->
                  Printf.eprintf
                    "masc.attachment_store: skipping ephemeral blob deletion for %s: sibling pin check failed (%s)\n%!"
                    sha256
                    detail;
                  false)
           in
           if safe_to_delete
           then (
             (match delete_unreferenced_unlocked t ~sha256 with
              | Ok _ ->
                (* Metadata and bytes are gone; leave the one trace of the
                   eviction behind so an absent lookup can name it. *)
                (match mark_ephemeral_evicted_unlocked t sha256 with
                 | Ok () -> ()
                 | Error detail ->
                   Printf.eprintf
                     "masc.attachment_store: could not write eviction marker for %s: %s\n%!"
                     sha256
                     detail)
              | Error detail ->
                Printf.eprintf
                  "masc.attachment_store: failed deleting unreferenced ephemeral blob %s: %s\n%!"
                  sha256
                  detail);
             (* Keep the marker set bounded as evictions accumulate: a marker
                older than the retention window is dropped on the shard this
                eviction touched. Already inside the store lock, so use the
                unlocked shard sweep. It runs whether or not the deletion and
                marker write above succeeded — an aged marker is stale either
                way — and its own failure is reported only as a warning so a
                cleanup problem never turns this eviction into an exception. *)
             (match
                prune_evicted_markers_in_shard_unlocked
                  t
                  ~shard:(shard_of_sha256 sha256)
                  ~now:(Unix.gettimeofday ())
                  ~retention_seconds:evicted_marker_retention_seconds
              with
              | Ok _ -> ()
              | Error detail ->
                Printf.eprintf
                  "masc.attachment_store: skipped eviction marker sweep for shard %s: %s\n%!"
                  (shard_of_sha256 sha256)
                  detail))))
      sorted)
;;

let opaque_binary_mime = "application/octet-stream"

(* Bytes no signature names are text only when the body is UTF-8 without
   binary control bytes and the declaration is absent, opaque, or one of the
   closed text types. Any other declaration is refused (RFC
   a-keeper-answers-slack-with-rich-blocks-and-files §3.5). *)
let text_of_unrecognized ~declared bytes =
  let refused = Error (Unsupported_or_unknown_format { declared_mime = declared }) in
  match Text_format.body_fault bytes with
  | Some (Text_format.Not_utf8 | Text_format.Control_byte _) -> refused
  | None ->
    (match declared with
     | None -> Ok (Text Text_format.Plain)
     | Some declared when String.equal declared opaque_binary_mime ->
       Ok (Text Text_format.Plain)
     | Some declared ->
       (match Text_format.of_mime declared with
        | Some format -> Ok (Text format)
        | None -> refused))
;;

let validate_mime ~declared_mime ~bytes ~sniffed =
  let normalized_declared =
    Option.bind declared_mime (fun raw ->
      let n = normalize_mime_header raw in
      if String.equal n "" then None else Some n)
  in
  match normalized_declared with
  | Some d when is_forbidden_declared_mime d -> Error (Forbidden_mime d)
  | Some _ | None ->
    (match sniffed with
     | Password_protected format -> Error (Encrypted_document format)
     | Unrecognized ->
       (match looks_like_forbidden_active_content bytes with
        | Some forbidden -> Error (Forbidden_mime forbidden)
        | None -> text_of_unrecognized ~declared:normalized_declared bytes)
     | Supported sniffed ->
       (match normalized_declared with
        | None | Some "application/octet-stream" -> Ok sniffed
        | Some declared ->
          (match supported_mime_of_normalized declared with
           | Some declared_supported when declared_supported = sniffed -> Ok sniffed
           | Some _ | None ->
             Error (Mime_mismatch { declared; sniffed = mime_to_string sniffed }))))
;;

let is_opaque_binary (meta : meta) =
  String.equal meta.mime_type opaque_binary_mime
;;

let text_content_type = "text/plain; charset=utf-8"

let served_content_type (meta : meta) =
  if is_opaque_binary meta
  then opaque_binary_mime
  else (
    match mime_of_string meta.mime_type with
    | Some (Text _) -> text_content_type
    | Some
        ( Image_png | Image_jpeg | Image_webp | Image_gif | Document _ | Audio_mpeg
        | Audio_wav | Audio_ogg | Audio_midi | Audio_mp4 | Audio_webm | Video_mp4
        | Video_webm | Video_quicktime )
    | None -> meta.mime_type)
;;

let persist_verified
      ~ephemeral_max_entries
      ~ephemeral_max_bytes
      ~now
      ~mime_type
      ~kind
      ~width
      ~height
      ~filename
      ~origin
      ~created_by
      ~retention
      t
      ~bytes
      ~sha256
  =
  let open Result.Syntax in
  let actual = String.length bytes in
  let id = id_prefix ^ sha256 in
  let bpath = blob_path t sha256 in
  let mpath = meta_path t sha256 in
  let clean_filename = Option.bind filename sanitize_filename in
  let clean_created_by =
    let s = String.trim created_by in
    if String.equal s "" then "unknown" else s
  in
  with_store_lock (fun () ->
    let* () =
      ensure_owned_dir t (Filename.dirname bpath)
      |> Result.map_error (fun e -> Store_io_failed e)
    in
    let* () =
      ensure_owned_dir t (Filename.dirname mpath)
      |> Result.map_error (fun e -> Store_io_failed e)
    in
    (* Write raw blob first so metadata never points to an absent blob.
       Verify ownership and content digest on any pre-existing blob: reuse only
       when an owned regular file already matches [sha256] (touching its mtime
       to reset GC grace), atomically repair an owned regular file whose bytes
       are corrupt/truncated, and fail closed on symlink/ownership/I/O errors. *)
    let* () =
      match Fs_compat.sha256_owned_regular_file ~ownership_root:t.base_path bpath with
      | Ok (Some actual_sha) when String.equal actual_sha sha256 ->
        (try Unix.utimes bpath now now with Unix.Unix_error _ -> ());
        Ok ()
      | Ok (Some _) ->
        remove_thumbs_for_sha256 t sha256;
        Fs_compat.save_file_atomic_strict bpath bytes
        |> Result.map_error (fun e -> Store_io_failed e)
      | Ok None ->
        Fs_compat.save_file_atomic_strict bpath bytes
        |> Result.map_error (fun e -> Store_io_failed e)
      | Error err ->
        Error (Store_io_failed (Fs_compat.owned_regular_file_read_error_to_string err))
    in
    let* existing_meta =
      match read_meta_by_validated_sha256 t ~id sha256 with
      | Ok existing -> Ok existing
      | Error (Read_failed detail) -> Error (Store_io_failed detail)
      | Error ((Corrupt_metadata _ | Invalid_id _ | Integrity_mismatch _) as err) ->
        Error (Store_io_failed (get_error_to_string err))
    in
    let final_meta, needs_meta_write =
      match existing_meta with
      | None ->
        ( { id
          ; sha256
          ; mime_type
          ; kind
          ; bytes = actual
          ; width
          ; height
          ; filename = clean_filename
          ; origin
          ; created_at_unix = now
          ; created_by = clean_created_by
          ; retention
          }
        , true )
      | Some prev ->
        (* Never downgrade Durable to Ephemeral; promote Ephemeral -> Durable. *)
        let next_retention, upgraded =
          match prev.retention, retention with
          | Durable, (Durable | Ephemeral _) -> Durable, false
          | Ephemeral _, Durable -> Durable, true
          | (Ephemeral _ as r), Ephemeral _ -> r, false
        in
        let next_filename =
          match prev.filename, clean_filename with
          | (Some _ as existing), _ -> existing
          | None, (Some _ as newly) -> newly
          | None, None -> None
        in
        let filename_changed = prev.filename <> next_filename in
        ( { prev with retention = next_retention; filename = next_filename }
        , upgraded || filename_changed )
    in
    let* () =
      if not needs_meta_write
      then Ok ()
      else (
        let payload = Yojson.Safe.to_string (meta_to_sidecar_json final_meta) in
        Fs_compat.save_file_atomic_strict mpath payload
        |> Result.map_error (fun e -> Store_io_failed e))
    in
    let* () =
      match retention with
      | Durable -> Ok ()
      | Ephemeral { keeper } ->
        let pin_path = ephemeral_pin_path t ~keeper sha256 in
        let* () =
          ensure_owned_dir t (Filename.dirname pin_path)
          |> Result.map_error (fun e -> Store_io_failed e)
        in
        let* () =
          Fs_compat.save_file_atomic_strict pin_path (pin_payload ~bytes:actual ~pinned_at:now)
          |> Result.map_error (fun e -> Store_io_failed e)
        in
        prune_ephemeral_keeper_unlocked
          t
          ~keeper
          ~max_entries:ephemeral_max_entries
          ~max_total_bytes:ephemeral_max_bytes
          ~just_pinned_sha256:sha256;
        Ok ()
    in
    (* A fresh store of these bytes makes an older eviction marker stale: the
       attachment is present again, so it must not report evicted. *)
    (try remove_file_if_exists (evicted_marker_path t sha256) with
     | Unix.Unix_error _ -> ());
    Ok final_meta)
;;

let put
      ?max_bytes:max_bytes_opt
      ?(ephemeral_max_entries = default_ephemeral_max_entries)
      ?(ephemeral_max_bytes = default_ephemeral_max_bytes)
      ?(now = Unix.gettimeofday ())
      ?declared_mime
      ?filename
      ~origin
      ~created_by
      ~retention
      t
      ~bytes
  =
  let open Result.Syntax in
  let actual = String.length bytes in
  if actual = 0
  then Error Empty_payload
  else (
    let sniffed = sniff bytes in
    let pre_limit =
      match max_bytes_opt with
      | Some explicit -> explicit
      | None ->
        (match sniffed with
         | Supported mime ->
           (match media_kind_of_mime mime with
            | Video -> max_video_bytes ()
            | Image | Audio | Document -> max_bytes ())
         | Password_protected _ | Unrecognized -> max_bytes ())
    in
    if actual > pre_limit
    then Error (Payload_too_large { actual; maximum = pre_limit })
    else (
      let* () =
        match retention with
        | Durable -> Ok ()
        | Ephemeral { keeper } ->
          if is_valid_keeper_name keeper
          then Ok ()
          else Error (Invalid_keeper_name keeper)
      in
      let* sniffed = validate_mime ~declared_mime ~bytes ~sniffed in
      let kind = media_kind_of_mime sniffed in
      let sha256 = Agent_core_sha256.to_hex (Agent_core_sha256.digest_string bytes) in
      let width, height =
        match image_dimensions_of_mime sniffed bytes with
        | Some (w, h) -> Some w, Some h
        | None -> None, None
      in
      persist_verified
        ~ephemeral_max_entries
        ~ephemeral_max_bytes
        ~now
        ~mime_type:(mime_to_string sniffed)
        ~kind
        ~width
        ~height
        ~filename
        ~origin
        ~created_by
        ~retention
        t
        ~bytes
        ~sha256))
;;

let put_opaque
      ?max_bytes:max_bytes_opt
      ?(ephemeral_max_entries = default_ephemeral_max_entries)
      ?(ephemeral_max_bytes = default_ephemeral_max_bytes)
      ?(now = Unix.gettimeofday ())
      ?declared_mime
      ?filename
      ~origin
      ~created_by
      ~retention
      t
      ~bytes
  =
  let open Result.Syntax in
  let limit = Option.value max_bytes_opt ~default:(max_bytes ()) in
  let actual = String.length bytes in
  let normalized_declared =
    Option.bind declared_mime (fun raw ->
      let n = normalize_mime_header raw in
      if String.equal n "" then None else Some n)
  in
  if actual = 0
  then Error Empty_payload
  else if actual > limit
  then Error (Payload_too_large { actual; maximum = limit })
  else if origin = User_upload
  then Error (Unsupported_or_unknown_format { declared_mime = normalized_declared })
  else
    let* () =
      match retention with
      | Durable -> Ok ()
      | Ephemeral { keeper } ->
        if is_valid_keeper_name keeper
        then Ok ()
        else Error (Invalid_keeper_name keeper)
    in
    let* () =
      match normalized_declared with
      | Some d when is_forbidden_declared_mime d -> Error (Forbidden_mime d)
      | Some _ | None ->
        (match looks_like_forbidden_active_content bytes with
         | Some forbidden -> Error (Forbidden_mime forbidden)
         | None -> Ok ())
    in
    let mime_type, kind, (width, height) =
      match sniff_mime bytes with
      | Some known ->
        let agrees =
          match normalized_declared with
          | None | Some "application/octet-stream" -> true
          | Some declared ->
            (match supported_mime_of_normalized declared with
             | Some d -> d = known
             | None -> false)
        in
        if agrees
        then (
          let dims =
            match image_dimensions_of_mime known bytes with
            | Some (w, h) -> Some w, Some h
            | None -> None, None
          in
          mime_to_string known, media_kind_of_mime known, dims)
        else opaque_binary_mime, Document, (None, None)
      | None -> opaque_binary_mime, Document, (None, None)
    in
    let sha256 = Agent_core_sha256.to_hex (Agent_core_sha256.digest_string bytes) in
    persist_verified
      ~ephemeral_max_entries
      ~ephemeral_max_bytes
      ~now
      ~mime_type
      ~kind
      ~width
      ~height
      ~filename
      ~origin
      ~created_by
      ~retention
      t
      ~bytes
      ~sha256
;;

let promote_to_durable t ~id =
  let open Result.Syntax in
  let* sha256 =
    match parse_id id with
    | Ok s -> Ok s
    | Error _ -> Error (Invalid_id id)
  in
  with_store_lock (fun () ->
    let* meta_opt = read_meta_by_validated_sha256 t ~id sha256 in
    match meta_opt with
    | None -> Ok None
    | Some m ->
      (match m.retention with
       | Durable -> Ok (Some m)
       | Ephemeral _ ->
         let promoted = { m with retention = Durable } in
         let mpath = meta_path t sha256 in
         let payload = Yojson.Safe.to_string (meta_to_sidecar_json promoted) in
         (match Fs_compat.save_file_atomic_strict mpath payload with
          | Ok () -> Ok (Some promoted)
          | Error detail -> Error (Read_failed ("promote write failed: " ^ detail)))))
;;

let list_ephemeral t ~keeper =
  if not (is_valid_keeper_name keeper)
  then Error (Printf.sprintf "invalid keeper name: %S" keeper)
  else (
    let dir = ephemeral_keeper_dir t keeper in
    if not (Sys.file_exists dir)
    then Ok []
    else (
      try
        let entries = Sys.readdir dir |> Array.to_list in
        let items =
          List.filter_map
            (fun name ->
               if not (is_valid_sha256 name)
               then None
               else (
                 let path = Filename.concat dir name in
                 let pinned_at =
                   match read_pin_info t path with
                   | Some (_, ts) -> ts
                   | None -> 0.0
                 in
                 match get_meta_by_sha256 t ~sha256:name with
                 | Ok (Some m) -> Some (pinned_at, m)
                 | Ok None | Error _ -> None))
            entries
        in
        let sorted =
          List.sort
            (fun (ts_a, (a : meta)) (ts_b, (b : meta)) ->
               match Float.compare ts_b ts_a with
               | 0 -> String.compare a.sha256 b.sha256
               | c -> c)
            items
        in
        Ok (List.map snd sorted)
      with
      | Sys_error msg -> Error msg
      | Unix.Unix_error (code, fn, arg) ->
        Error (Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message code))))
;;

let list_all_ephemeral_pins t =
  let open Result.Syntax in
  let root = ephemeral_root t in
  match Unix.lstat root with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok String_set.empty
  | exception Unix.Unix_error (code, fn, arg) ->
    Error (Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message code))
  | { Unix.st_kind =
        Unix.S_REG | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK
    ; _
    } ->
    Error (Printf.sprintf "ephemeral root %s is not a directory" root)
  | { Unix.st_kind = Unix.S_DIR; _ } ->
    let* keepers =
      try Ok (Sys.readdir root |> Array.to_list) with
      | Sys_error msg -> Error (Printf.sprintf "readdir(%s): %s" root msg)
      | Unix.Unix_error (code, fn, arg) ->
        Error (Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message code))
    in
    List.fold_left
      (fun acc_res keeper ->
         let* acc = acc_res in
         if not (is_valid_keeper_name keeper)
         then Ok acc
         else (
           let dir = Filename.concat root keeper in
           match Unix.lstat dir with
           | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok acc
           | exception Unix.Unix_error (code, fn, arg) ->
             Error (Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message code))
           | { Unix.st_kind = Unix.S_DIR; _ } ->
             let* entries =
               try Ok (Sys.readdir dir |> Array.to_list) with
               | Sys_error msg -> Error (Printf.sprintf "readdir(%s): %s" dir msg)
               | Unix.Unix_error (code, fn, arg) ->
                 Error (Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message code))
             in
             Ok
               (List.fold_left
                  (fun set name ->
                     if is_valid_sha256 name then String_set.add name set else set)
                  acc
                  entries)
           | { Unix.st_kind =
                 Unix.S_REG | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK
             ; _
             } ->
             Error (Printf.sprintf "ephemeral entry %s is not a directory" dir)))
      (Ok String_set.empty)
      keepers
;;

let list_all_blobs t =
  let open Result.Syntax in
  let root = blobs_root t in
  match Unix.lstat root with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok []
  | exception Unix.Unix_error (code, fn, arg) ->
    Error (Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message code))
  | { Unix.st_kind =
        Unix.S_REG | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK
    ; _
    } ->
    Error (Printf.sprintf "blobs root %s is not a directory" root)
  | { Unix.st_kind = Unix.S_DIR; _ } ->
    let* shards =
      try Ok (Sys.readdir root |> Array.to_list |> List.sort String.compare) with
      | Sys_error msg -> Error (Printf.sprintf "readdir(%s): %s" root msg)
      | Unix.Unix_error (code, fn, arg) ->
        Error (Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message code))
    in
    let* rev_digests =
      List.fold_left
        (fun acc_res shard ->
           let* acc = acc_res in
           if String.length shard <> 2 || not (String.for_all is_lower_hex_char shard)
           then Ok acc
           else (
             let sdir = Filename.concat root shard in
             match Unix.lstat sdir with
             | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok acc
             | exception Unix.Unix_error (code, fn, arg) ->
               Error (Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message code))
             | { Unix.st_kind = Unix.S_DIR; _ } ->
               let* names =
                 try Ok (Sys.readdir sdir |> Array.to_list |> List.sort String.compare) with
                 | Sys_error msg -> Error (Printf.sprintf "readdir(%s): %s" sdir msg)
                 | Unix.Unix_error (code, fn, arg) ->
                   Error (Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message code))
               in
               Ok
                 (List.fold_left
                    (fun acc name ->
                       if is_valid_sha256 name && String.starts_with ~prefix:shard name
                       then name :: acc
                       else acc)
                    acc
                    names)
             | { Unix.st_kind =
                   Unix.S_REG | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK
               ; _
               } ->
               Error (Printf.sprintf "blob shard %s is not a directory" sdir)))
        (Ok [])
        shards
    in
    Ok (List.rev rev_digests)
;;

let regular_file_mtime path =
  match Unix.lstat path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok None
  | exception Unix.Unix_error (code, fn, arg) ->
    Error (Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message code))
  | { Unix.st_kind = Unix.S_REG; st_mtime; _ } -> Ok (Some st_mtime)
  | { Unix.st_kind =
        Unix.S_DIR | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK
    ; _
    } ->
    Error (Printf.sprintf "attachment entry %s is not a regular file" path)
;;

let blob_last_modified_at t ~sha256 =
  let open Result.Syntax in
  if not (is_valid_sha256 sha256)
  then Error (Printf.sprintf "invalid sha256: %S" sha256)
  else (
    let* bm = regular_file_mtime (blob_path t sha256) in
    let* mm = regular_file_mtime (meta_path t sha256) in
    match bm, mm with
    | None, None -> Ok None
    | Some a, None -> Ok (Some a)
    | None, Some b -> Ok (Some b)
    | Some a, Some b -> Ok (Some (Float.max a b)))
;;

(* --- Image derivative generation (downscale / PNG transcode + thumbs cache) --- *)

type blocking_runner = { run_blocking : 'a. (unit -> 'a) -> 'a }

let inline_blocking = { run_blocking = (fun f -> f ()) }

let read_file_binary path =
  let ic = open_in_bin path in
  Fun.protect
    ~finally:(fun () -> close_in_noerr ic)
    (fun () ->
      let len = in_channel_length ic in
      really_input_string ic len)
;;

type raster_mime =
  | R_png
  | R_jpeg
  | R_gif
  | R_webp

let raster_mime_of_string = function
  | "image/png" -> Some R_png
  | "image/jpeg" -> Some R_jpeg
  | "image/gif" -> Some R_gif
  | "image/webp" -> Some R_webp
  | _ -> None
;;

let supported_mime_of_raster = function
  | R_png -> Image_png
  | R_jpeg -> Image_jpeg
  | R_gif -> Image_gif
  | R_webp -> Image_webp
;;

let sips_format_name = function
  | R_png -> "png"
  | R_jpeg -> "jpeg"
  | R_gif -> "gif"
  | R_webp -> "png" (* macOS sips cannot write WebP; emit PNG *)
;;

let ffmpeg_first_frame_argv ~input_demuxer ~in_file ~out_file ~max_px =
  let scale =
    match max_px with
    | None -> []
    | Some px ->
      [ "-vf"
      ; Printf.sprintf
          "scale='min(%d,iw)':'min(%d,ih)':force_original_aspect_ratio=decrease"
          px
          px
      ]
  in
  [ "ffmpeg"
  ; "-nostdin"
  ; "-hide_banner"
  ; "-loglevel"
  ; "error"
  ; "-y"
  ; "-ss"
  ; "0"
  ; "-protocol_whitelist"
  ; "file"
  ; "-f"
  ; input_demuxer
  ; "-i"
  ; in_file
  ; "-frames:v"
  ; "1"
  ]
  @ scale
  @ [ "-f"; "image2"; "-vcodec"; "png"; out_file ]
;;

let run_transform_argv ~blocking ~in_file ~out_file ~max_px ~src_raster ~out_raster =
  let sips_argv =
    let fmt =
      if src_raster <> out_raster || src_raster = R_webp
      then [ "-s"; "format"; sips_format_name out_raster ]
      else []
    in
    let resize =
      match max_px with
      | Some px -> [ "-Z"; string_of_int px ]
      | None -> []
    in
    ("sips" :: fmt) @ resize @ [ in_file; "--out"; out_file ]
  in
  let magick_in =
    match src_raster with
    | R_gif -> in_file ^ "[0]"
    (* WebP's first frame is already placed on the logical canvas by the
       decoder. Select it before writing a single PNG. *)
    | R_webp when out_raster = R_png -> in_file ^ "[0]"
    | R_png | R_jpeg | R_webp -> in_file
  in
  let gif_to_png = src_raster = R_gif && out_raster = R_png in
  let magick_plan bin =
    (* The selected GIF frame may be an offset patch. Coalesce only that
       frame onto the logical canvas before resizing. *)
    let canvas = if gif_to_png then [ "-background"; "none"; "-coalesce" ] else [] in
    let resize =
      match max_px with
      | Some px -> [ "-resize"; Printf.sprintf "%dx%d>" px px ]
      | None -> []
    in
    [ bin; magick_in ] @ canvas @ resize @ [ out_file ]
  in
  let ffmpeg_fallback =
    if gif_to_png
    then [ ffmpeg_first_frame_argv ~input_demuxer:"gif" ~in_file ~out_file ~max_px ]
    else []
  in
  let plans =
    [ sips_argv; magick_plan "magick"; magick_plan "convert" ] @ ffmpeg_fallback
  in
  let rec try_plans errors = function
    | [] -> Error (String.concat "; " (List.rev errors))
    | argv :: rest ->
      blocking.run_blocking (fun () ->
        try remove_file_if_exists out_file with Unix.Unix_error _ -> ());
      (* Subprocess invocation runs directly on the caller's Eio fiber so
         [Process_eio] can enter [Eio.Switch.run] once [Process_eio.init] is
         active without raising [Effect.Unhandled] in a systhread. *)
      (match
         Process_eio.run_argv_with_status_split_or_refusal
           ~timeout_sec:transform_timeout_sec
           argv
       with
       | Error refusal ->
         let msg =
           Printf.sprintf
             "%s: %s"
             (List.hd argv)
             (Process_eio.spawn_refusal_to_string refusal)
         in
         try_plans (msg :: errors) rest
       | Ok (status, _stdout, stderr) ->
         (match Process_eio.exit_reason_of_status status with
          | Process_eio.Completed 0 ->
            let read_and_validate =
              blocking.run_blocking (fun () ->
                if Sys.file_exists out_file
                   &&
                   (match Fs_compat.file_size out_file with
                    | Some sz -> sz > 0
                    | None -> false)
                then (
                  let out_bytes = read_file_binary out_file in
                  let expected_mime = supported_mime_of_raster out_raster in
                  match sniff_mime out_bytes with
                  | Some actual_mime when actual_mime = expected_mime ->
                    let dims_ok =
                      match max_px, detect_image_dimensions out_bytes with
                      | None, _ -> true
                      | Some bound, Some (w, h) -> max w h <= bound
                      | Some _, None -> false
                    in
                    if dims_ok
                    then Ok (mime_to_string actual_mime, out_bytes)
                    else
                      Error
                        (Printf.sprintf
                           "%s output dimensions exceeded max_px or were unreadable"
                           (List.hd argv))
                  | Some actual_mime ->
                    Error
                      (Printf.sprintf
                         "%s wrote %s instead of %s"
                         (List.hd argv)
                         (mime_to_string actual_mime)
                         (mime_to_string expected_mime))
                  | None ->
                    Error (Printf.sprintf "%s wrote unrecognized image output" (List.hd argv)))
                else
                  Error
                    (Printf.sprintf "%s exited 0 without writing output (%s)"
                       (List.hd argv) (String.trim stderr)))
            in
            (match read_and_validate with
             | Ok _ as ok -> ok
             | Error msg -> try_plans (msg :: errors) rest)
          | Process_eio.Completed code ->
            let msg =
              Printf.sprintf "%s exited %d (%s)" (List.hd argv) code (String.trim stderr)
            in
            try_plans (msg :: errors) rest
          | Process_eio.Timed_out ->
            try_plans (Printf.sprintf "%s timed out" (List.hd argv) :: errors) rest
          | Process_eio.Signaled sig_n ->
            try_plans
              (Printf.sprintf "%s signaled %d" (List.hd argv) sig_n :: errors)
              rest
          | Process_eio.Stopped sig_n ->
            try_plans
              (Printf.sprintf "%s stopped %d" (List.hd argv) sig_n :: errors)
              rest))
  in
  try_plans [] plans
;;

let video_input_spec_of_mime_string = function
  | "video/mp4" -> Some (".mp4", "mov,mp4,m4a,3gp,3g2,mj2")
  | "video/webm" -> Some (".webm", "matroska,webm")
  | "video/quicktime" -> Some (".mov", "mov,mp4,m4a,3gp,3g2,mj2")
  | _ -> None
;;

let remove_temp_quietly path =
  try Sys.remove path with
  | Sys_error _ | Unix.Unix_error _ -> ()
;;

(* The converter creates its output itself. Keep both paths below a private
   directory even if the subprocess uses a more permissive file mode. *)
let transform_raster_bytes ~blocking ~raw_bytes ~max_px ~src_raster ~out_raster =
  let ext raster = extension_of_mime (supported_mime_of_raster raster) in
  let protected_io f =
    let run () = blocking.run_blocking f in
    if Eio_guard.is_eio_fiber () then Eio.Cancel.protect run else run ()
  in
  try
    let dir = protected_io (fun () -> Filename.temp_dir ~perms:0o700 "masc_raster_" "") in
    let in_file = Filename.concat dir ("src" ^ ext src_raster) in
    let out_file = Filename.concat dir ("view" ^ ext out_raster) in
    Fun.protect ~finally:(fun () -> protected_io (fun () -> Fs_compat.remove_tree dir))
      (fun () ->
        blocking.run_blocking (fun () -> Out_channel.with_open_bin in_file (fun oc ->
          output_string oc raw_bytes));
        run_transform_argv ~blocking ~in_file ~out_file ~max_px ~src_raster ~out_raster)
  with
  | Sys_error detail -> Error detail
  | Unix.Unix_error (code, fn, _) -> Error (fn ^ ": " ^ Unix.error_message code)
;;

let private_png_thumbnail ?(blocking = inline_blocking) ~max_px ~bytes () =
  if max_px <= 0 then Error (Invalid_max_px max_px)
  else
    let mime = Option.map mime_to_string (sniff_mime bytes) in
    match Option.bind mime raster_mime_of_string with
    | None -> Error (Not_an_image (Option.value mime ~default:"application/octet-stream"))
    | Some src_raster ->
      let px = quantize_thumb_px max_px in
      match src_raster, detect_image_dimensions bytes with
      | R_png, Some (w, h) when w > 0 && h > 0 && max w h <= px -> Ok bytes
      | (R_png | R_jpeg | R_webp | R_gif), _ ->
        transform_raster_bytes ~blocking ~raw_bytes:bytes ~max_px:(Some px)
          ~src_raster ~out_raster:R_png
        |> Result.map snd |> Result.map_error (fun detail -> Transform_failed detail)
;;

let run_ffmpeg_poster_argv ~blocking ~input_demuxer ~in_file ~out_file ~max_px =
  blocking.run_blocking (fun () ->
    try remove_file_if_exists out_file with Unix.Unix_error _ -> ());
  let argv =
    ffmpeg_first_frame_argv ~input_demuxer ~in_file ~out_file ~max_px:(Some max_px)
  in
  (* Subprocess invocation runs directly on the caller's Eio fiber (never
     inside [blocking]), matching [run_transform_argv]. *)
  match
    Process_eio.run_argv_with_status_split_or_refusal
      ~timeout_sec:transform_timeout_sec
      argv
  with
  | Error refusal ->
    Error (Printf.sprintf "ffmpeg: %s" (Process_eio.spawn_refusal_to_string refusal))
  | Ok (status, _stdout, stderr) ->
    (match Process_eio.exit_reason_of_status status with
     | Process_eio.Completed 0 ->
       blocking.run_blocking (fun () ->
         if Sys.file_exists out_file
            &&
            (match Fs_compat.file_size out_file with
             | Some sz -> sz > 0
             | None -> false)
         then (
           let out_bytes = read_file_binary out_file in
           match Option.map mime_to_string (sniff_mime out_bytes) with
           | Some "image/png" ->
             (match detect_image_dimensions out_bytes with
              | Some (w, h) when max w h <= max_px -> Ok ("image/png", out_bytes)
              | Some _ | None ->
                Error "ffmpeg poster output dimensions exceeded max_px or were unreadable")
           | Some other ->
             Error (Printf.sprintf "ffmpeg wrote %s instead of image/png" other)
           | None -> Error "ffmpeg wrote unrecognized poster output")
         else
           Error
             (Printf.sprintf "ffmpeg exited 0 without writing poster (%s)" (String.trim stderr)))
     | Process_eio.Completed code ->
       Error (Printf.sprintf "ffmpeg exited %d (%s)" code (String.trim stderr))
     | Process_eio.Timed_out -> Error "ffmpeg timed out"
     | Process_eio.Signaled sig_n -> Error (Printf.sprintf "ffmpeg signaled %d" sig_n)
     | Process_eio.Stopped sig_n -> Error (Printf.sprintf "ffmpeg stopped %d" sig_n))
;;

let get_video_poster
      ?(blocking = inline_blocking)
      ?max_px
      t
      ~(meta : meta)
      ~raw_bytes
  =
  match meta.kind, video_input_spec_of_mime_string meta.mime_type with
  | (Image | Audio | Document), _ | Video, None -> Error (Not_an_image meta.mime_type)
  | Video, Some (src_ext, input_demuxer) ->
    (match max_px with
     | Some px when px <= 0 -> Error (Invalid_max_px px)
     | Some _ | None ->
       let poster_px =
         quantize_thumb_px (Option.value max_px ~default:default_poster_px)
       in
       let variant_key = Printf.sprintf "poster_%d" poster_px in
       let cache_path =
         thumb_path t ~sha256:meta.sha256 ~variant_key ~ext:".png"
       in
       let generate () =
         let in_file, out_file =
           blocking.run_blocking (fun () ->
             let in_file, in_oc =
               Filename.open_temp_file ~mode:[ Open_binary ] "masc_vid_in_" src_ext
             in
             (try
                Fun.protect
                  ~finally:(fun () -> close_out_noerr in_oc)
                  (fun () -> output_string in_oc raw_bytes)
              with
              | exn ->
                remove_temp_quietly in_file;
                raise exn);
             try
               let out_file = Filename.temp_file "masc_vid_out_" ".png" in
               in_file, out_file
             with
             | exn ->
               remove_temp_quietly in_file;
               raise exn)
         in
         let res =
           Fun.protect
             ~finally:(fun () ->
               Eio.Cancel.protect (fun () ->
                 remove_temp_quietly in_file;
                 remove_temp_quietly out_file))
             (fun () ->
               run_ffmpeg_poster_argv
                 ~blocking
                 ~input_demuxer
                 ~in_file
                 ~out_file
                 ~max_px:poster_px)
         in
         match res with
         | Error detail -> Error (Transform_failed detail)
         | Ok (actual_mime, out_bytes) ->
           blocking.run_blocking (fun () ->
             match ensure_owned_dir t (Filename.dirname cache_path) with
             | Ok () -> ignore (Fs_compat.save_file_atomic_strict cache_path out_bytes)
             | Error _ -> ());
           Ok (actual_mime, out_bytes)
       in
       let cached_hit =
         blocking.run_blocking (fun () ->
           match Fs_compat.load_owned_regular_file ~ownership_root:t.base_path cache_path with
           | Ok (Some cached) ->
             (match Option.map mime_to_string (sniff_mime cached), detect_image_dimensions cached with
              | Some "image/png", Some (w, h) when max w h <= poster_px ->
                Some ("image/png", cached)
              | (Some _ | None), (Some _ | None) ->
                (try remove_file_if_exists cache_path with Unix.Unix_error _ -> ());
                None)
           | Ok None | Error _ -> None)
       in
       match cached_hit with
       | Some hit -> Ok hit
       | None -> generate ())
;;

let get_image_derivative
      ?(blocking = inline_blocking)
      ?max_px
      ~target_format
      t
      ~(meta : meta)
      ~raw_bytes
  =
  match meta.kind, raster_mime_of_string meta.mime_type with
  | Video, _ ->
    (match target_format with
     | Force_png -> get_video_poster ~blocking ?max_px t ~meta ~raw_bytes
     | Native_format -> Error (Not_an_image meta.mime_type))
  | (Audio | Document), _ | Image, None -> Error (Not_an_image meta.mime_type)
  | Image, Some src_raster ->
    (match max_px with
     | Some px when px <= 0 -> Error (Invalid_max_px px)
     | Some _ | None ->
       let quantized_px = Option.map quantize_thumb_px max_px in
       let out_raster =
         match target_format, src_raster with
         | Force_png, _ -> R_png
         | Native_format, R_webp ->
           (* Keep WebP when no resize needed; when resized via sips, output is PNG *)
           (match quantized_px with
            | None -> R_webp
            | Some _ -> R_png)
         | Native_format, (R_png | R_jpeg | R_gif as r) -> r
       in
       let dims_within_bound =
         match quantized_px, meta.width, meta.height with
         | None, _, _ -> true
         | Some bound, Some w, Some h -> max w h <= bound
         | Some _, None, _ | Some _, _, None -> false
       in
       if dims_within_bound && src_raster = out_raster
       then Ok (meta.mime_type, raw_bytes)
       else (
         let out_mime_supported = supported_mime_of_raster out_raster in
         let out_ext = extension_of_mime out_mime_supported in
         let size_key =
           match quantized_px with
           | Some px -> string_of_int px
           | None -> "orig"
         in
         let variant_key =
           if src_raster = R_gif && out_raster = R_png
           then size_key ^ "_gif_canvas"
           else size_key
         in
         let cache_path = thumb_path t ~sha256:meta.sha256 ~variant_key ~ext:out_ext in
         let generate () =
           let res = transform_raster_bytes ~blocking ~raw_bytes ~max_px:quantized_px
               ~src_raster ~out_raster in
           match res with
           | Error detail -> Error (Transform_failed detail)
           | Ok (actual_mime, out_bytes) ->
             blocking.run_blocking (fun () ->
               match ensure_owned_dir t (Filename.dirname cache_path) with
               | Ok () -> ignore (Fs_compat.save_file_atomic_strict cache_path out_bytes)
               | Error _ -> ());
             Ok (actual_mime, out_bytes)
         in
         let cached_hit =
           blocking.run_blocking (fun () ->
             match Fs_compat.load_owned_regular_file ~ownership_root:t.base_path cache_path with
             | Ok (Some cached) ->
               (match sniff_mime cached with
                | Some m when m = out_mime_supported ->
                  let dims_ok =
                    match quantized_px, detect_image_dimensions cached with
                    | None, _ -> true
                    | Some bound, Some (w, h) -> max w h <= bound
                    | Some _, None -> false
                  in
                  if dims_ok
                  then Some (mime_to_string m, cached)
                  else (
                    (try remove_file_if_exists cache_path with Unix.Unix_error _ -> ());
                    None)
                | Some _ | None ->
                  (* Corrupt or wrong-format cache file is removed and regenerated cleanly. *)
                  (try remove_file_if_exists cache_path with Unix.Unix_error _ -> ());
                  None)
             | Ok None | Error _ -> None)
         in
         match cached_hit with
         | Some hit -> Ok hit
         | None -> generate ()))
;;

let resize_png_to_cache_path
      ?(blocking = inline_blocking)
      ~max_px
      t
      ~cache_path
      ~png_bytes
  =
  if max_px <= 0
  then Error (Invalid_max_px max_px)
  else (
    match sniff_mime png_bytes with
    | Some Image_png ->
      let quantized_px = quantize_thumb_px max_px in
      let dims_within_bound =
        match detect_image_dimensions png_bytes with
        | Some (w, h) -> max w h <= quantized_px
        | None -> false
      in
      if dims_within_bound
      then Ok png_bytes
      else (
        let cached_hit =
          blocking.run_blocking (fun () ->
            match Fs_compat.load_owned_regular_file ~ownership_root:t.base_path cache_path with
            | Ok (Some cached) ->
              (match sniff_mime cached with
               | Some Image_png ->
                 (match detect_image_dimensions cached with
                  | Some (w, h) when max w h <= quantized_px -> Some cached
                  | Some _ | None ->
                    (try remove_file_if_exists cache_path with Unix.Unix_error _ -> ());
                    None)
               | Some
                   ( Image_jpeg
                   | Image_webp
                   | Image_gif
                   | Document _
                   | Text _
                   | Audio_mpeg
                   | Audio_wav
                   | Audio_ogg
                   | Audio_midi
                   | Audio_mp4
                   | Audio_webm
                   | Video_mp4
                   | Video_webm
                   | Video_quicktime )
               | None ->
                 (try remove_file_if_exists cache_path with Unix.Unix_error _ -> ());
                 None)
            | Ok None | Error _ -> None)
        in
        match cached_hit with
        | Some hit -> Ok hit
        | None ->
          let in_file, out_file =
            blocking.run_blocking (fun () ->
              let in_file, in_oc =
                Filename.open_temp_file ~mode:[ Open_binary ] "masc_doc_page_in_" ".png"
              in
              Fun.protect
                ~finally:(fun () -> close_out_noerr in_oc)
                (fun () -> output_string in_oc png_bytes);
              let out_file = Filename.temp_file "masc_doc_page_out_" ".png" in
              in_file, out_file)
          in
          let res =
            Fun.protect
              ~finally:(fun () ->
                blocking.run_blocking (fun () ->
                  (try Sys.remove in_file with Sys_error _ | Unix.Unix_error _ -> ());
                  (try Sys.remove out_file with Sys_error _ | Unix.Unix_error _ -> ())))
              (fun () ->
                run_transform_argv
                  ~blocking
                  ~in_file
                  ~out_file
                  ~max_px:(Some quantized_px)
                  ~src_raster:R_png
                  ~out_raster:R_png)
          in
          (match res with
           | Error detail -> Error (Transform_failed detail)
           | Ok (_actual_mime, out_bytes) ->
             blocking.run_blocking (fun () ->
               match ensure_owned_dir t (Filename.dirname cache_path) with
               | Ok () -> ignore (Fs_compat.save_file_atomic_strict cache_path out_bytes)
               | Error _ -> ());
             Ok out_bytes))
    | Some
        ( Image_jpeg
        | Image_webp
        | Image_gif
        | Document _
        | Text _
        | Audio_mpeg
        | Audio_wav
        | Audio_ogg
        | Audio_midi
        | Audio_mp4
        | Audio_webm
        | Video_mp4
        | Video_webm
        | Video_quicktime )
    | None -> Error (Not_an_image "expected image/png"))
;;

(* --- Reachability scanning (att_<64hex> extractor) --- *)

let extract_att_ids text =
  let len = String.length text in
  let prefix_len = String.length id_prefix in
  let id_len = prefix_len + 64 in
  let rec scan i acc =
    if i + id_len > len
    then List.rev acc
    else if text.[i] = 'a'
            && text.[i + 1] = 't'
            && text.[i + 2] = 't'
            && text.[i + 3] = '_'
    then (
      let prev_ok =
        i = 0
        ||
        let p = text.[i - 1] in
        not (is_hex_char p || (p >= 'g' && p <= 'z') || (p >= 'G' && p <= 'Z') || p = '_')
      in
      let next_ok =
        i + id_len = len || not (is_hex_char text.[i + id_len])
      in
      if prev_ok && next_ok
      then (
        let sha = String.sub text (i + prefix_len) 64 in
        if is_valid_sha256 sha
        then scan (i + id_len) ((id_prefix ^ sha) :: acc)
        else scan (i + 1) acc)
      else scan (i + 1) acc)
    else scan (i + 1) acc
  in
  scan 0 []
;;

let id_of_reference reference =
  let reference = String.trim reference in
  let valid id = if Result.is_ok (parse_id id) then Some id else None in
  match valid reference with
  | Some _ as id -> id
  | None when String.starts_with ~prefix:url_prefix reference ->
    let rest =
      String.sub reference (String.length url_prefix)
        (String.length reference - String.length url_prefix)
    in
    valid
      (match String.index_opt rest '?' with
       | Some idx -> String.sub rest 0 idx
       | None -> rest)
  | None -> None
;;

let referenced_sha256_of_json_text text =
  let prefix_len = String.length id_prefix in
  List.fold_left
    (fun acc id ->
       let sha = String.sub id prefix_len 64 in
       String_set.add sha acc)
    String_set.empty
    (extract_att_ids text)
;;
