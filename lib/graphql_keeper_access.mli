(** What a GraphQL field asks before it reads or names one Keeper's records.
    Every such field refuses with the same error. *)

val refused : Keeper_access.denial -> Gql_field_error.t

(** [readable ~reads_keeper keeper] is the check of a field that reads one
    Keeper. The caller's right comes before the shape of the name, so a caller
    who may not read the Keeper learns nothing about the name. *)
val readable : reads_keeper:(string -> bool) -> string -> (unit, Gql_field_error.t) result

(** The check of a field that needs more than a read: {!Keeper_access.judge}
    in the authorization state of the request. *)
val permitted
  :  state:Authz_state.t
  -> caller:Auth_gate.authenticated
  -> scope:Keeper_access_scope.t
  -> string
  -> (unit, Gql_field_error.t) result
