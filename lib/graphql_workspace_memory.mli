(** The world memory ledger and the Keeper memory stores, and the cached reads of both. *)

val invalidate_workspace_memory_cache : ?base_path:string -> unit -> unit
(** Drop cached workspace-memory ledger and context snapshots for [base_path],
    or for every workspace when omitted. Called from
    [Server_memory_health_broadcast] when Keeper memory stores or the world
    memory ledger change. *)

type 'a cached_workspace_memory_entry = {
  wm_cached_at : float;
  wm_entry_id : int;
  wm_value : 'a;
}

type 'a workspace_memory_cache_state = {
  wmc_gen : int;
  wmc_entries : 'a cached_workspace_memory_entry Map.Make(String).t;
}

val workspace_memory_context_cache :
  Workspace_memory_context.view workspace_memory_cache_state Atomic.t

val atomic_update_workspace_memory_cache_committed : 'a Atomic.t -> ('a -> 'a option) -> bool

val is_workspace_memory_entry_live : now:float -> 'a cached_workspace_memory_entry -> bool

val insert_bounded_workspace_memory_cache :
  now:float -> Map.Make(String).key -> 'a cached_workspace_memory_entry ->
  'a cached_workspace_memory_entry Map.Make(String).t ->
  'a cached_workspace_memory_entry Map.Make(String).t

type ledger_read

val ledger_read
  :  info:'ctx Gql_field_error.Schema.resolve_info
  -> base_path:string
  -> reads_keeper:(string -> bool)
  -> (ledger_read, string) result
(** Capture classifications once. If the active selection of this parent
    includes claims, conflicts or facts, all its fields see the same Keeper
    inventory regardless of field order. A proposal alone can resolve its
    own sources. Only complete inventories enter the shared cache. *)

val workspace_memory_ledger_typ :
  (Graphql_request_context.ctx, ledger_read option) Gql_field_error.Schema.typ

val workspace_memory_context_typ :
  (Graphql_request_context.ctx, Workspace_memory_context.view option) Gql_field_error.Schema.typ
