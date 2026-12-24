(** Writing a wiki page. Pages are read through GraphQL. *)

val put_page_json :
  ?now:float ->
  config:Workspace.config ->
  actor:string ->
  slug:string ->
  body_str:string ->
  unit ->
  (Yojson.Safe.t, Httpun.Status.t * Yojson.Safe.t) result
(** Atomic CAS write for [PUT /api/v1/wiki/:slug]. Uses the shared wiki
    durable lock, {!Fs_compat.save_file_atomic}, {!Wiki_journal.append_log},
    {!Wiki_journal.write_index}, {!Audit_log.log_action}, and SSE
    invalidation. *)

val add_routes : Http_server_eio.Router.t -> Http_server_eio.Router.t
(** Register [PUT /api/v1/wiki/:slug]. *)
