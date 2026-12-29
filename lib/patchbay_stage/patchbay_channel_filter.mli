(** A channel selection on the wire and in a patch. Only [channel:any]
    includes every channel. Empty or malformed selections are errors. *)

type t = string Connector_laws.channel_choice

val name : string
val of_value : string -> (t, string) result
(** Read the part after [channel:] in a filter that has been split already. *)

val of_string : string -> (t, string) result
(** Validate a new selection, including the account ID limit. *)

val within_id_limit : t -> bool
val to_string : t -> string
