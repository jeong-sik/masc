(** A JSON Pointer (RFC 6901): the place of one value in a JSON document, such
    as [/review/state] or [/items/0/id]. *)
type t

val parse : string -> (t, string) result
(** The pointer that the text writes. The text must start with [/], so the
    empty pointer, which is the whole document, is an error. So is a [~] that
    is neither [~0] nor [~1]. The error names the text. *)

val to_string : t -> string
(** The text {!parse} read. *)

val equal : t -> t -> bool
val compare : t -> t -> int
(** By text. One place has one spelling, so two texts are two places. *)

val find : t -> Yojson.Safe.t -> Yojson.Safe.t option
(** The value there, or [None] when the document holds nothing there. *)
