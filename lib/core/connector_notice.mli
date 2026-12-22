(** Stable public tags and messages shared by the operation store and the
    terminal event journal. Neither projection needs the private diagnostic. *)
val to_wire : Connector_laws.issue -> string
val message : Connector_laws.issue -> string
val of_wire : string -> Connector_laws.issue option
(** [None] means the supplied tag is unknown. *)
