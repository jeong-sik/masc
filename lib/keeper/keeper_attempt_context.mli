(** What one call of a runtime is given ([try_provider_ctx]), and the manifest lines written about it. *)

type try_provider_ctx =
  { runtime_id : string
  ; request_runtime_id : unit -> string
    (** The admitted model for per-request wire and response evidence.
        [runtime_id] owns the whole invocation and its journal. *)
  ; input_runtime : Runtime_instance.t option
        (** Materialized dispatch's selected model/execution snapshot, carried
            unchanged to Runtime_agent preflight. [None] retains runtime-ID
            lookup for callers without a materialized selection. *)
  ; error_runtime_id : string
  ; carried_front_seed : Keeper_carried_front.seed_reader
        (** The durable seed: with no Librarian point, read only when
            neither the pair's ledger nor a refusal in this turn supplies the
            front; with one, the accepted start {!choose_range_start} weighs
            against the point, read unless a refusal in this turn supplies
            it. *)
  ; request_input : Keeper_turn_continuity.request_input
  ; turn_boundary : Keeper_carried_front.turn_start
  ; this_turn_start : int option
        (** Where this turn began, read once per turn from the turn log
            ({!turn_starts}). Rule 8 resends from it, and rule 7 bounds the
            front rule 8 held by it (RFC librarian-lifecycle §4.10). [None]
            when the log names no start for this history. *)
  ; history_front : Keeper_turn_history.front
        (** Where the list a request is built from starts in the stored
            history: message 0 for a whole history, a checkpoint tail's base
            for a tail ({!Keeper_turn_history.front_first_message}). The list
            only grows at its end during a turn. A compaction producer reads
            the messages before it and commits over the whole history's list
            ({!Keeper_turn_history.whole_for_eviction}). *)
  ; carried_front_after_refusal : unit -> Keeper_carried_front.seed option
        (** The latest refusal's front, shared by every Agent Core candidate
            of this turn. A valid later front takes precedence over the
            candidate's ledger, including when that ledger predates it. *)
  ; hold_carried_front : Keeper_carried_front.seed -> unit
        (** Keeps a front moved by either halving or block eviction after a
            refusal. It names an atom of the shared checkpoint history. *)
  ; restore_carried_front : Keeper_carried_front.seed option -> unit
        (** Puts back the front held before a boundary resend that the
            provider refused for a reason other than size. *)
  ; base_path : string
  ; outbox_viewer : Keeper_client_tool_outbox.viewer
      (** Which retained receipts this attempt's run may carry. *)
  ; media_store : Agent_core.History.media_store
      (** The media of this Keeper's history; the attempt's agent and its
          request projection read and write it. *)
  ; keeper_name : string
  ; name : string
  ; goal : string
  ; goal_blocks : Agent_core.Types.content_block list option
  ; goal_metadata : Agent_core.Types.metadata
  ; system_prompt : string
  ; tools : Agent_core.Tool.t list
  ; deferred_tools : Agent_core.Tool.t list
        (** Deferrable catalog only when the current view has a deferred loader;
            eager schemas are excluded. This is a breaking field addition for
            direct [try_provider_ctx] constructors; use the turn driver's
            record update. *)
  ; image_reader : Keeper_model_input_image_handle.image_reader
        (** Whether the tools this turn can run, the ones behind a listing
            included, offer [keeper_image_read]. With it, and a runtime that
            takes the request's images as pixels
            ({!Keeper_turn_media.takes_images_directly}), the images of turns
            that ended go as handles
            ({!Keeper_model_input_image_handle.Images_as_handles}). *)
  ; initial_messages : Agent_core.Types.message list
  ; argument_demotion_seed : Agent_core.Types.message list option
  ; argument_replay_prefix : Keeper_replay_prefix.projection
  ; prepare_request_media : Keeper_history_projection.preparation
        (** Prepare the selected runtime's request-only media view for
            [Keeper_history], using the lane walk's shared readers.
            A [Sessionless] input retains its separate admitted-input contract
            and does not call this. Runs once on the owning fiber after the
            first canonical range selection and materialization. The returned
            projection reuses frozen results for every dialect/prefix check,
            including argument-protection fallback. It preserves message order,
            roles, origins, metadata and ToolResult identity/outcome/JSON,
            changing only media blocks. Reader failures remain typed errors or
            explicit unavailable readings; canonical history is unchanged. *)
  ; read_retained_media : Keeper_client_tool_outbox.media_reader option
      (** Shared attachment reader for the retained Text carrier. This does not
          change native history projection. A sessionless input passes [None]. *)
  ; model_input_projection : Keeper_history_projection.t option
  ; stream_idle_timeout_s : float
  ; first_event_timeout_s : float
  ; body_timeout_s : float option
  ; provider_call_deadline_sec : float
        (** Seconds a provider attempt may go WITHOUT a progress signal
            before it is cancelled and rotated (#28417 changed this from a
            total-elapsed ceiling). Always set: the operator's value or the
            resolved layer's failsafe floor. *)
  ; provider_progress_probe : (unit -> Keeper_provider_stall.provider_progress_sample option) option
        (** Reads the keeper's live progress signal. Must not raise; return
            [None] when unavailable, which degrades the deadline to the
            pre-#28417 elapsed ceiling. *)
  ; temperature : float option
  ; accept : Agent_core.Types.api_response -> bool
  ; hooks : Agent_core.Hooks.hooks option
  ; approval_gate : Keeper_tool_approval_gate.t option
        (** Holds a tool call for an operator before it runs. Absent means no
            call is held, which is what an autonomous turn wants: nobody is
            watching it to answer. *)
  ; raw_trace : Agent_core.Raw_trace.t option
  ; trace_link : (string * string) option
  ; checkpoint_sidecar : Yojson.Safe.t option
  ; cache_system_prompt : bool
  ; checkpoint_sink : Agent_core.Agent.checkpoint_sink option
  ; checkpoint_progress : Keeper_checkpoint_progress.t
  ; saved_tool_boundary_is_current : (turn:int -> bool) option
  ; model_retry_failover : Agent_core.Agent.Advanced.model_retry_failover option
  ; on_model_retry_attempt : unit -> unit
  ; context_injector : Agent_core.Hooks.context_injector option
  ; context : Agent_core.Context.t option
  ; enable_thinking : bool option
  ; preserve_thinking : bool option
  ; cooperative_yield_probe : Runtime_agent.cooperative_yield_probe option
  ; past_input_limit : Keeper_turn_input_limit.past_input_limit
        (** Whether this run closes at the input limit
            ({!closing_at_input_limit}). *)
  ; continues : Keeper_turn_log_store.continuation
        (** Read with the turn's starts ({!turn_starts}). *)
  ; agent_core_checkpoint : Agent_core.Checkpoint.t option
  ; provider_returned_at : float option ref
        (** Only the winning attempt or watchdog supplies the observation time. *)
  ; on_request_evidence : (Request_observation.evidence -> unit) option
  ; on_request_execution_ready : (runtime_id:string -> execution:Types_core.verifier_execution_reference -> (unit, string) result) option
  ; native_binding : Keeper_direct_native_continuation.binding option
  ; native_retired_history_cut : Keeper_direct_native_continuation.retired_history_cut option
  ; sw : Eio.Switch.t
  ; net : [ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t
  ; on_event : (Agent_core.Types.sse_event -> unit) option
  ; effect_reading : unit -> Keeper_provider_attempt_effect.t
        (** What this attempt has reported so far. The caller reports text that
            it showed a reader. What only the binding's store knows is not
            here. *)
  ; on_yield : (unit -> unit) option
  ; on_resume : (unit -> unit) option
  ; agent_ref : Agent_core.Agent.t option ref option
  ; on_runtime_observation :
      (Runtime_observation.runtime_observation -> unit) option
  ; on_request_wire_observation :
      (runtime_id:string ->
       body_bytes:int ->
       serialized:Llm_provider.Request_wire_observer.observation option ->
       projected_messages:Agent_core.Types.message list option ->
       unit)
        option
  ; on_reply_request :
      (node_id:string ->
       provider_turn:int ->
       wire:Llm_provider.Request_wire_observer.observation ->
       unit) option
  ; on_model_input_window_observation :
      (measurement:Turn_record.model_input_measurement
       -> Runtime_model_input_tail_window.window_observation
       -> unit)
        option
        (** Called with the cut the window stage selected over the keeper's
            conversation history, as that stage saw it, and which shape it was
            measured against.

            Two kinds of material in the same request are outside these counts,
            for two different reasons. Pinned extra-system context and the
            synthetic preamble are excluded by rule: {!annotate} classifies
            them [Pinned] every turn because they are re-assembled rather than
            conversed. Anything [ctx.model_input_projection] appends afterwards
            — a pending Gate approval replay, for instance — is excluded only
            because it arrives after this stage has run. That one is ordinary
            conversation, it is persisted, and from the next turn it is counted
            like any other atom; the turn it is appended on undercounts by
            exactly that message and then self-corrects.

            So this is not a decomposition of {!on_request_wire_observation}:
            that one measures the bytes the provider admitted, and those bytes
            cover material these atoms do not.

            Invoked per provider request, and one keeper turn issues many —
            62 and 83 on the two turns this module's window comment measures —
            so the retained value is the last request of the turn, not a
            summary of it. Never invoked when the projection refuses: the turn
            carries a typed budget error instead, and reporting a cut that was
            never dispatched would fabricate evidence. *)
  ; on_response_observed_model_input :
      (Turn_record.response_observed_model_input -> unit) option
        (** Called only when [AfterTurn] joins a typed provider response to the
            exact Agent Core request range that produced it. Later unanswered
            attempts do not replace this fact. *)
  ; on_request_composed : transmitted_bytes:int -> unit
        (** Called on every Keeper composition with its
            [composed.transmitted_bytes]: the [measure_message_bytes] sum of
            the carried messages, system prompt and tools left out, the value
            the carried range line prints for the first request. An in-run
            candidate that is composed and then not offered also calls it, so
            the last call is the attempt's last composition (RFC-0521 §4.3).
            A sessionless input composes no Keeper request and never calls
            it. *)
  ; event_bus : Agent_core.Event_bus.t option
  ; runtime_manifest_context : Keeper_runtime_manifest.turn_context option
  ; runtime_manifest_append : (Keeper_runtime_manifest.t -> unit) option
  ; turn_start : Mtime.t
  ; seq_ref : int ref
  }

val emit_runtime_manifest : try_provider_ctx -> ?status:string -> ?decision:Yojson.Safe.t -> Keeper_runtime_manifest.event_kind -> unit

val emit_carried_range_retry_manifest : try_provider_ctx -> retry:int -> (string * Yojson.Safe.t) list -> unit

val ledger_session : try_provider_ctx -> string

val active_input_limit_of_ctx : fallback:Llm_provider.Input_budget.t option Lazy.t -> try_provider_ctx -> Llm_provider.Input_budget.t option
