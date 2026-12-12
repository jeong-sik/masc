(** A page of the detailed HTTP Keeper roster. Positions count sorted names,
    including a name for which no detailed metadata row could be read. *)
type offset

val parse_offset :
  detailed:bool -> named:bool -> (string * string list) list ->
  (offset option, string) result
(** [None] selects the ordinary first page. An explicit offset is accepted
    only for a detailed, unnamed read. *)

type t =
  { names : string list
  ; total : int
  ; truncated : bool
  ; fields : (string * Yojson.Safe.t) list
  }

val select : offset:offset option -> limit:int -> string list -> t
(** The first page keeps its original shape when it fits. Continuations and
    truncated first pages carry a revision of the complete ordered census. *)

val bind_projection :
  instance:string -> admin:bool -> authz_head:int option ->
  (string * Yojson.Safe.t) list -> (string * Yojson.Safe.t) list
(** Bind the revision to the current observer and ownership projection after
    reading the shared row cache. [None] means no authorization ledger head
    was supplied. The revision describes membership, not mutable row data. *)
