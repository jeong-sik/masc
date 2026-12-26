(** Read the connections of one selected installation, without starting a
    worker, listing prior instances or resolving any input values. *)
type error = Invalid_query | Unavailable | Unreadable

val read :
  config:Workspace.config ->
  context:Server_auth_context.caller_context ->
  (string * string) list -> (Yojson.Safe.t, error) result
