(** In-memory backend implementation used by tests and local ephemeral state. *)

type t

val create : unit -> t
val get : t -> string -> string Backend_types.result
val set : t -> string -> string -> unit Backend_types.result
val exists : t -> string -> bool
val delete : t -> string -> unit Backend_types.result

val delete_if_value : t -> string -> expected:string -> bool
(** Compare and remove under the same lock. A missing or changed value is retained. *)

val list_keys : t -> prefix:string -> string list Backend_types.result
val clear : t -> unit
val get_or_create : base_path:string -> t
