(** Server side of [keeper_skill_update]. *)

module Update = Workspace_skill_update

val default_source_id : string
(** The source a request edits when it names none: [project-agents]. *)

val cause_of_editor_error : Server_skill_editor.error -> Update.refusal_cause

val refusal_of_editor_error :
  ?audit:Workspace_skill_publish.audit_observation ->
  ?current:Update.current_document ->
  ?previous:Update.previous_body ->
  Server_skill_editor.error ->
  Update.error

val update :
  refresh:(unit -> (Skill_catalog_snapshot_service.publication, string) result) ->
  Workspace.config ->
  Update.request ->
  (Update.outcome, Update.error) result

val install : unit -> unit
(** Installs the editor-backed implementation into
    {!Workspace_hooks.keeper_skill_update_fn}. Called once at server boot,
    beside the publisher's install. *)
