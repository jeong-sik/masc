(** Pre-dispatch validation stage extracted from
    [Keeper_unified_turn.run_keeper_cycle].

    Owns the runtime-execution builder: context-window resolution and
    temperature inference. Returns a
    [Keeper_turn_runtime_budget.runtime_execution] record on success,
    or a typed [Agent_core.Error.t] on the first failed check.

    Keeper output is not bounded by a MASC request-token budget. *)

(** Why a Keeper's settings gave no turn meta. *)
type profile_refusal =
  | Profile_not_loaded of Keeper_types_profile.keeper_toml_load_error
      (** Its [kind] tells a file that could not be read from one that is
          wrong. *)
  | Profile_not_overlaid of string
      (** The file loaded, and its settings do not make a meta. *)

val profile_and_meta :
     base_path:string
  -> entry_meta:Keeper_meta_contract.keeper_meta
  -> ( Keeper_types_profile.keeper_profile_defaults
       * Keeper_meta_contract.keeper_meta
     , profile_refusal )
     result
(** {!turn_profile_and_meta} with the refusal still typed, for a caller that
    does something else when the file could not be read. *)

val turn_profile_and_meta :
     base_path:string
  -> entry_meta:Keeper_meta_contract.keeper_meta
  -> ( Keeper_types_profile.keeper_profile_defaults
       * Keeper_meta_contract.keeper_meta
     , Agent_core.Error.t )
     result
(** The profile snapshot plus the meta a turn runs with: the registry entry's
    meta with that snapshot overlaid. Every load error returns
    [Config InvalidConfig] on field [keeper.profile]: a keeper with no
    declaration, a TOML that cannot be read or is invalid, and a [tools.deny]
    entry that names no model-visible tool.

    Durable keeper JSON carries no config fields, so [entry_meta] always holds
    the decoder's placeholder [sandbox_profile] and the keeper TOML is the only
    source that states one. Loading the defaults without applying them ran
    every heartbeat turn's [Execute] against the placeholder rather than the
    declaration (#30982) -- on the host, back when a host arm existed
    (#32078). Returning the pair keeps the two halves from drifting apart
    again. *)

val turn_route : keeper_name:string -> (string, Agent_core.Error.t) result
(** The route a turn of the Keeper walks
    ({!Keeper_meta_contract.runtime_route}). A Keeper without one is
    [Config InvalidConfig] on field [keeper.runtime], and the sentence names
    the Keeper and what is missing. *)

val build_direct_runtime_execution
  :  model_choice:Keeper_model_choice.t option
  -> meta:Keeper_meta_contract.keeper_meta
  -> runtime_id:string
  -> deferred_runtime_lane:Keeper_walk_order.deferred_runtime_lane option
  -> (Keeper_turn_runtime_budget.runtime_execution, Agent_core.Error.t) result
(** Shape a fresh request from the preferred entry while retaining the
    entire assignment's minimum context size. *)

val build_runtime_execution
  :  meta:Keeper_meta_contract.keeper_meta
  -> runtime_id:string
  -> deferred_runtime_lane:Keeper_walk_order.deferred_runtime_lane option
  -> ( Keeper_turn_runtime_budget.runtime_execution
     , Agent_core.Error.t )
     result
(** Build a [runtime_execution] for the given [runtime_id] under
    [meta]'s context.

    The context window is the smallest window among every candidate that can
    serve the turn's prompt. For a lane that is the lane's candidates. When
    [deferred_runtime_lane] is the hint the turn resumes from (its
    [Keeper_walk_order.resumed_head] is [runtime_id]), it is
    [Keeper_walk_order.resumed_walk_ids] of that hint, the candidates the
    walk rotates through.

    Failure modes (returned as [Error]):
    - [deferred_runtime_lane] resumes at a runtime other than [runtime_id].
    - The exact [runtime_id] has no configured context window.
    - [meta.max_context_override] is not positive.

    AGENT_CORE alone owns provider/model ceiling validation and envelope-specific
    clamping. No context-window default or ordered-label fallback is applied at
    this turn-admission boundary. *)
