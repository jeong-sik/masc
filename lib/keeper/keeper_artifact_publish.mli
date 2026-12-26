val handle :
  public_base:string option ->
  base_path:string -> author:string -> args:Yojson.Safe.t -> Keeper_tool_execution.t
(** [public_base] is the address people open, when the workspace has one:
    the result then carries the links on it as well.

    [args] gives the document as [content], or names a file of the workspace's
    store as [artifact], its sha256. Both together are refused, and so is a
    file that is absent, not UTF-8 text or larger than a document may be. *)

val names_stored_file : Yojson.Safe.t -> bool
(** Whether [args] names a stored file. The answer quotes the document, and the
    store keeps no writer of a file. *)

module For_testing : sig
  val handle_with_manifest :
    persist_manifest:(base_path:string -> Tool_result.result ->
      (Tool_result.result, Tool_bridge.externalization_error) result) ->
    public_base:string option ->
    base_path:string -> author:string -> args:Yojson.Safe.t -> Keeper_tool_execution.t
  (** Exercise receipt persistence failure after the real publication commits. *)
end
