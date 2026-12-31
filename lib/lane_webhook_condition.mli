(** What a declared inbound webhook asks of a delivery's payload before
    Patchbay hears it.

    {v deliver_when = { "/status" = "paid", "/amount" = { gte = 50000 } } v}

    Each key is a JSON Pointer (RFC 6901) into the decoded payload and each
    value an exact string, one of several strings, an exact boolean or an
    integer comparison. All fields must match. The declaration supplies the
    pointers and values. *)
type t

val always : t
(** The connection that declares no condition: every delivery passes. *)

val is_always : t -> bool

val pointers : t -> Json_pointer.t list
(** Every place the condition reads. *)

val allowed_strings : t -> string -> string list
(** The finite set allowed by the condition on this pointer. Empty if
    the pointer is absent or the condition does not constrain strings. *)

val parse : Yojson.Safe.t -> (t, string) result
(** A nonempty object with distinct pointers. A nonempty list of distinct
    strings matches a single string equal to any member. A boolean matches
    only a boolean. [gt], [gte], [lt], [lte] take a JSON safe integer. *)

val fields :
  exact:(string -> 'a) -> one_of:(string list -> 'a) -> boolean:(bool -> 'a) ->
  integer:(string -> int -> 'a) -> t -> (string * 'a) list
(** Encode each validated field for JSON or the TOML declaration editor.
    [integer] receives the operator name and its threshold. *)

val to_json : t -> Yojson.Safe.t
(** The object {!parse} reads, in declaration order. *)

val holds : t -> Yojson.Safe.t -> bool
(** A missing value or a value of a different type does not match.
    Only JSON integers participate in comparisons. *)
