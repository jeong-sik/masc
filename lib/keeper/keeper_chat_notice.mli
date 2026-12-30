(** Closed public projection of terminal request failures. No diagnostic,
    provider label, path, exception, account or tool argument is retained. *)
type t = Connector_laws.issue

val unspecified : t
val interrupted : t
val uncertain : t
val of_request : ?effect_attempted:bool -> Keeper_request_failure.t -> t
(** Evidence of an existing or possible effect takes precedence over the
    underlying error, including through nested provider fences. When a
    successful run produced no reply, [effect_attempted] distinguishes an
    observed attempt from a turn that simply had nothing to say. *)

val message : t -> string
val to_wire : t -> string
val of_wire : string -> t option
(** Stable journal tags. A journal without a tag predates classification. *)
