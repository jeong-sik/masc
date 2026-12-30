(** Keeper tool handler for [keeper_artifact_draft] (RFC
    workspace-documents-are-written-together §4.5).

    Supports [find], [published] and [look] over published artifacts, and
    [open], [read], [edit], [discuss], and [publish] over typed Markdown block
    drafts. *)

(** The [action] a call names. The handler reads the rest of the input by it. *)
module Action : sig
  type t = Find | Published | Look | Open | Read | Edit | Discuss | Publish

  val of_json : Yojson.Safe.t -> (t, string) result
  (** The [action] field of the input. Another value, or none, is an error
      with the message the handler returns. *)
end

val published_document : Yojson.Safe.t -> string option
(** The id of the document that gets a new version, when the input is a valid
    [publish]. *)

val handle :
  ?is_keeper:(Keeper_id.Keeper_name.t -> bool) ->
  ?renderer:Document_renderer.runner ->
  base_path:string ->
  public_base:string option ->
  keeper:string ->
  args:Yojson.Safe.t ->
  unit ->
  Keeper_tool_execution.t
(** [look] answers with one PNG for each screen of an HTML artifact, drawn by
    [renderer], the host's document renderer when it is left out. A picture in
    the page that [keeper] may not read is left out of the page. *)
