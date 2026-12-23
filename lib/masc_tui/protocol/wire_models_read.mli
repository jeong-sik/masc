(** The Models screen's one read, GraphQL [Query.modelSettings]. *)

val path : string
(** [GET /graphql?query=...] for the whole read. *)

val decode : Yojson.Safe.t -> (Wire_models.t, string) result
(** A value outside a closed set fails the read and names the field, as in
    [orders[0].steps[1].effort: unknown value "fast"]. *)
