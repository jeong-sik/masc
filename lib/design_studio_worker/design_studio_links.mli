(** A location supplied by the operator. Reading a link never visits it. Links
    belong to a numbered draft and are not part of its source or its release. *)
type t

val url : t Argument_shape.t
val text : t -> string

val of_design : Design_studio_store.db -> string -> ((int * t) list, string) result

type 'a result_of_change = Saved of 'a | No_draft | Changed

(** The old value and the new value are checked in the same transaction. An
    identical retry after a lost reply does not add another row. *)
val replace :
  Design_studio_store.t -> design:string -> draft:int -> previous:t option -> t option -> now:float ->
  (unit result_of_change, string) result

type sources = { view : t option; behavior : t option }
type snapshot = { revision : int; links : sources }

val sources : sources Argument_shape.t
val sources_json : snapshot -> Yojson.Safe.t
val of_element :
  Design_studio_store.db -> design:string -> draft:int -> mark:string -> (snapshot, string) result
val linked_marks : Design_studio_store.db -> design:string -> draft:int -> (string list, string) result
val replace_sources :
  Design_studio_store.t -> design:string -> draft:int -> mark:string -> revision:int -> sources ->
  now:float -> (snapshot result_of_change, string) result
(** The caller checks the mark against the measured path of this drawing.
    Both roles change together or neither does. Revision zero means the
    element has never had a link, even an explicit unlink has a revision. *)
