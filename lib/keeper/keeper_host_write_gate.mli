(** Whether a write of a file on this host may go on.

    A write in the Keeper's own folder needs no decision. Every other write
    asks the Gate, which may allow it, put it off until somebody approves it,
    or refuse it. *)

val when_allowed :
  Keeper_host_write_place.t ->
  input:Yojson.Safe.t ->
  (unit -> Keeper_tool_filesystem_runtime_write_types.file_write_attempt) ->
  Keeper_tool_filesystem_runtime_write_types.file_write_attempt
(** [when_allowed place ~input write] runs [write] when the write may happen
    now, and otherwise says why it did not. [input] is what the Gate is asked
    about, and what an approval keeps. *)
