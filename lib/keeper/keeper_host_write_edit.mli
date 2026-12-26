(** Editing a file of this host. *)

val patch :
  Keeper_host_write_place.caller ->
  raw_path:string ->
  prepared:Keeper_prepared_file.t option ->
  args:Yojson.Safe.t ->
  Keeper_tool_patch.operation ->
  Keeper_tool_execution.t
(** Read the file that [raw_path] leads to, apply the operation, and replace the
    file with the result. The edit is not written when the file changed after it
    was read. The answer keeps the file before and after the edit, with secrets
    taken out. *)
