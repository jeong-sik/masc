(** Keeper tool handler for [keeper_artifact_draft] (RFC
    workspace-documents-are-written-together §4.5).

    Supports [find], [published], [open], [read], [edit], [discuss], and
    [publish] over typed Markdown block drafts. *)

val handle :
  ?is_keeper:(Keeper_id.Keeper_name.t -> bool) ->
  base_path:string ->
  public_base:string option ->
  keeper:string ->
  args:Yojson.Safe.t ->
  unit ->
  Keeper_tool_execution.t
