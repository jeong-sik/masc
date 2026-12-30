(** Server_runtime_config_editor — what the routes that write runtime.toml
    share. *)

(** What one runtime.toml write was. The audit row records it and the commit
    answer names it. *)
type runtime_config_write_operation =
  | Runtime_config_raw_save
  | Runtime_config_models of
      { accounts : string list  (** Connected in the same write. *)
      ; changes : Runtime_models_edit.change list
      }
  | Runtime_config_tui_preference of Tui_preference.change
  | Runtime_config_marketplace of string

val runtime_config_raw_json :
  ?commit:Runtime_config_projection.config_commit_receipt ->
  ?skill_application:
    ( Server_skill_snapshot_runtime.commit_application
    , Server_skill_snapshot_runtime.error )
    result ->
  source_revision:Runtime_config_projection.config_source_revision ->
  path:string ->
  source_text:string ->
  operation:string ->
  routing_applied_at:string option ->
  unit ->
  Yojson.Safe.t
(** The runtime.toml editor payload: the source text with its revision and
    path, the validation report, the Keeper settings and the provider
    protocols. The preparation runs as an IO job; the caller writes the
    response. With [commit] the payload also carries the commit receipt. *)

val audit_runtime_config_write :
  Mcp_server.server_state ->
  string ->
  ?path:string ->
  ?receipt:Runtime_config_projection.config_commit_receipt ->
  ?skill_application:
    ( Server_skill_snapshot_runtime.commit_application
    , Server_skill_snapshot_runtime.error )
    result ->
  operation:runtime_config_write_operation ->
  text:string ->
  outcome:Audit_log.outcome ->
  unit ->
  unit
(** Append the [RuntimeConfigWrite] audit row for [operation]. Of [text] the
    row carries the byte and line count only. A failure to write the row is
    logged and not raised. *)

val respond_runtime_config_commit :
  Mcp_server.server_state ->
  string ->
  operation:runtime_config_write_operation ->
  receipt:Runtime_config_projection.config_commit_receipt ->
  Httpun.Request.t ->
  Http_reqd.t ->
  unit
(** Answer a committed write: apply the receipt to the Skill snapshot, audit
    the write as a success, and send the editor payload. *)
