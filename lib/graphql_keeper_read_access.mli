(** Who asks for a Keeper's records, and the check a read makes before it opens them. *)

type authorized =
  { config : Workspace.config
  ; caller : Auth_gate.authenticated
  ; reads_keeper : (string -> bool) option
  ; authz_state : Authz_state.t option
  }

val require_reads_keeper : authorized -> (string -> bool, Gql_field_error.t) result

val require_readable_keeper : authorized -> string -> (unit, Gql_field_error.t) result
