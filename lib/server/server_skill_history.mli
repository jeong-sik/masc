(** Preserve the current bytes read and identified by the editor under
    its path lock. Paths in the receipt stay relative to their owner. *)
val keep :
  base_path:string ->
  source_root:string ->
  anchor:Skill_source_config.anchor ->
  revision:Skill_reference.content_revision ->
  string ->
  (Workspace_skill_update.previous_body, string) result
