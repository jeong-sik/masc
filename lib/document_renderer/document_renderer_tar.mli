(** Pure POSIX ustar tar reader and writer for the document renderer boundary.

    Enforces a strict host-side closed file policy: regular files only, flat
    single-segment filenames matching an explicit allowlist, valid header
    checksums, no duplicates, and a hard byte ceiling on both archive and
    extracted payloads. *)

type error =
  | Output_too_large of { bytes : int; limit : int }
  | Truncated_archive
  | Invalid_header of string
  | Bad_checksum of { name : string }
  | Unsupported_entry_type of { name : string; typeflag : char }
  | Invalid_path of string
  | Duplicate_entry of string
  | Disallowed_entry of string

val error_to_string : error -> string

val extract_closed :
  allowed:(string -> bool) ->
  max_bytes:int ->
  string ->
  ((string * string) list, error) result
(** Parse a POSIX ustar tar archive whose total length and extracted contents
    do not exceed [max_bytes]. Every entry must be a regular file whose name
    is a single safe filename accepted by [allowed]. *)

val create_tar : (string * string) list -> (string, string) result
(** Encode [(name, payload)] pairs as a POSIX ustar tar archive. Each [name]
    must be a non-empty single-segment ASCII filename of at most 100 bytes. *)

val create_export_tar : (string * string) list -> (string, string) result
(** Encode [(name, payload)] pairs for an export worker stdin archive. Each
    [name] must be either a flat safe ASCII filename ([document.md],
    [tables.json], [hwpx.json]) or a single-level [media/<safe_name>] path of
    at most 100 bytes, with no duplicate entries. *)
