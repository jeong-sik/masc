(** A page of the detailed HTTP Keeper roster. Positions count sorted names,
    including a name for which no detailed metadata row could be read. *)
type offset

val parse_offset :
  detailed:bool -> named:bool -> (string * string list) list ->
  (offset option, string) result
(** [None] selects the ordinary first page. An explicit offset is accepted
    only for a detailed, unnamed read. *)

(** Where a continuation or truncated first page sits in the complete
    ordered census. [roster_revision] digests that census. *)
type window =
  { offset : int
  ; roster_revision : string
  ; next_offset : int option  (** [None] on the last page. *)
  }

type t =
  { names : Keeper_id.Keeper_name.t list
  ; total : int
  ; truncated : bool
  ; window : window option
  }

val select : offset:offset option -> limit:int -> Keeper_id.Keeper_name.t list -> t
(** The first page keeps its original shape when it fits. Continuations and
    truncated first pages carry a revision of the complete ordered census. *)

val window_fields : window -> (string * Yojson.Safe.t) list
(** [offset], [roster_revision], then [next_offset] when there is one. *)

val scoped_revision :
  instance:string -> admin:bool -> authz_head:int option -> string -> string
(** The census revision bound to one observer and ownership projection. *)

val bind_projection :
  instance:string -> admin:bool -> authz_head:int option ->
  (string * Yojson.Safe.t) list -> (string * Yojson.Safe.t) list
(** Bind the revision to the current observer and ownership projection after
    reading the shared row cache. [None] means no authorization ledger head
    was supplied. The revision describes membership, not mutable row data. *)
