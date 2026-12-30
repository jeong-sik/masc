val route : string -> string option
val read_route : string -> string option
type provision_request = {
  installation_id : string;
  binding_id : string;
  expected_source_revision : Agent_core_sha256.t;
  key : string;
  mode : Lane_webhook_grant.write_mode;
}
val parse : string -> (provision_request, string) result
(** Both credential routes accept the same strict request body. Only an
    omitted [create_only] allows an existing connection's key to be set. *)

val error_json : detail:string -> Lane_webhook_grant.error -> Yojson.Safe.t
(** Distinguish an occupied credential slot from an edited declaration. *)

val handle_get : Mcp_server.server_state -> keeper:string ->
  Httpun.Request.t -> Http_reqd.t -> unit
val handle_post : Mcp_server.server_state -> caller:Keeper_access.caller -> keeper:string ->
  Httpun.Request.t -> Http_reqd.t -> string -> unit
