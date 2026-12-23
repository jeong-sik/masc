(** The plain-text formats a workspace attachment may hold.

    A text file has no signature. The attachment store takes bytes as text
    only when no binary or container signature names them, the body passes
    {!body_fault}, and the declared MIME is one {!of_mime} names, absent, or
    [application/octet-stream]. *)

type t =
  | Plain
  | Csv
  | Tsv
  | Markdown
  | Json
  | Yaml
  | Toml

val all : t list

val wire_mime : t -> string
(** The MIME type the store keeps and the reader is selected by. *)

val of_mime : string -> t option
(** The closed set of declared MIME types taken as text, after the caller
    has trimmed, lowercased and dropped parameters. It holds the
    {!wire_mime} values, [application/yaml] (RFC 9512) and named
    source-code types, which arrive as [Plain]: the file name keeps the
    language. There is no [text/*] wildcard; anything else is [None]. *)

val extension : t -> string
(** The file extension with its leading dot, for a fallback file name. *)

val of_extension : string -> t option
(** The format a lowercase file extension names, leading dot included.
    Source-code extensions are [None]. *)

type body_fault =
  | Not_utf8
  | Control_byte of { offset : int }
      (** A NUL or another C0 control byte, or DEL. Tab, line feed,
          carriage return and form feed are text. *)

val body_fault : string -> body_fault option
(** [None] when the whole body is valid UTF-8 without binary control
    bytes. A leading UTF-8 byte order mark is valid UTF-8 and passes. *)

val strip_utf8_bom : string -> string
(** The body without one leading UTF-8 byte order mark. *)
