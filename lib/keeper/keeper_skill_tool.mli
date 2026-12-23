(** What the Skill tools of a Keeper read and answer alike. *)

val evidence_strings : Yojson.Safe.t list -> (string list, string) result
(** The entries of an [evidence] list, which must all be strings. *)

val failure :
  class_:Tool_result.tool_failure_class ->
  effect_disposition:Tool_result.failure_effect_disposition ->
  code:string ->
  message:string ->
  (string * Yojson.Safe.t) list ->
  Keeper_tool_execution.t
(** A refused or failed call as [{"ok": false, "error": code, "message": …}]
    followed by the given fields. *)

val audit_fields :
  Workspace_skill_publish.audit_observation -> (string * Yojson.Safe.t) list
(** [audit_status], as a result of a write whose audit was attempted. *)
