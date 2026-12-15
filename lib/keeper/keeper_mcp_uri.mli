(** Syntax only. Neither operation opens a resource or looks up a host. *)

val valid : string -> bool
(** An absolute form value without embedded credentials. *)

val server_origin : string -> string option
(** The HTTP(S) origin of the requesting server, without path, query
    or fragment. Reject ambiguous authority instead of repairing it. *)
