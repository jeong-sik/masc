(** Names of the model settings that differ only in upper and lower case.

    MASC tells names apart as they are written, so ["Main"] and ["main"] are two
    orders, and a model spelled two ways is two models. A person reads each pair
    as one. A save adds no such name. A file that has both goes on as it is. *)

(** What the name is of. *)
type named =
  | Order
  | Account
  | Model of Runtime_service.t  (** A model is named within its service. *)

type t =
  { named : named
  ; name : string
  ; known : string
    (** The name the file had before, or the earlier one when both are new. *)
  }

val added :
  on_disk:(unit -> Runtime_schema.config option) -> Runtime_schema.config -> t list
(** The names the settings have and the file on disk does not, each of which
    differs only in case from another name of the same kind. [on_disk] is read
    only when the settings hold two such names, and is [None] for a file nobody
    can read. *)

val to_string : t -> string

val equal_but_for_case : string -> string -> bool
