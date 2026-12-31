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

(** The value a walk's [memory] key takes for this mode: ["none"] or
    ["digest"]. *)
val memory_name : Patch_walk_laws.memory_mode -> string

(** Every memory mode. *)
val all_memory_modes : Patch_walk_laws.memory_mode list

(** The mode of {!all_memory_modes} that {!memory_name} gives this name. *)
val memory_of_name : string -> Patch_walk_laws.memory_mode option

(** Every reason to block. *)
val all_block_reasons : Patch_walk_laws.block_reason list

val block_reason_name : Patch_walk_laws.block_reason -> string

(** The reason of {!all_block_reasons} that {!block_reason_name} gives this
    name. *)
val block_reason_of_name : string -> Patch_walk_laws.block_reason option

(** The failure's tag. What a failure carries is written in a field beside
    it, never in the name. *)
val failure_name : _ Patch_walk_laws.failure -> string

(** A failure read by its tag, and what the reader still has to read. *)
type 't named_failure =
  | Complete of 't Patch_walk_laws.failure
  | Needs_size of (Patch_walk_laws.size_refusal -> 't Patch_walk_laws.failure)
  | Needs_time of ('t -> 't Patch_walk_laws.failure)
  | Needs_stop of (Patch_walk_laws.model_stop -> 't Patch_walk_laws.failure)

val failure_of_name : string -> 't named_failure option

(** The same failure for a reader that is not told when a provider can be
    asked again. *)
val without_time : _ Patch_walk_laws.failure -> unit Patch_walk_laws.failure

val size_refusal_name : Patch_walk_laws.size_refusal -> string
val size_refusal_of_name : string -> Patch_walk_laws.size_refusal option
val model_stop_name : Patch_walk_laws.model_stop -> string
val model_stop_of_name : string -> Patch_walk_laws.model_stop option
val recipient_status_name : Patch_walk_laws.recipient_status -> string

val recipient_status_of_name :
  string -> Patch_walk_laws.recipient_status option
