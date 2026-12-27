val reap : base_path:string -> unit
(** Drops what clients that are gone left in memory: SSE connections, expired
    replay events, guards, MCP sessions no stream uses, and subscribers whose
    owner ended. *)
