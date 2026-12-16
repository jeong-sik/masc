(** The names the walk laws' values are written with (RFC §3.2, §3.5).

    A patch's [[[walks]]] table names its tools with {!walk_tool_name}, and
    the walk receipt and answer files store every law value below by these
    names. There is one codec, so a name read back is the value it was
    written from. A reader answers [None] for every name it does not know. *)

(** The name a walk's [tools] entry gives the tool, and the name the walk
    dispatcher binds its handler under. *)
val walk_tool_name : Patch_walk_laws.walk_tool -> string

(** The tool of [Patch_walk_laws.all_walk_tools] that {!walk_tool_name}
    gives this name. *)
val walk_tool_of_name : string -> Patch_walk_laws.walk_tool option

val block_reason_name : Patch_walk_laws.block_reason -> string
val block_reason_of_name : string -> Patch_walk_laws.block_reason option
val failure_name : Patch_walk_laws.failure -> string
val failure_of_name : string -> Patch_walk_laws.failure option
val recipient_status_name : Patch_walk_laws.recipient_status -> string

val recipient_status_of_name :
  string -> Patch_walk_laws.recipient_status option
