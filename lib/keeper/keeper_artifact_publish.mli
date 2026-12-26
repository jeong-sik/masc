val handle :
  public_base:string option ->
  base_path:string -> author:string -> args:Yojson.Safe.t -> Keeper_tool_execution.t
(** [public_base] is the address people open, when the workspace has one:
    the result then carries the links on it as well.

    [args] gives the document as [content], or names a file of the workspace's
    store as [artifact], its sha256. Both together are refused, and so is a
    file that is absent, empty, not UTF-8 text or larger than a document may
    be. *)

val names_stored_file : Yojson.Safe.t -> bool
(** Whether [args] names a stored file. The answer quotes the document, and the
    store keeps no writer of a file. *)

val shown :
  base_path:string -> keeper_name:string -> Yojson.Safe.t ->
  (Yojson.Safe.t, Tool_result.tool_failure_class * string) result
(** [args] for whoever approves the publication. A sha256 tells them nothing of
    the document, so the store's own reference to the file stands in its place:
    its original byte count and a preview masked for this Keeper before it is
    shortened. A file that {!handle} refuses is refused here, before anybody
    is asked. *)

module For_testing : sig
  val handle_with_manifest :
    persist_manifest:(base_path:string -> Tool_result.result ->
      (Tool_result.result, Tool_bridge.externalization_error) result) ->
    public_base:string option ->
    base_path:string -> author:string -> args:Yojson.Safe.t -> Keeper_tool_execution.t
  (** Exercise receipt persistence failure after the real publication commits. *)
end
