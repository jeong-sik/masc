val error_response : Published_artifact_store.error -> Yojson.Safe.t * Httpun.Status.t

val public_error_response : Published_artifact_store.error -> Yojson.Safe.t * Httpun.Status.t
(** Preserve the publication refusal and recovery fields while withholding
    host storage diagnostics. *)

(** The [revision] query of an artifact read: absent asks for the latest.
    [Error] when it is not a positive integer. *)
val parse_revision : string option -> (int option, Published_artifact_store.error) result
val check_error_response : Published_artifact_check_store.error -> Yojson.Safe.t * Httpun.Status.t
val decode_publication_request : config:Workspace.config -> body:string ->
  (Published_artifact.request, Yojson.Safe.t * Httpun.Status.t) result
val decode_check_request : config:Workspace.config -> body:string ->
  (Published_artifact_check.request, Yojson.Safe.t * Httpun.Status.t) result
val decode_share_request : config:Workspace.config -> body:string ->
  ((string * Published_artifact_share.request), Yojson.Safe.t * Httpun.Status.t) result
(** Share changes require a workspace identity, an observed version and an
    operation identity so that an uncertain request can be replayed exactly. *)
type response = { status : Httpun.Status.t; json : Yojson.Safe.t }
type read_result = Private | Response of response

(** Whether a reader is told what a store failure names on the host. A reader
    who is not the operator is [Withheld]: the body keeps the failure code and
    replaces the message and each diagnostic with a fixed one. *)
type host_detail = Shown | Withheld

val list : host_detail:host_detail -> base_path:string -> response
val read :
  host_detail:host_detail ->
  base_path:string ->
  actor:string option ->
  request:Httpun.Request.t ->
  read_result
val publish : config:Workspace.config -> actor:string -> body:string -> response
val list_checks : base_path:string -> response
val set_check : config:Workspace.config -> actor:string -> body:string -> response
val set_share : config:Workspace.config -> body:string -> response
(** Shared transport-independent operations. Callers apply the same
    authorization and rate limits as the HTTP/1 routes before invoking these. *)
val add_routes : Http_server_eio.Router.t -> Http_server_eio.Router.t
