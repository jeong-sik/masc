(** A location supplied by the operator. Reading a link never visits it. Links
    belong to a numbered draft and are not part of its source or its release. *)
type t

val url : t Argument_shape.t
val text : t -> string

val of_design : Design_studio_store.db -> string -> ((int * t) list, string) result

type result_of_change = Saved | No_draft | Changed

(** The old value and the new value are checked in the same transaction. An
    identical retry after a lost reply does not add another row. *)
val replace :
  Design_studio_store.t -> design:string -> draft:int -> previous:t option -> t option -> now:float ->
  (result_of_change, string) result
