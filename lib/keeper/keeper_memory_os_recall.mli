(** Demand recall separates stored knowledge from per-turn context while
    injecting a frozen-per-memory-epoch Tier-1 ordinary memory digest compiled
    by {!Keeper_memory_digest}.

    Search-capable surfaces receive the cache-stable frozen-epoch ordinary
    memory digest (byte-identical for the same facts, revision, byte budget,
    render format and line fragments under [config/prompts]), plus source-bound
    availability and lookup guidance. Direct and discoverable searches both
    use demand recall. A surface without retrieval can still receive inline
    ordinary facts. Authoritative demand recall retires the
    superseded current artifact pin, preserving dated history. *)

(** Render only the ordinary snapshot. Kept as the focused ordinary-store
    projection; production prompt assembly calls [render_if_enabled]. *)
val render_context
  :  keepers_dir:string
  -> keeper_id:string
  -> unit
  -> string

val enabled : unit -> bool

type ordinary_fact =
  { memory_id : string
  ; fact_version : string
  }

type ordinary_digest_proof =
  { snapshot_revision : int
  ; snapshot_digest : unit -> Agent_core.Checkpoint_objects.digest
    (** Hashes the exact snapshot bytes already read, without I/O. *)
  ; facts : ordinary_fact list
  }

type rendered_recall =
  { text : string
  ; inline_memory_ids : string list
    (** Ordinary fact bodies carried inline. Artifact pointers and omitted facts are excluded. *)
  ; ordinary_digest : ordinary_digest_proof option
    (** Present for a demand-path digest with ordinary fact lines: the facts of
        [inline_memory_ids] with their versions, from the same read as
        [snapshot_digest]. *)
  ; memory_block : Keeper_context_assembly.memory_block option
    (** How [text] divides around the digest's rows. Present for a demand-path
        digest. *)
  ; delivered_invalidations : Keeper_memory_source_current.delivered_invalidation list
    (** Receipts for source-bound invalidations rendered into [text].
        Empty when recall is disabled, the store is absent, unpinned or
        unavailable, or no invalidations were rendered. Callers retire these
        only after the turn and its receipt have committed via
        {!retire_after_turn_settlement}. *)
  }

type turn_settlement_status =
  | Turn_committed
  | Turn_not_committed

val render_demand_notice
  :  memory_select_route:Keeper_request_tool_access.route
  -> memory_search_route:Keeper_request_tool_access.route
  -> config:Workspace.config
  -> keepers_dir:string
  -> keeper_id:string
  -> observed:(Keeper_recall_artifact.pin_observation, string) result
  -> rendered_recall

(** Like {!render_demand_notice}, guarded by [writer_current]. When
    [writer_current ()] returns [false], digest cache writes, pin retirement,
    ordinary digest proofs, and delivered source invalidations are withheld. *)
val render_demand_notice_if_current
  :  writer_current:(unit -> bool)
  -> memory_select_route:Keeper_request_tool_access.route
  -> memory_search_route:Keeper_request_tool_access.route
  -> config:Workspace.config
  -> keepers_dir:string
  -> keeper_id:string
  -> observed:(Keeper_recall_artifact.pin_observation, string) result
  -> rendered_recall

val render_if_enabled_with_delivered
  :  ?artifact_reader_available:bool
  -> ?memory_search_route:Keeper_request_tool_access.route
  -> ?memory_select_route:Keeper_request_tool_access.route
  -> config:Workspace.config
  -> meta:Keeper_meta_contract.keeper_meta
  -> keepers_dir:string
  -> keeper_id:string
  -> now:float
  -> unit
  -> rendered_recall option

(** Bind once to {!Keeper_memory_writers.binding} for [config.base_path],
    render automatic recall from that pinned [keepers_dir], guard digest cache
    writes and pin retirement against writer replacement via
    {!Keeper_memory_writers.current}, and return the captured [keepers_dir]
    alongside the rendered recall so turn-end settlement retires delivered
    invalidations in the exact directory from which they were delivered. *)
val render_if_enabled_for_workspace_with_delivered
  :  ?artifact_reader_available:bool
  -> ?memory_search_route:Keeper_request_tool_access.route
  -> ?memory_select_route:Keeper_request_tool_access.route
  -> config:Workspace.config
  -> meta:Keeper_meta_contract.keeper_meta
  -> keeper_id:string
  -> now:float
  -> unit
  -> (string * rendered_recall) option

val render_if_enabled
  :  ?artifact_reader_available:bool
  -> ?memory_search_route:Keeper_request_tool_access.route
  -> ?memory_select_route:Keeper_request_tool_access.route
  -> config:Workspace.config
  -> meta:Keeper_meta_contract.keeper_meta
  -> keepers_dir:string
  -> keeper_id:string
  -> now:float
  -> unit
  -> string option

(** Post-commit retirement gate. Retires
    [delivered] invalidations via
    {!Keeper_memory_source_current.retire_delivered_invalidations} strictly when
    [settlement = Turn_committed]; leaves the store untouched and returns
    [Ok 0] on [Turn_not_committed]. An [Error] after a rename can mean
    notices have already been removed. Non-reserved filesystem/lock exceptions
    are caught and returned as [Error] so post-commit retirement cannot abort
    an already-committed turn; reserved exceptions (including wrapped or
    combined [Eio.Cancel.Cancelled]) propagate unchanged. *)
val retire_after_turn_settlement
  :  ?clock:float Eio.Time.clock_ty Eio.Resource.t
  -> keepers_dir:string
  -> keeper_id:string
  -> settlement:turn_settlement_status
  -> delivered:Keeper_memory_source_current.delivered_invalidation list
  -> unit
  -> (int, string) result

(** Returns a block for every state, including disabled or unavailable recall.
    The option-shaped interface is shared with the prompt assembly. *)
