(** Typed attachment reference, MIME sniffing, local pasted-path normalization,
    and canonical [/api/v1/attachments] wire codecs shared across chat, board,
    journal, HTTP client, and display pipelines. *)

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

val equal_kind : kind -> kind -> bool
val equal : t -> t -> bool

val kind_to_string : kind -> string
val kind_of_string : string -> kind option
val kind_of_mime : string -> kind

val attachments_upload_path : string
val attachment_path_prefix : string
val media_path_prefix : string

type served_path =
  | Attachment_id of string  (** The rest of the path after {!attachment_path_prefix}. *)
  | Media_token of string  (** The rest of the path after {!media_path_prefix}. *)

val served_path : string -> served_path option
(** The server route a path names, with the rest of the path as written.
    [None] for any other path. *)

val is_attachment_path : string -> bool
(** [true] for canonical [/api/v1/attachments/<id>] and server-delegated
    [/api/v1/media/<sha|id>] paths that accept [?format=png], [?max_px=], and
    [?download=1]. *)

val is_attachment_store_path : string -> bool
(** [true] strictly for [/api/v1/attachments/<non-empty-id>] store paths (with
    optional sub-routes or query string) that support document rendition routes
    ([/rendition], [/pages/<n>], [/rendition.pdf], [/text]). Returns [false]
    for [/api/v1/media/<token>] flat blob paths and external URLs. *)
val attachment_path : string -> string
val attachment_meta_path : string -> string

val canonical_attachment_base_path : string -> string
(** Normalize either a raw attachment ID ([att_...]) or a canonical attachment
    URL (with optional query string or sub-route such as [/pages/1], [/rendition],
    [/rendition.pdf], [/text], or [/meta]) to [/api/v1/attachments/<id>]. Other
    paths are returned with any query string stripped. *)

val attachment_rendition_path : string -> string
(** [GET /api/v1/attachments/<id>/rendition] path from an attachment ID or URL. *)

val attachment_page_path : ?max_px:int -> page:int -> string -> string
(** [GET /api/v1/attachments/<id>/pages/<page>] (with optional [?max_px=]) from
    an attachment ID or URL. [page] is clamped to at least [1]. *)

val attachment_rendition_pdf_path : ?download:bool -> string -> string
(** [GET /api/v1/attachments/<id>/rendition.pdf] (with optional [?download=1]). *)

val attachment_text_path : string -> string
(** [GET /api/v1/attachments/<id>/text] path from an attachment ID or URL. *)

val is_document_page_path : string -> bool
(** [true] for [/api/v1/attachments/<id>/pages/<n>] document page PNG paths. *)

val encode_filename_header : string -> string
(** Extract the basename, strip ASCII control characters (including CR/LF), and
    percent-encode bytes outside RFC 3986 unreserved characters so [X-Filename]
    is HTTP-header-safe and round-trips cleanly through server [Uri.pct_decode]. *)

val attachment_render_path :
  ?format:string -> ?max_px:int -> ?download:bool -> string -> string
(** Append query parameters ([format], [max_px], [download=1]) onto an
    attachment or media path ({!is_attachment_path}). Other paths are returned
    unchanged. *)

val is_raster_image_mime : string -> bool
(** [true] for [image/png], [image/jpeg], [image/webp], and [image/gif]. *)

val is_video_mime : string -> bool
(** [true] for [video/mp4], [video/webm], and [video/quicktime] (plus aliases). *)

val is_playable_media_mime : string -> bool
(** [true] for supported audio/MIDI or video MIME types playable via [/play]. *)

val normalize_mime : string -> string
(** Normalize common MIME aliases ([audio/x-midi]/[audio/mid] -> [audio/midi],
    [audio/x-wav]/[audio/wave] -> [audio/wav], [video/x-m4v] -> [video/mp4],
    [image/jpg] -> [image/jpeg], [audio/x-m4a] -> [audio/mp4], and HWP/HWPX
    aliases -> {!Document_format.wire_mime}). *)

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

val equal_document_format : document_format -> document_format -> bool

val document_format_of_mime : string -> document_format option
(** Resolve a normalized MIME type to its closed 9-format {!document_format},
    or [None] for non-document MIME types. *)

val is_document_mime : string -> bool
(** [true] iff {!document_format_of_mime} recognizes the MIME type as one of
    the 9 supported workspace document formats. *)

val format_token_of_document_format : document_format -> string
(** Canonical lowercase wire format token ([pdf], [hwp], [hwpx], [doc], [docx],
    [xls], [xlsx], [ppt], [pptx]) matching server [Document_renderer]. *)

val document_format_of_token : string -> document_format option
(** Inverse of {!format_token_of_document_format}; unknown tokens return [None]. *)

val document_format_badge : string -> string
(** Uppercase badge for a document MIME type (e.g. ["PDF"], ["DOCX"], ["HWPX"]),
    or ["DOC"] for a MIME type outside {!document_format}. *)

val max_non_video_upload_bytes : int
(** Default 20 MiB upload limit for images, audio, and documents. *)

val max_video_upload_bytes : int
(** Default 50 MiB upload limit for video attachments. *)

val max_upload_bytes_for_mime : string -> int
(** Return {!max_video_upload_bytes} for video MIME types and
    {!max_non_video_upload_bytes} otherwise. *)

val extension_of_mime : string -> string
(** Canonical file extension including leading dot (e.g. [".png"], [".jpg"]). *)

type sniff_result =
  | Sniff_ok of string
  | Sniff_encrypted of document_format option
  | Sniff_forbidden_markup
  | Sniff_unsupported

val sniff_attachment : ?filename:string -> string -> sniff_result
(** Content-based attachment detection: rejects forbidden web-active markup
    ([<svg>], [<html>], [<?xml>]), detects all 9 document formats and encrypted
    documents strictly from byte structure via {!Media_format.detect} (never
    falling back to filename extensions for documents or unrecognized ZIP/CFBF
    containers), then sniffs image/audio/video magic bytes with non-document
    extension fallback only when bytes carry no document container signature. *)

val sniff_mime : ?filename:string -> string -> string option
(** Convenience projection of {!sniff_attachment}: returns [Some mime] on
    [Sniff_ok mime] and [None] for encrypted, forbidden, or unsupported bytes. *)

val has_supported_media_extension : string -> bool
(** [true] for supported image, 9-format document ({!Document_format.all}),
    audio, and video file extensions (picker/paste candidate check only; format
    is always determined from bytes by {!sniff_attachment}). *)

val normalize_pasted_path : string -> string option
(** Pure normalization of a single bracketed-paste token into a local path:
    strips surrounding whitespace/quotes, unescapes shell/Finder backslash
    escapes (e.g. [\ ]), decodes [file://] URIs, and rejects multiline or
    non-path text. *)

val resolve_local_media_file : string -> string option
(** Return [Some path] when [normalize_pasted_path] resolves to an existing
    regular local file with a supported media extension (or sniffed media
    magic bytes). *)

val pasted_media_files : string -> string list
(** Every file a paste names. Each non-blank line is tried as one whole path,
    spaces included. When some line is not a file, the paste is cut at line
    breaks and at unescaped, unquoted spaces and tried word by word. Empty
    unless every piece resolves like {!resolve_local_media_file} does, so
    ordinary text is never taken for a list of files. *)

val decode_attachment_ref : Yojson.Safe.t -> (t, string) result
(** Decode a canonical server [AttachmentRef] JSON object. *)

val decode_upload_response : Yojson.Safe.t -> (t, string) result
(** Decode [POST /api/v1/attachments] [{ "ok": true, "data": <AttachmentRef> }]
    or a bare [AttachmentRef] object. *)

val encode_attachment_ref : t -> Yojson.Safe.t
(** Encode an [AttachmentRef] for [POST /api/v1/keepers/chat/stream]
    [attachments[]] without inline base64. *)

val encode_user_block : t -> Yojson.Safe.t
(** Encode [{ "type": "attachment", "attachment_id": id }] for [user_blocks[]]. *)

val format_bytes_short : int -> string
(** [""] for a non-positive count, else [B], [KB] or [MB]. *)

val format_chip : t -> string
(** Compact chip label for composer tray and metadata captions, e.g.
    ["[img: screenshot.png 1280x720]"] or ["[pdf: report.pdf 42 KB]"]. *)

val document_chip_label : string -> string
(** The chip label of a document with this MIME type: its format's extension
    without the dot ([pdf], [docx], [hwp]), or [file] for a type outside
    {!Document_format}. *)

(** {1 Document Rendition Wire Contract ([GET /api/v1/attachments/<id>/rendition])} *)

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

val equal_rendition_outcome : rendition_outcome -> rendition_outcome -> bool

val decode_rendition_outcome : Yojson.Safe.t -> (rendition_outcome, string) result
(** Strictly decode a server [Document_renderer.outcome_to_json] object. Rejects
    unknown status/format/kind tags, non-positive page counts, and empty page
    lists without silent defaults. *)

val decode_rendition_response : Yojson.Safe.t -> (rendition_outcome, string) result
(** Decode [GET /api/v1/attachments/<id>/rendition] [{ "ok": true, "data": <outcome> }]
    or a bare outcome JSON object via {!decode_rendition_outcome}. *)
