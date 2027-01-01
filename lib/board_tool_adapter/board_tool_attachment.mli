(** Typed input and stored wire format for Board post attachments.

    The post handler is the only writer of [meta.attachments]. The HTTP
    route and the MCP tool both enter through that handler. *)

type kind = Image | Video | Youtube | External_link | File | Audio | Score | Midi

type source =
  | Https_url of string
  | Artifact_sha256 of Agent_core_sha256.t

val max_name_bytes : int
(** The longest [name] an entry may carry, in bytes: a file name's length. *)

type unresolved = { kind : kind; source : source; name : string option }
(** [name] is the file's name, optional: non-empty valid UTF-8, on one line
    (no control characters), no path separator, not [.] or [..], at most
    {!max_name_bytes}. A reader prints it and the dashboard saves the
    download under it. [None] means none was given; readers fall back to the
    kind and the url or shortened sha256. *)

type t =
  | Url of { kind : kind; url : string; name : string option }
  | Artifact of
      { kind : kind
      ; reference : Tool_output.artifact_ref
      ; name : string option
      }

type error =
  | Raw_meta_attachments
  | Attachments_not_array
  | Duplicate_attachments
  | Entry_not_object of int
  | Invalid_entry_fields of int
  | Invalid_kind of int
  | Invalid_name of int
  | Invalid_url of int
  | Invalid_sha256 of int * Agent_core_sha256.hex_error
  | Missing_artifact of int * Agent_core_sha256.t
  | Artifact_read_failed of int * string
  | Youtube_requires_url of int
  | Artifact_too_large of { index : int; bytes : int; maximum : int }

val error_to_string : error -> string
val parse_args : Yojson.Safe.t -> (unresolved list, error) result
(** Rejects a raw [meta.attachments] slot even when [attachments] is absent.
    Each new entry has exactly [kind], one of [url] or [sha256], and an
    optional [name]; any other field is refused. A [youtube] entry
    must use [url]: a stored artifact is not a YouTube video.

    [kind] is how the reader shows the entry. For an artifact, the dashboard
    loads the bytes on request and then shows [image] as an image and [video]
    as a video (the element sniffs the format, since no media type is stored
    per hash); [external_link] stays a download. [file], [audio], [score] and
    [midi] carry no per-kind server behaviour: they are stored and served like
    any artifact. On a single-user installation the dashboard Board screen
    plays [audio] and [midi] of a post; a multi-account one shows them without a
    player. It does not draw [file] or [score]. *)

val resolve :
  base_path:string ->
  max_artifact_bytes:int ->
  unresolved list ->
  (t list, error) result
(** Verifies artifact bytes in the existing Tool_blob_store before a post is
    written, reading at most [max_artifact_bytes] per artifact. Production
    passes {!Tool_blob_store.max_served_bytes}: the dashboard reads an
    attachment only through the HTTP artifact routes, so a larger artifact is
    refused with [Artifact_too_large] rather than stored as a card that never
    opens. Everything accepted is read whole and digest-checked, so a
    canonical result manifest is recognised exactly and keeps its MIME, and
    blob maintenance follows its child references. Blocking blob reads run in
    an Eio system thread. *)

val to_json : t -> Yojson.Safe.t
(** An artifact uses the canonical [_blob] wrapper so durable maintenance
    recognizes its reference. *)

val of_post_meta : Yojson.Safe.t option -> t list
(** The entries a post stores under [meta.attachments], in order. An entry
    {!to_json} did not write is left out. No blob is read. *)

val for_evidence : Yojson.Safe.t option -> t list option
(** Only a complete, unambiguous list can establish that no source
    overlaps another post. A missing list is empty. No blob is read. *)

val post_attachment_lines : Yojson.Safe.t option -> string list
(** One descriptive line for each entry of {!of_post_meta}. Artifact lines
    expose the content address and size without rendering a structured blob
    marker. *)

val promote_uploads :
  reader:Masc_board_handlers.Board_access.reader ->
  base_path:string ->
  string list ->
  (string list, string) result
(** Keeps the stored files a post or a comment names for as long as it names
    them, and gives their ids once each, in order. The id of a file is not a
    permission to show it to everyone: [reader] must be able to read each, and
    all are checked before the first one is kept. *)
