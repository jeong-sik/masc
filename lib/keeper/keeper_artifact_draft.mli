(** Keeper tool handler for [keeper_artifact_draft] (RFC
    workspace-documents-are-written-together §4.5).

    Supports [find], [published], [open], [read], [edit], [discuss], and
    [publish] over typed Markdown block drafts. *)

(** The [action] a call names. The handler reads the rest of the input by it. *)
module Action : sig
  type t = Find | Published | Open | Read | Edit | Discuss | Publish

  val of_json : Yojson.Safe.t -> (t, string) result
  (** The [action] field of the input. Another value, or none, is an error
      with the message the handler returns. *)
end

val published_document : Yojson.Safe.t -> string option
(** The id of the document that gets a new version, when the input is a valid
    [publish]. *)

val handle :
  ?is_keeper:(Keeper_id.Keeper_name.t -> bool) ->
  base_path:string ->
  public_base:string option ->
  keeper:string ->
  args:Yojson.Safe.t ->
  unit ->
  Keeper_tool_execution.t
