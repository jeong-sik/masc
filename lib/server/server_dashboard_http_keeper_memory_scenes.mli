(** The selected Keeper's chapel or eclipse, painted from its current ordinary
    memories by its authorized image runtime. An unpinned request observes
    the server clock; a moment query pins that millisecond across calls.
    An empty memory returns an empty scene. With memories, every read and
    generation requires an eligible image generator for this Keeper. *)
type target
val route : string -> target option
val keeper : target -> string
val handle_get : ?now:(unit -> float) ->
  ?read_memories:(keepers_dir:string -> keeper_id:string -> (Keeper_memory_os_current.t option, string) result) ->
  ?read_equipment:(base_path:string -> keeper:string -> (Keeper_portrait_look.equipment, string) result) ->
  reauthorize:Server_keeper_memory_illustration.reauthorize ->
  Mcp_server.server_state -> Http_reqd.t -> target -> unit
val handle_post : ?now:(unit -> float) -> ?render:Server_keeper_memory_illustration.renderer ->
  reauthorize:Server_keeper_memory_illustration.reauthorize ->
  Mcp_server.server_state -> Http_reqd.t -> target -> string -> unit
