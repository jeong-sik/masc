(** What a declared inbound webhook asks of a delivery's payload before
    Patchbay hears it.

    {v deliver_when = { "/action" = "submitted", "/review/state" = "changes_requested" } v}

    Each key is a JSON Pointer (RFC 6901) into the decoded payload and each
    value the exact string found there. All of them must hold. The operator
    writes both sides in the declaration; masc knows no sender's field names. *)
type t

val always : t
(** The connection that declares no condition: every delivery passes. *)

val is_always : t -> bool

val pointers : t -> Json_pointer.t list
(** Every place the condition reads. *)

val parse : Yojson.Safe.t -> (t, string) result
(** A nonempty object of JSON Pointers to strings. A malformed pointer, a
    repeated one, or a value that is not a string is an error. *)

val to_json : t -> Yojson.Safe.t
(** The object {!parse} reads, in declaration order. *)

val holds : t -> Yojson.Safe.t -> bool
(** A pointer that names nothing in the payload, or a value that is not a
    string, does not hold. *)
