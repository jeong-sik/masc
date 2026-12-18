val handle :
  public_base:string option ->
  base_path:string -> author:string -> args:Yojson.Safe.t -> Keeper_tool_execution.t
(** [public_base] is the address people open, when the workspace has one:
    the result then carries the links on it as well. *)

module For_testing : sig
  val handle_with_manifest :
    persist_manifest:(base_path:string -> Tool_result.result ->
      (Tool_result.result, Tool_bridge.externalization_error) result) ->
    public_base:string option ->
    base_path:string -> author:string -> args:Yojson.Safe.t -> Keeper_tool_execution.t
  (** Exercise receipt persistence failure after the real publication commits. *)
end
