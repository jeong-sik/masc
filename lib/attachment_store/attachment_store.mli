(** Unified content-addressed attachment store for MASC media.

    Layout under [<masc_dir>/attachments/]:
    - [blobs/<aa>/<64hex>]: raw binary bytes (atomic strict write; never base64,
      never text-redacted)
    - [meta/<aa>/<64hex>.json]: immutable verified metadata sidecar written
      atomically before {!put} returns
    - [ephemeral/<keeper>/<64hex>]: LRU-bounded ephemeral frame pins for
      short-lived tool captures
    - [thumbs/<aa>/<64hex>_<variant>.<ext>]: cached downscaled or PNG-transcoded
      image derivatives for [?max_px=] and [?format=png]
    - [renditions/<aa>/<64hex>/<renderer_key>/]: cached document renditions
      (page PNGs, rendered PDF, extracted text) keyed by source digest and
      renderer revision *)

val dirname : string
(** Directory name directly below [<base>/.masc]: ["attachments"]. *)

val renditions_dirname : string
(** Subdirectory below [<base>/.masc/attachments/] holding derived document
    renditions: ["renditions"]. *)

val id_prefix : string
(** Canonical attachment identifier prefix: ["att_"]. *)

val url_prefix : string
(** Canonical HTTP fetch URL prefix: ["/api/v1/attachments/"]. *)

val default_max_bytes : int
(** Default maximum non-video attachment size in bytes (20 MiB). *)

val max_bytes : unit -> int
(** Effective maximum non-video attachment size in bytes, reading
    [Env_config_runtime.Attachments.max_bytes] (TOML [attachments.max_bytes]
    with shipped default {!default_max_bytes}). *)

val default_max_video_bytes : int
(** Default maximum video attachment size in bytes (50 MiB). *)

val max_video_bytes : unit -> int
(** Effective maximum video attachment size in bytes, reading
    [Env_config_runtime.Attachments.max_video_bytes] (TOML
    [attachments.max_video_bytes] with shipped default
    {!default_max_video_bytes}). *)

val default_ephemeral_max_entries : int
(** Default maximum ephemeral pins retained per keeper (500). *)

val default_ephemeral_max_bytes : int
(** Default maximum total ephemeral bytes retained per keeper (20 MiB). *)

val thumb_px_buckets : int list
(** Fixed quantized pixel buckets for [?max_px=] ([160; 320; 640; 1280]).
    Requested [max_px] values snap upward to the nearest bucket and cap at
    [max_thumb_px] to bound [thumbs/] disk usage. *)

val max_thumb_px : int
(** Largest quantized pixel bucket for [?max_px=] (1280). *)

val quantize_thumb_px : int -> int
(** Snap a positive requested [max_px] upward into {!thumb_px_buckets},
    capped at {!max_thumb_px}. *)

type origin =
  | User_upload
  | Tool_capture
  | Model_generated
  | Connector_inbound

val origin_to_string : origin -> string
val origin_of_string : string -> origin option

type retention =
  | Durable
  | Ephemeral of { keeper : string }

val retention_to_wire_string : retention -> string

type media_kind =
  | Image
  | Audio
  | Video
  | Document

val media_kind_to_string : media_kind -> string
val media_kind_of_string : string -> media_kind option

type supported_mime =
  | Image_png
  | Image_jpeg
  | Image_webp
  | Image_gif
  | Document of Document_format.t
  | Text of Text_format.t
      (** UTF-8 text no signature names. Its {!media_kind} is [Document]. *)
  | Audio_mpeg
  | Audio_wav
  | Audio_ogg
  | Audio_midi
  | Audio_mp4
  | Audio_webm
  | Video_mp4
  | Video_webm
  | Video_quicktime

val mime_to_string : supported_mime -> string

val normalize_mime_header : string -> string
(** The media type without parameters, trimmed and lowercased. *)

val mime_of_string : string -> supported_mime option
(** The inverse of {!mime_to_string}, after trimming, lowercasing and dropping
    parameters. It also reads the aliases clients send ([image/jpg],
    [audio/mp3], ...). *)

val media_kind_of_mime : supported_mime -> media_kind
val extension_of_mime : supported_mime -> string

val sniff_mime : string -> supported_mime option
(** The supported format the bytes hold: images, audio and video by their
    signature, documents by their structure ({!Media_format.detect}). An
    encrypted document is [None]; {!put} reports it as {!Encrypted_document}. *)

val detect_image_dimensions : string -> (int * int) option
(** Extract positive [(width, height)] from PNG, JPEG, GIF, or WebP headers. *)

type content =
  | Known of supported_mime
  | Opaque_binary
      (** Bytes that only {!put_opaque} keeps: a format outside
          {!supported_mime}, or one that their declaration contradicts. *)

val mime_type_of_content : content -> string
(** {!mime_to_string}, or [application/octet-stream] for an opaque binary. *)

val content_of_mime_type : string -> content option
(** The inverse of {!mime_type_of_content}. [None] for every other text,
    client aliases and parameters included. *)

val media_kind_of_content : content -> media_kind
(** {!media_kind_of_mime}, or [Document] for an opaque binary. *)

type meta =
  { id : string
  ; sha256 : Agent_core_sha256.t
  ; content : content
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
  | Stored_format_conflict
      (** Incompatible metadata on identical bytes. A connector cannot replace or promote it. *)
  | Forbidden_mime of string
  | Mime_mismatch of
      { declared : string
      ; sniffed : string
      }
  | Encrypted_document of Document_format.t option
      (** A document whose body is encrypted: a password, or for HWP also
          DRM or a certificate. [None] for encrypted Office Open XML, whose
          inner format is unknown without the password. *)
  | Invalid_keeper_name of string
  | Store_io_failed of string

val put_error_to_string : put_error -> string

type get_error =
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

val get_error_to_string : get_error -> string

type derivative_error =
  | Not_an_image of string
  | Invalid_max_px of int
  | Transform_failed of string

val derivative_error_to_string : derivative_error -> string

type target_format =
  | Native_format
  | Force_png

type t

val create : base_path:string -> t
(** Create a handle scoped to [<base_path>/.masc/attachments/]. Does not touch
    the filesystem until an operation runs. *)

val root_dir : t -> string
val base_path : t -> string

val id_of_sha256 : Agent_core_sha256.t -> string
(** The attachment id ["att_<64hex>"] of these bytes. *)

val parse_id : string -> (Agent_core_sha256.t, string) result
(** The digest that ["att_<64hex>"] names. *)

val parse_id_or_sha256 : string -> (Agent_core_sha256.t, string) result
(** The digest that ["att_<64hex>"] or bare ["<64hex>"] names. *)

val url_of_id : string -> string
(** Canonical HTTP URL ["/api/v1/attachments/<id>"]. *)

val sanitize_filename : string -> string option
(** Strip path separators, quotes, control characters, and cap length. *)

val meta_to_wire_json : meta -> Yojson.Safe.t
(** Canonical frozen wire JSON representation with exact keys:
    [id], [attachment_id], [sha256], [url], [mime_type], [kind], [bytes],
    [width], [height], [filename], [origin], [created_at_unix], [retention]. *)

val served_content_type : meta -> string
(** The [Content-Type] an HTTP response gives the raw bytes:
    [application/octet-stream] for an opaque binary, [text/plain;
    charset=utf-8] for {!Text}, which is never served as markup or script,
    and the stored MIME type otherwise. *)

val is_opaque_binary : meta -> bool
(** [true] iff [meta] is an internal opaque binary persisted via {!put_opaque}
    ([content = Opaque_binary]). HTTP responses MUST serve opaque
    binaries strictly with [Content-Type: application/octet-stream],
    [Content-Disposition: attachment], [X-Content-Type-Options: nosniff], and
    sandbox CSP — never inline. *)

val put :
  ?max_bytes:int ->
  ?format_limit:(supported_mime -> int option) ->
  ?ephemeral_max_entries:int ->
  ?ephemeral_max_bytes:int ->
  ?now:float ->
  ?declared_mime:string ->
  ?filename:string ->
  origin:origin ->
  created_by:string ->
  retention:retention ->
  t ->
  bytes:string ->
  (meta, put_error) result
(** Verify, deduplicate, and atomically persist raw attachment bytes + metadata.
    [format_limit] can tighten the byte ceiling for the verified format,
    or return [None] to reject it. It is a pure function called on the
    storage worker before writing bytes or promoting any existing capture.
    Never stores base64 or runs text redaction on binary payloads.
    Bytes no signature names are kept as {!Text} only when they are UTF-8
    without binary control bytes, do not open with HTML or SVG markup, and
    the declared MIME is absent, [application/octet-stream], or one
    {!Text_format.of_mime} names; otherwise they are refused.
    Re-uploading existing bytes with [Durable] promotes an [Ephemeral] record to
    [Durable]; an existing [Durable] record is never downgraded. *)

val put_opaque :
  ?max_bytes:int ->
  ?ephemeral_max_entries:int ->
  ?ephemeral_max_bytes:int ->
  ?now:float ->
  ?declared_mime:string ->
  ?filename:string ->
  origin:origin ->
  created_by:string ->
  retention:retention ->
  t ->
  bytes:string ->
  (meta, put_error) result
(** Persist internal generated/captured binary media (e.g. FLAC/AAC/PCM/video)
    whose format is outside {!supported_mime} as downloadable
    [application/octet-stream] evidence ({!Opaque_binary}).
    Strictly rejects [origin = User_upload] and active HTML/SVG/JS payloads.
    Public HTTP uploads MUST call {!put}, never {!put_opaque}. *)

val get_meta_by_sha256 : t -> sha256:Agent_core_sha256.t -> (meta option, get_error) result
(** Read the verified metadata sidecar of the attachment with this digest. *)

type range_chunk =
  { chunk_data : string
  ; next_chunk : (unit -> (range_chunk, get_error) result) option
  }

val get_byte_range_chunks :
  t -> sha256:Agent_core_sha256.t -> start:int -> length:int -> chunk_bytes:int ->
  (range_chunk option, get_error) result
(** The first part of a validated range, or [None] for a missing attachment.
    Each call to [next_chunk] reads at most [chunk_bytes] from the same
    file snapshot. Dropping the continuation leaves no open descriptor.
    A changed or missing file after the first read is an error. *)

val get_byte_range :
  t -> sha256:Agent_core_sha256.t -> start:int -> length:int -> (string option, get_error) result
(** Read only the requested byte slice [[start, start + length)] of the
    attachment with this digest after verifying metadata, regular-file
    ownership, and exact blob size. For streamed output use
    {!get_byte_range_chunks}. *)

val get_bytes_by_sha256 : t -> sha256:Agent_core_sha256.t -> (string option, get_error) result
(** Read the raw bytes with this digest (for [History.Stored] and
    [/api/v1/media/<sha256>] lookups) with ownership and integrity checks. *)

type blocking_runner = { run_blocking : 'a. (unit -> 'a) -> 'a }
(** Optional offload wrapper for blocking filesystem I/O in
    {!get_image_derivative} (e.g. [Systhread_host.run]), while keeping
    [Process_eio] subprocess execution directly on the caller's Eio fiber. *)

val private_png_thumbnail :
  ?blocking:blocking_runner -> max_px:int -> bytes:string -> unit ->
  (string, derivative_error) result
(** Decode a private raster to a bounded PNG. No attachment, thumbnail cache
    entry, or public media identifier is created. *)

val get_image_derivative :
  ?blocking:blocking_runner ->
  ?max_px:int ->
  target_format:target_format ->
  t ->
  meta:meta ->
  raw_bytes:string ->
  (string * string, derivative_error) result
(** Produce or retrieve a cached image derivative [(out_mime, out_bytes)] under
    [thumbs/<aa>/] for [?max_px=] (quantized via {!quantize_thumb_px})
    and/or [?format=png]. On [Video] attachments with [Force_png], delegates to
    {!get_video_poster}. Rejects non-image/non-video attachments with
    {!Not_an_image}.

    A new Linux server often has none of the programs that scale pictures
    (sips, or ImageMagick's [magick] and [convert]). There a picture that
    already has the asked format comes back as it is, larger than [max_px], and
    is not cached. One that would need another format, and one that an
    installed program could not make, is {!Transform_failed}. *)

val get_video_poster :
  ?blocking:blocking_runner ->
  ?max_px:int ->
  t ->
  meta:meta ->
  raw_bytes:string ->
  (string * string, derivative_error) result
(** Extract and cache a single PNG poster keyframe for a [Video] attachment via
    [ffmpeg] under [thumbs/<aa>/<sha>_poster_<px>.png] (default [px = 640],
    quantized via {!quantize_thumb_px}). Subprocess execution runs directly on
    the caller's Eio fiber (never inside [blocking]), while temp file and cache
    I/O run through [blocking]. Rejects non-video attachments with
    {!Not_an_image}. *)

val resize_png_to_cache_path :
  ?blocking:blocking_runner ->
  max_px:int ->
  t ->
  cache_path:string ->
  png_bytes:string ->
  (string, derivative_error) result
(** Downscale a verified PNG to at most [quantize_thumb_px max_px] on its long
    edge and cache the resized PNG atomically at caller-owned [cache_path]
    (for example inside [<renditions>/<aa>/<source_sha256>/<renderer_key>/]).
    Returns [png_bytes] unchanged without writing [cache_path] when its
    dimensions are already within the quantized bound, and when no program
    that scales pictures is installed ({!get_image_derivative}). *)

type promote_error =
  | Not_readable of Agent_core_sha256.t
      (** No attachment has this digest, or it is an [Ephemeral] one that no
          reader holds. No attachment was changed. *)
  | Promote_failed of
      { sha256 : Agent_core_sha256.t
      ; error : get_error
      }
      (** The store could not be read or written at this attachment. One before
          it may be [Durable] already; asking again is safe. *)

val promote_to_durable :
  t ->
  readers:string list ->
  Agent_core_sha256.t list ->
  (unit, promote_error) result
(** Make these attachments [Durable], for a caller who goes by the names
    [readers]. A [Durable] attachment is open to every member, so its digest is
    not enough: each must be {!readable_by} [readers]. All are checked before
    the first one changes. *)

val check_ephemeral_pin :
  t -> keeper:string -> sha256:Agent_core_sha256.t -> (bool, string) result
(** Whether [keeper] currently holds an owned regular ephemeral pin for
    [sha256] under [ephemeral/<keeper>/<sha256>]: [Ok true] when the pin file is
    present, [Ok false] when it is absent, [Error _] when the check itself
    failed, so callers can tell "no pin" from "cannot tell". *)

val evicted_marker_exists : t -> sha256:Agent_core_sha256.t -> bool
(** Whether an ephemeral LRU eviction marker survives for [sha256]. The prune
    writes the marker after deleting an evicted
    attachment's pin, metadata and bytes, so [true] names eviction; a purge
    via {!delete_unreferenced} removes the marker with everything else. *)

val readable_by : t -> readers:string list -> meta -> (bool, get_error) result
(** Whether a caller who goes by the names [readers] may read the attachment of
    [meta]: a [Durable] one is open to every caller the door lets ask, an
    [Ephemeral] one to a reader that holds a pin on it. [Error _] when a pin
    cannot be read and no other reader holds one. *)

val can_keeper_read :
  t -> keeper:string -> sha256:Agent_core_sha256.t -> (bool, get_error) result
(** [Ok true] iff the attachment exists and is either [Durable] or currently
    pinned as ephemeral by [keeper] (even if another keeper originally wrote
    the shared blob and later evicted its own pin). [Ok false] when absent
    or ephemeral without a pin owned by [keeper]. [Error _] when the metadata
    or the pin could not be read. *)

val list_ephemeral : t -> keeper:string -> (meta list, string) result
(** List currently pinned ephemeral attachments for [keeper], newest first. *)

val list_all_ephemeral_pins : t -> (Set.Make(Agent_core_sha256).t, string) result
(** Union of all digests currently pinned under [ephemeral/*/].
    Returns [Ok empty] only when [ephemeral/] does not exist ([ENOENT]).
    Fails closed with [Error _] on any directory or stat read failure. *)

val list_all_blobs : t -> (Agent_core_sha256.t list, string) result
(** List the digests of all blobs present under [blobs/00..ff].
    Fails closed with [Error _] on any directory or stat read failure. *)

val blob_last_modified_at : t -> sha256:Agent_core_sha256.t -> (float option, string) result
(** Latest filesystem mtime across the regular blob and metadata sidecar files
    ([Ok None] when both are absent; [Error _] on a non-regular entry or stat
    failure). Used by GC grace-period gating. *)

val delete_unreferenced : t -> sha256:Agent_core_sha256.t -> (bool, string) result
(** Delete the blob, metadata sidecar, cached thumbnails, and derived document
    renditions for [sha256]. Callers pass only digests a reachability scan found
    unreferenced; this function does not check references itself. [Ok true] when
    a blob or sidecar existed, [Ok false] when neither did. *)

val renditions_dir : t -> sha256:Agent_core_sha256.t -> string
(** Directory [<root>/renditions/<aa>/<sha256>] of a source document. Does not
    touch the filesystem. *)

val prune_stale_renditions
  :  t
  -> current_renderer_key:Agent_core_sha256.t
  -> (int, string) result
(** Remove cached document rendition subdirectories whose [<renderer_key>]
    differs from [current_renderer_key], leaving current renditions intact.
    Never removes renditions based on wall-clock age. Returns the number of
    removed renderer directories. *)

val evicted_marker_retention_seconds : float
(** Age after which an eviction marker stops being kept. The sweep
    {!prune_evicted_markers} removes markers older than this window; until then
    {!evicted_marker_exists} keeps naming the eviction. *)

val prune_evicted_markers : ?retention_seconds:float -> t -> now:float -> (int, string) result
(** Remove eviction markers under [meta/<shard>/] whose mtime is older than
    [now -. retention_seconds] (default {!evicted_marker_retention_seconds}).
    Markers inside the window, and every non-marker file, are left intact.
    Fails closed on a directory read, stat, or unlink error (a marker that
    vanished before the unlink is not an error): the first such failure stops
    the rest of that shard, and of the whole sweep, and returns [Error].
    Returns the number of removed marker files. *)

val sha256_of_reference : string -> Agent_core_sha256.t option
(** The attachment a reference names by its id, or by its relative
    {!url_prefix} route with an optional query. Anything else names none; an
    id is never searched for inside longer text. *)

val referenced_sha256_of_json_text : string -> Set.Make(Agent_core_sha256).t
(** The digests that canonical [att_<64hex>] identifiers name in arbitrary
    JSON/JSONL text. *)
