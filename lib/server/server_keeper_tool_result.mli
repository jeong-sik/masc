(** Exact original-body pages. Callers run these blocking lookups and scans
    through the existing I/O worker boundary. *)

val response :
  config:Workspace.config -> keeper:string -> Httpun.Request.t ->
  [ `OK | `Bad_request | `Not_found | `Conflict | `Service_unavailable ] * Yojson.Safe.t
(** The original as recorded, redacted. A result the model saw only as a blob
    reference pages as that reference text. The caller enforces the Keeper's
    private-read access. *)

val artifact_response :
  config:Workspace.config -> keeper:string -> Httpun.Request.t ->
  [ `OK | `Bad_request | `Not_found | `Conflict | `Service_unavailable ] * Yojson.Safe.t
(** The same pages, except that a recorded original that is exactly one blob
    reference pages the artifact it names, unredacted. The digest comes from
    the server's record of the execution, never from the request. Caller must
    enforce the operator permission the artifact routes require
    ({!Server_routes_http_routes_artifacts.artifact_read_permission}). An
    artifact the store no longer holds answers [state = "unavailable"]. *)
