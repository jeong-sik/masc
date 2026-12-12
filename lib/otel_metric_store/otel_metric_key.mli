(** Stable metric key encoding for the in-memory OTel metric store. *)

type label = string * string

val metric_key : string -> label list -> string

(** Structured keys for in-memory tables. Names and labels compare by
    content, including label order and repetitions. The hash is internal
    and may change. Use {!metric_key} for the stable string encoding. *)
module Index : sig
  type t

  val make : string -> label list -> t

  include Hashtbl.SeededHashedType with type t := t
end
