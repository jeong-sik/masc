(** Writing the content of a call to a file of this host. *)

type content =
  { source : Keeper_write_content.t  (** what an approval keeps *)
  ; bytes : string  (** what the file receives *)
  }

val overwrite :
  Keeper_host_write_place.caller ->
  raw_path:string ->
  prepared:Keeper_prepared_file.Write.t option ->
  args:Yojson.Safe.t ->
  content ->
  Keeper_tool_execution.t
(** Put [content] at [raw_path] in one step. A link there is replaced, and the
    file it led to stays as it was. *)

val append :
  Keeper_host_write_place.caller ->
  raw_path:string ->
  prepared:Keeper_prepared_file.Write.t option ->
  args:Yojson.Safe.t ->
  content ->
  Keeper_tool_execution.t
(** Add [content] to the end of the file that [raw_path] leads to, or make the
    file when there is none. *)
