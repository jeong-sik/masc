(** One request as its wire sees it: the composed range with its media read back and its arguments and results demoted. *)

type request_view =
  { composed : Keeper_carried_range.composed
  ; completed_arguments : Keeper_model_input_demotion.completed_arguments option
        (** Frozen eligibility, narrowed when exact signed reasoning replay
            requires an earlier argument prefix to remain verbatim. *)
  ; argument_prefix_protected : bool
  ; carried : Agent_core.Types.message list
        (** The composed messages with their demotions materialized: what the
            ledger and the turn record count, in atoms of the checkpoint
            history. *)
  ; projected_carried : Agent_core.Types.message list
        (** [carried] after the request-only media projection. Message
            occurrence coordinates are unchanged. Both wire resolution and
            dialect/prefix inspection consume this same view. *)
  ; carried_wire : Agent_core.Llm_provider.Types.message list
        (** [projected_carried] with its remaining media read back from the
            store, and nothing else of the history. *)
  ; transmitted :
      ( Agent_core.Types.message list
        , Agent_core.Llm_provider.Reasoning_history_projection.error )
        result
        (** The dialect's reasoning projection over [projected_carried], still
            in history form, or why it declined; [projected_carried] itself is
            then handed over, and the backend, running the same projection,
            refuses the request with its typed error. *)
  }
(** One request as {!For_testing.request_view} views it: composed in the
    durable vocabulary first, projected for the wire afterwards. The order
    keeps atom positions a property of the history rather than of the
    dialect, so a front measured on one runtime names the same atom on every
    runtime whatever reasoning each replays or deletes. *)

val resolve_carried : to_wire:('a -> ('b, 'c) result) -> 'a list -> ('b list, 'c) result

val request_view : ?continuity:Keeper_turn_continuity.continuity -> ?compaction_anchor:Keeper_compaction.compaction_anchor -> ?completed_arguments:Keeper_model_input_demotion.completed_arguments -> ?past_max_context:Keeper_carried_range.past_max_context -> ?held_window:Keeper_carried_range.held_window -> ?finished_turn_results:Keeper_carried_range.finished_turn_results -> ?images:Keeper_model_input_image_handle.policy -> ?this_turn_start:int -> ?same_turn_result_as_pointer:(string -> bool) -> ?in_turn_demotion:Keeper_carried_range.in_turn_overflow_demotion -> ?dropped_current_turn_atoms:Set.Make(Int).elt list -> ?tools:Yojson.Safe.t list -> provider_config:Llm_provider.Provider_config.t -> measure_message_bytes:(Agent_core.Types.message -> int) -> measure_wire_bytes:(Agent_core.Types.message -> int option) -> front:Keeper_carried_front.seed option -> accepted:Keeper_carried_front.seed option -> history_digest_at:(int -> Agent_core_sha256.t option) -> first_message:int -> current_turn_results:Keeper_carried_range.current_turn_results -> base_path:String.t -> turn_boundary:Keeper_carried_front.turn_start -> materialize:(pending:Keeper_model_input_demotion.pending list -> Agent_core.Types.message list -> Agent_core.Types.message list) -> prepare_request_media:(Agent_core.Types.message list -> (Agent_core.Types.message list -> (Agent_core.Types.message list, Agent_core.Error.t) result, Agent_core.Error.t) result) -> to_wire:(Agent_core.Types.media_source Llm_provider.Types.message_with -> (Agent_core.Llm_provider.Types.message, Agent_core_base.History.media_error) result) -> Agent_core.Types.message list -> (request_view, Agent_core.Error.t) result
