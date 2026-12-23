open Result.Syntax

type authorized =
  { config : Workspace.config
  ; caller : Auth_gate.authenticated
  ; reads_keeper : (string -> bool) option
  ; authz_state : Authz_state.t option
  }

(* ------------------------------------------------------------------------- *)
(* Shared Keeper authorization helpers (fail closed on missing judge/state)  *)
(* ------------------------------------------------------------------------- *)

let require_reads_keeper (auth : authorized) :
    (string -> bool, Gql_field_error.t) result =
  match auth.reads_keeper with
  | Some judge -> Ok judge
  | None ->
      Error (Gql_field_error.Failed "Keeper read judge is not configured")

let require_readable_keeper (auth : authorized) keeper :
    (unit, Gql_field_error.t) result =
  let* reads_keeper = require_reads_keeper auth in
  if not (reads_keeper keeper) then
    Error
      (Gql_field_error.Forbidden "caller is not authorized for this Keeper")
  else if not (Keeper_config.validate_name keeper) then
    Error (Gql_field_error.Failed (Keeper_config.invalid_name_error keeper))
  else Ok ()
