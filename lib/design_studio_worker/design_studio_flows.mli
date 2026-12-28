(** A flow belongs to a numbered draft. Its steps and their comments stay
    together in one immutable revision. The public release never includes them. *)

module Store = Design_studio_store

type t
type save = { previous : int; flow : t }
val fields : save Argument_shape.fields
val name : string Argument_shape.t

type outcome =
  | Saved of int
  | Changed of int
  | No_frame of int
  | Denied
  | Too_large

val save :
  Store.t -> drawings:Design_studio_drawings.t -> keeper:string option -> now:float -> fits:(Yojson.Safe.t -> bool) ->
  save -> (outcome, string) result
(** [None] is the operator. Check access and every visited frame in the write transaction.
    [fits] checks the actual read response before committing a revision. *)

val index :
  Store.db -> design:string -> draft:int -> before:int option -> at_once:int ->
  fits:(Yojson.Safe.t -> bool) -> (Yojson.Safe.t, string) result
(** Newest first. [before] is an exclusive cursor, so appending a revision
    between pages neither duplicates a row nor skips an older revision. *)

val revision :
  Store.db -> design:string -> draft:int -> name:string -> int -> (Yojson.Safe.t option, string) result

val for_keeper :
  Store.db -> keeper:string -> design:string -> draft:int -> (string option, string) result
(** Oldest first so reading on by byte offset survives a concurrent append.
    [None] when the caller may not enter the design. *)
