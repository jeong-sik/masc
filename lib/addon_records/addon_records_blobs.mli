(** Bodies the log names by digest: the package's exact requests and the
    reads it kept. Each is written whole before the event that names it, at
    [<directory>/<digest>.json], as Python's [json.dumps] with sorted keys
    and its default separators. *)

type t

type error = [ Addon_records_errors.log_error | Addon_records_errors.io_error ]

val create : string -> t
(** The bodies in this folder. Nothing is created until a write. *)

val directory : t -> string

val path : t -> string -> (string, [> Addon_records_errors.log_error ]) result
(** The file of a digest. A digest that is empty or holds anything but
    lowercase hex is refused as ["'<digest>' is not a digest"]. *)

val write : ?writes:Addon_records_writes.t -> t -> string -> Yojson.Safe.t -> (unit, [> error ]) result
(** Keeps the body under the digest. Reuses an existing file only when
    it decodes to the same canonical value. A different body is an error
    and is left intact. A recovered entry must still sync before the log
    may refer to it. A new body is written to [<digest>.tmp], synced, renamed into place,
    and the folder synced. A value the JSON writer refuses is a
    [`Log_error]. The digest is the caller's: it is not checked against
    the body. *)

type encoded

val load : t -> string -> (encoded, [> error ]) result
(** The bytes currently kept at this key, before JSON decoding. *)

val decode : encoded -> (Yojson.Safe.t, [> error ]) result
(** Decode those same bytes, reporting errors against their recorded key. *)

val verify : encoded -> Yojson.Safe.t -> (unit, [> error ]) result
(** Check the canonical digest of a decoded body against its recorded key.
    Use for content-addressed entries. *)

val fingerprint : encoded -> string
(** A fingerprint of the exact bytes loaded, for local derived values.
    The log key names the canonical JSON and can survive a file change. *)

val read : t -> string -> (Yojson.Safe.t, [> error ]) result
(** The body of a digest. Refused: a digest the log names that is not
    kept, and a file that is not UTF-8 JSON. *)

val peek_request : ?limit:int -> t -> string -> (Yojson.Safe.t option, [> error ]) result
(** The [request] of a kept read, from the first [limit] bytes (default
    8192) of its file alone, or [None] when they do not hold the whole
    request or it is not an object. A body is written with sorted keys and
    its request comes before its result, so looking at a request's kind
    does not read the whole body. A digest that is not kept is refused as
    {!read} refuses it. *)
